import Foundation
import SwiftUI
import Observation
import FanboyCore

public enum SettingsTab: Hashable {
    case smoothing
    case failsafe
    case menuBar
    case daemon
}

@MainActor
@Observable
public final class AppViewModel {
    public var daemonConnected: Bool = false
    public var daemonVersion: String?
    public var daemonPID: Int32?
    public var daemonUptime: Double = 0
    public var hardwareModel: String = HardwareInfo.modelIdentifier()

    public var fans: [FanGroupStatus] = []
    public var sensors: [SensorReading] = []
    public var config: FanboyConfig = ConfigStore.load()

    public var failsafeTriggered: Bool = false
    public var failsafeReason: String?
    public var competingController: String?
    public var lastError: String?

    public var editingFanGroupId: String?
    public var pendingAddSensorId: String?
    public var showSettings: Bool = false
    public var selectedSettingsTab: SettingsTab = .smoothing
    public var showSavePresetPrompt: Bool = false
    public var sensorSearchText: String = ""
    public var isInstallingDaemon: Bool = false

    private var pendingConfigAfterInstall: FanboyConfig?
    private var inFlightConfigMutations: Int = 0

    private let ipc = IPCClient()
    private let localSMC = SMCClient()
    private let localSensors: SensorManager
    private let localEngine = FanControlEngine()
    private var pollTask: Task<Void, Never>?
    private var lastLocalPoll = Date()
    private var lastCompetitorCheck = Date.distantPast

    public init() {
        self.localSensors = SensorManager(smc: localSMC)
        startPolling()
    }

    public func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollOnce()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    public func pollOnce() async {
        let ipcClient = self.ipc
        let result: Result<DaemonStatus, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let resp = try ipcClient.send(.getStatus, timeoutSeconds: 1.2)
                switch resp {
                case .status(let st):
                    return .success(st)
                case .error(let msg):
                    return .failure(IPCError.invalidResponse(msg))
                case .pong:
                    return .failure(IPCError.invalidResponse("Unexpected pong"))
                }
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let status):
            applyDaemonStatus(status)
        case .failure:
            // Fallback to direct read-only SMC + IOHID monitoring so the UI works even before daemon install
            await pollReadOnlyFallback()
        }
    }

    private func applyDaemonStatus(_ status: DaemonStatus, fromMutation: Bool = false) {
        daemonConnected = true
        daemonVersion = status.daemonVersion
        daemonPID = status.daemonPID
        daemonUptime = status.uptimeSeconds
        hardwareModel = status.hardwareModel
        fans = status.fans
        sensors = status.sensors
        failsafeTriggered = status.failsafeTriggered
        failsafeReason = status.failsafeReason
        competingController = status.competingControllerDetected
        lastError = status.lastWriteError

        // If the user configured rules right before installing fanboyd, push them immediately
        // instead of overwriting their choices with the daemon's initial default Auto config.
        if let pending = pendingConfigAfterInstall {
            pendingConfigAfterInstall = nil
            config = pending
            sendConfigToDaemon(pending)
        } else if fromMutation || inFlightConfigMutations == 0 {
            config = status.config
        }
    }

    public func openSettings(tab: SettingsTab = .smoothing) {
        selectedSettingsTab = tab
        showSettings = true
    }

    private func pollReadOnlyFallback() async {
        let smc = self.localSMC
        let sm = self.localSensors
        let eng = self.localEngine
        let cfg = self.config
        let now = Date()
        let dt = now.timeIntervalSince(lastLocalPoll)
        lastLocalPoll = now
        let checkComp = now.timeIntervalSince(lastCompetitorCheck) > 15.0
        if checkComp { lastCompetitorCheck = now }

        let hwModel = self.hardwareModel
        let snapshot = await Task.detached(priority: .utility) { () -> ([FanGroupStatus], [SensorReading], String?) in
            try? smc.open()
            let physicalFans = smc.readPhysicalFans()
            let readings = sm.readAllSensors()
            let commands = eng.evaluate(
                physicalFans: physicalFans,
                sensors: readings,
                config: cfg,
                deltaTime: dt,
                hardwareModel: hwModel
            )
            let groups = FanControlEngine.buildFanGroups(
                physicalFans: physicalFans,
                linkDualExhaust: cfg.linkDualExhaust,
                hardwareModel: hwModel
            )
            let cmdMap = Dictionary(uniqueKeysWithValues: commands.map { ($0.groupId, $0) })

            let fanStatuses: [FanGroupStatus] = groups.map { g in
                let cmd = cmdMap[g.id]
                let avgCurrent = g.fans.map(\.currentRPM).reduce(0, +) / Double(max(1, g.fans.count))
                let minRPM = g.fans.map(\.minRPM).min() ?? 1000
                let maxRPM = g.fans.map(\.maxRPM).max() ?? 3600
                return FanGroupStatus(
                    id: g.id,
                    displayName: g.name,
                    fanIndices: g.fans.map(\.index),
                    physicalFans: g.fans,
                    minRPM: minRPM,
                    currentRPM: avgCurrent,
                    maxRPM: maxRPM,
                    commandedRPM: cmd?.targetRPM,
                    mode: cfg.fanModes[g.id] ?? .auto,
                    isForcedActive: g.fans.contains(where: \.isForcedMode),
                    emergencyOverrideActive: cmd?.emergencyOverrideActive ?? false,
                    ruleEvaluations: cmd?.ruleEvaluations ?? []
                )
            }
            let comp = checkComp ? HardwareInfo.detectCompetingFanController() : nil
            return (fanStatuses, readings, comp)
        }.value

        daemonConnected = false
        daemonPID = nil
        fans = snapshot.0
        sensors = snapshot.1
        if checkComp {
            competingController = snapshot.2
        }
    }

    // MARK: - Config Mutations

    public func updateConfig(_ mutate: (inout FanboyConfig) -> Void, installDaemonIfNeeded: Bool = false) {
        var next = config
        mutate(&next)
        config = next
        if daemonConnected {
            sendConfigToDaemon(next)
        } else if installDaemonIfNeeded {
            pendingConfigAfterInstall = next
            runPrivilegedInstallScript(uninstall: false)
        }
    }

    public func setFanMode(groupId: String, mode: FanControlMode) {
        let needsDaemon = !mode.isAuto
        updateConfig({ cfg in
            cfg.fanModes[groupId] = mode
            let allAuto = cfg.fanModes.values.allSatisfy(\.isAuto)
            cfg.activePresetName = allAuto ? "Auto" : "Custom*"
        }, installDaemonIfNeeded: needsDaemon)
    }

    public func applyPreset(named name: String) {
        if name == "Auto" {
            revertAllToAuto()
            return
        }
        guard let preset = config.presets.first(where: { $0.name == name }) else { return }
        let currentFanIds = fans.map(\.id)
        updateConfig({ cfg in
            if let wildcardMode = preset.fanModes["*"], !currentFanIds.isEmpty {
                var resolved: [String: FanControlMode] = [:]
                for fid in currentFanIds {
                    resolved[fid] = preset.fanModes[fid] ?? wildcardMode
                }
                cfg.fanModes = resolved
            } else {
                cfg.fanModes = preset.fanModes
            }
            cfg.activePresetName = preset.name
        }, installDaemonIfNeeded: true)
    }

    public func saveCurrentAsPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "Auto", trimmed != "Custom*" else { return }
        updateConfig { cfg in
            cfg.presets.removeAll { $0.name == trimmed }
            cfg.presets.append(FanPreset(name: trimmed, fanModes: cfg.fanModes))
            cfg.activePresetName = trimmed
        }
    }

    public func deletePreset(id: UUID) {
        updateConfig { cfg in
            if let victim = cfg.presets.first(where: { $0.id == id }) {
                if cfg.activePresetName == victim.name {
                    cfg.activePresetName = "Custom*"
                }
                cfg.presets.removeAll { $0.id == id }
            }
        }
    }

    public func revertAllToAuto() {
        var next = config
        for k in next.fanModes.keys {
            next.fanModes[k] = .auto
        }
        next.activePresetName = "Auto"
        config = next

        guard daemonConnected else { return }
        inFlightConfigMutations += 1
        let ipcClient = self.ipc
        Task {
            defer { inFlightConfigMutations = max(0, inFlightConfigMutations - 1) }
            let res = await Task.detached(priority: .userInitiated) {
                try ipcClient.send(.revertAllToAuto)
            }.result
            if case .success(.status(let st)) = res {
                applyDaemonStatus(st, fromMutation: true)
            } else if case .failure(let err) = res {
                lastError = err.localizedDescription
            }
        }
    }

    public func toggleMenuBarSensor(_ sensorId: String) {
        updateConfig { cfg in
            if let idx = cfg.menuBar.pinnedSensorIds.firstIndex(of: sensorId) {
                cfg.menuBar.pinnedSensorIds.remove(at: idx)
            } else {
                cfg.menuBar.pinnedSensorIds.append(sensorId)
            }
        }
    }

    public func addSensorToFirstFan(_ sensor: SensorReading) {
        guard let firstFan = fans.first else { return }
        pendingAddSensorId = sensor.id
        editingFanGroupId = firstFan.id
    }

    private func sendConfigToDaemon(_ cfg: FanboyConfig) {
        inFlightConfigMutations += 1
        let ipcClient = self.ipc
        Task {
            defer { inFlightConfigMutations = max(0, inFlightConfigMutations - 1) }
            let res: Result<IPCResponse, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try ipcClient.send(.setConfig(cfg)))
                } catch {
                    return .failure(error)
                }
            }.value

            switch res {
            case .success(.status(let st)):
                applyDaemonStatus(st, fromMutation: true)
                lastError = st.lastWriteError
            case .success(.error(let msg)):
                lastError = msg
            case .success(.pong):
                break
            case .failure(let err):
                // If daemon isn't installed yet, keep local preview updated cleanly.
                if daemonConnected {
                    lastError = err.localizedDescription
                }
            }
        }
    }

    // MARK: - Helpers

    public var filteredSensors: [SensorReading] {
        let q = sensorSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return sensors }
        return sensors.filter {
            $0.name.localizedCaseInsensitiveContains(q) ||
            ($0.rawKey?.localizedCaseInsensitiveContains(q) ?? false) ||
            $0.category.rawValue.localizedCaseInsensitiveContains(q)
        }
    }

    /// Single-quotes a POSIX shell argument safely so `$()`, backticks, spaces, and quotes cannot expand.
    private static func posixSingleQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Escapes a string for embedding inside an AppleScript double-quoted string literal.
    private static func appleScriptEscaped(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    public func runPrivilegedInstallScript(uninstall: Bool = false) {
        guard !isInstallingDaemon else { return }
        let cwdScript = FileManager.default.currentDirectoryPath + "/Packaging/build_and_install.sh"
        let scriptCandidates = [
            Bundle.main.resourceURL?.appendingPathComponent("install_daemon.sh").path,
            cwdScript
        ].compactMap { $0 }

        guard let scriptPath = scriptCandidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            lastError = "Installer script not found inside Fanboy.app."
            return
        }

        isInstallingDaemon = true
        lastError = nil

        let flag = uninstall ? "--uninstall-daemon" : "--install-daemon"
        let shellCommand = "\(Self.posixSingleQuoted(scriptPath)) \(flag)"
        let cmd = "do shell script \"\(Self.appleScriptEscaped(shellCommand))\" with administrator privileges"

        Task.detached {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", cmd]
            let errPipe = Pipe()
            proc.standardError = errPipe
            try? proc.run()
            proc.waitUntilExit()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)

            if proc.terminationStatus == 0 {
                // Give launchd a brief moment to bind /var/run/fanboyd.sock
                try? await Task.sleep(for: .milliseconds(700))
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isInstallingDaemon = false
                if proc.terminationStatus != 0 {
                    self.pendingConfigAfterInstall = nil
                    if let errStr, !errStr.isEmpty, !errStr.localizedCaseInsensitiveContains("User canceled") {
                        self.lastError = errStr
                    }
                } else {
                    self.lastError = nil
                }
            }
            await self.pollOnce()
        }
    }
}
