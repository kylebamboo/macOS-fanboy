import Foundation
import Darwin
import FanboyCore

let kDaemonVersion = "1.0.0"

func logMessage(_ msg: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    let line = "[\(ts)] [fanboyd] \(msg)\n"
    fputs(line, stderr)
    fflush(stderr)
}

/// Checks whether a peer UID is root or a member of the macOS `admin` group.
func isAuthorizedPeer(uid: uid_t, gid: gid_t) -> Bool {
    if uid == 0 { return true }
    guard let adminGrp = getgrnam("admin") else { return false }
    let adminGid = adminGrp.pointee.gr_gid
    if gid == adminGid { return true }

    guard let pw = getpwuid(uid), let userName = pw.pointee.pw_name else { return false }
    var ngroups: Int32 = 32
    var groups = [Int32](repeating: 0, count: Int(ngroups))
    if getgrouplist(userName, Int32(pw.pointee.pw_gid), &groups, &ngroups) < 0, ngroups > 0 {
        groups = [Int32](repeating: 0, count: Int(ngroups))
        guard getgrouplist(userName, Int32(pw.pointee.pw_gid), &groups, &ngroups) >= 0 else {
            return false
        }
    }
    for i in 0..<Int(ngroups) {
        if gid_t(groups[i]) == adminGid {
            return true
        }
    }
    return false
}

final class FanboyDaemon: @unchecked Sendable {
    private let smc = SMCClient()
    private let sensorManager: SensorManager
    private let engine = FanControlEngine()
    private let stateLock = NSLock()

    private let dryRun: Bool
    private let socketPath: String
    private let configPath: String
    private let startTime = Date()
    private let hardwareModel = HardwareInfo.modelIdentifier()

    private var config: FanboyConfig
    private var latestStatus: DaemonStatus?
    private var lastTickDate = Date()
    private var lastCompetitorCheck = Date.distantPast
    private var competingController: String?
    private var lastWriteError: String?
    private var weForcedFanIndices = Set<Int>()

    private var serverFD: Int32 = -1
    private var isShuttingDown = false
    private let controlQueue = DispatchQueue(label: "io.fanboy.daemon.control", qos: .utility)
    private let acceptQueue = DispatchQueue(label: "io.fanboy.daemon.ipc", qos: .userInitiated)
    private var timer: DispatchSourceTimer?

    init(dryRun: Bool, socketPath: String, configPath: String) {
        self.dryRun = dryRun
        self.socketPath = socketPath
        self.configPath = configPath
        self.sensorManager = SensorManager(smc: smc)
        self.config = ConfigStore.load(from: configPath)
    }

    func start() throws {
        try smc.open()
        sensorManager.discoverIfNeeded()

        logMessage("Starting fanboyd v\(kDaemonVersion) on \(hardwareModel) (uid=\(getuid()), dryRun=\(dryRun))")

        // Ensure config file exists on disk so user/GUI has a consistent baseline.
        if !FileManager.default.fileExists(atPath: configPath) {
            do {
                try ConfigStore.save(config, to: configPath)
                logMessage("Wrote default configuration to \(configPath)")
            } catch {
                logMessage("Warning: could not write initial config: \(error.localizedDescription)")
            }
        }

        // Run an initial tick immediately before accepting IPC so status is ready right away.
        runControlTick()

        try startSocketServer()
        startControlTimer()
    }

    func shutdown(reason: String) {
        stateLock.lock()
        if isShuttingDown {
            stateLock.unlock()
            return
        }
        isShuttingDown = true
        let shouldRevert = config.failsafe.revertToAutoOnExit
        let fdToClose = serverFD
        serverFD = -1
        stateLock.unlock()

        logMessage("Shutting down (\(reason))...")

        if fdToClose >= 0 {
            Darwin.close(fdToClose)
        }
        unlink(socketPath)

        // Drain controlQueue so no in-flight tick can write SMC after failsafe auto-revert
        // or access SMC after smc.close().
        controlQueue.sync {
            self.timer?.cancel()
            self.timer = nil

            if shouldRevert && !self.dryRun {
                self.revertAllPhysicalFansToAuto(logPrefix: "Failsafe on exit")
            }
            self.smc.close()
        }
        logMessage("fanboyd stopped cleanly.")
    }

    // MARK: - Control Loop

    private func startControlTimerLockedOnControlQueue() {
        let t = DispatchSource.makeTimerSource(queue: controlQueue)
        stateLock.lock()
        let interval = max(0.5, min(config.smoothing.pollIntervalSeconds, 5.0))
        stateLock.unlock()

        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in
            self?.runControlTick()
        }
        t.resume()
        timer = t
    }

    private func startControlTimer() {
        controlQueue.sync {
            self.startControlTimerLockedOnControlQueue()
        }
    }

    private func rescheduleTimerIfNeededOnControlQueue(oldInterval: Double, newInterval: Double) {
        let clampedOld = max(0.5, min(oldInterval, 5.0))
        let clampedNew = max(0.5, min(newInterval, 5.0))
        guard abs(clampedOld - clampedNew) > 0.05 else { return }
        timer?.cancel()
        timer = nil
        startControlTimerLockedOnControlQueue()
    }

    private func runControlTick() {
        let now = Date()
        stateLock.lock()
        if isShuttingDown {
            stateLock.unlock()
            return
        }
        let currentConfig = config
        let dt = now.timeIntervalSince(lastTickDate)
        lastTickDate = now
        let shouldCheckCompetitor = now.timeIntervalSince(lastCompetitorCheck) >= 15.0
        if shouldCheckCompetitor {
            lastCompetitorCheck = now
        }
        stateLock.unlock()

        if shouldCheckCompetitor {
            let detected = HardwareInfo.detectCompetingFanController()
            stateLock.lock()
            competingController = detected
            stateLock.unlock()
        }

        let physicalFans = smc.readPhysicalFans()
        let sensors = sensorManager.readAllSensors()
        let commands = engine.evaluate(
            physicalFans: physicalFans,
            sensors: sensors,
            config: currentConfig,
            deltaTime: dt,
            hardwareModel: hardwareModel
        )

        let groups = FanControlEngine.buildFanGroups(
            physicalFans: physicalFans,
            linkDualExhaust: currentConfig.linkDualExhaust,
            hardwareModel: hardwareModel
        )

        var writeErr: String? = nil
        if !dryRun {
            let groupById = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })

            for cmd in commands {
                if let targetRPM = cmd.targetRPM {
                    let groupFans = groupById[cmd.groupId]?.fans ?? []
                    let groupMin = groupFans.map(\.minRPM).min() ?? 1000
                    let groupMax = groupFans.map(\.maxRPM).max() ?? 3600
                    let groupSpan = max(1.0, groupMax - groupMin)
                    let groupFrac = min(max((targetRPM - groupMin) / groupSpan, 0.0), 1.0)

                    for idx in cmd.fanIndices {
                        // Scale proportionally if two linked fans have different hardware RPM bounds
                        // (e.g., 14"/16" MacBook Pro Left 1350-5399 vs Right 1458-5832).
                        let perFanRPM: Double
                        if let pf = groupFans.first(where: { $0.index == idx }),
                           (abs(pf.minRPM - groupMin) > 25 || abs(pf.maxRPM - groupMax) > 25) {
                            perFanRPM = pf.minRPM + groupFrac * (pf.maxRPM - pf.minRPM)
                        } else {
                            perFanRPM = targetRPM
                        }

                        do {
                            try smc.setFanTargetRPM(index: idx, rpm: perFanRPM)
                            weForcedFanIndices.insert(idx)
                        } catch {
                            writeErr = error.localizedDescription
                            logMessage("SMC write error for fan \(idx): \(error.localizedDescription)")
                        }
                    }
                } else {
                    // Auto mode: revert any fan we previously forced (or if failsafe triggered and fan is forced)
                    for idx in cmd.fanIndices {
                        let fanIsForced = physicalFans.first(where: { $0.index == idx })?.isForcedMode ?? false
                        if weForcedFanIndices.contains(idx) || (engine.failsafeTriggered && fanIsForced) {
                            do {
                                try smc.setFanAuto(index: idx)
                                weForcedFanIndices.remove(idx)
                            } catch {
                                writeErr = error.localizedDescription
                                logMessage("SMC auto-revert error for fan \(idx): \(error.localizedDescription)")
                            }
                        }
                    }
                }
            }

            // If every fan is in Auto mode, also release Apple Silicon `Ftst` lock if present.
            if weForcedFanIndices.isEmpty && commands.allSatisfy({ $0.targetRPM == nil }) {
                smc.releaseThermalTestLockIfPresent()
            }
        }

        // Build FanGroupStatus snapshot
        let cmdMap = Dictionary(uniqueKeysWithValues: commands.map { ($0.groupId, $0) })

        let fanStatuses: [FanGroupStatus] = groups.map { g in
            let cmd = cmdMap[g.id]
            let avgCurrent = g.fans.map(\.currentRPM).reduce(0, +) / Double(max(1, g.fans.count))
            let minRPM = g.fans.map(\.minRPM).min() ?? 1000
            let maxRPM = g.fans.map(\.maxRPM).max() ?? 3600
            let isForced = g.fans.contains(where: \.isForcedMode)
            return FanGroupStatus(
                id: g.id,
                displayName: g.name,
                fanIndices: g.fans.map(\.index),
                physicalFans: g.fans,
                minRPM: minRPM,
                currentRPM: avgCurrent,
                maxRPM: maxRPM,
                commandedRPM: cmd?.targetRPM,
                mode: cmd?.mode ?? (currentConfig.fanModes[g.id] ?? .auto),
                isForcedActive: isForced,
                emergencyOverrideActive: cmd?.emergencyOverrideActive ?? false,
                ruleEvaluations: cmd?.ruleEvaluations ?? []
            )
        }

        stateLock.lock()
        lastWriteError = writeErr
        let status = DaemonStatus(
            timestamp: now,
            daemonVersion: kDaemonVersion,
            daemonPID: getpid(),
            uptimeSeconds: now.timeIntervalSince(startTime),
            hardwareModel: hardwareModel,
            fans: fanStatuses,
            sensors: sensors,
            config: currentConfig,
            failsafeTriggered: engine.failsafeTriggered,
            failsafeReason: engine.failsafeReason,
            competingControllerDetected: competingController,
            lastWriteError: writeErr
        )
        latestStatus = status
        stateLock.unlock()
    }

    private func revertAllPhysicalFansToAuto(logPrefix: String) {
        let count = smc.fanCount()
        if count > 0 {
            for i in 0..<count {
                do {
                    try smc.setFanAuto(index: i)
                    weForcedFanIndices.remove(i)
                    logMessage("\(logPrefix): reverted fan \(i) to macOS Auto")
                } catch {
                    logMessage("\(logPrefix): failed to revert fan \(i): \(error.localizedDescription)")
                }
            }
        }
        smc.releaseThermalTestLockIfPresent()
    }

    // MARK: - Unix Domain Socket IPC Server

    private func startSocketServer() throws {
        unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCError.socketCreationFailed(errno)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard pathBytes.count <= maxLen else {
            Darwin.close(fd)
            throw IPCError.connectFailed("Socket path too long")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for i in 0..<pathBytes.count {
                raw[i] = pathBytes[i]
            }
            raw[pathBytes.count] = 0
        }

        // Restrict umask around bind() so the socket is never world-accessible before chown/chmod.
        let prevUmask = umask(0o077)
        let bindRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0 else {
            let errCode = errno
            _ = umask(prevUmask)
            let msg = String(cString: strerror(errCode))
            Darwin.close(fd)
            throw IPCError.ioFailed("bind(\(socketPath)) failed: \(msg)")
        }

        // Allow root and macOS admin group members to communicate with fanboyd.
        if let adminGrp = getgrnam("admin") {
            _ = chown(socketPath, 0, adminGrp.pointee.gr_gid)
        }
        _ = chmod(socketPath, 0o660)
        _ = umask(prevUmask)

        guard Darwin.listen(fd, 16) == 0 else {
            let msg = String(cString: strerror(errno))
            Darwin.close(fd)
            throw IPCError.ioFailed("listen failed: \(msg)")
        }

        serverFD = fd
        logMessage("Listening on Unix socket \(socketPath)")

        acceptQueue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    private func acceptLoop() {
        while true {
            stateLock.lock()
            let shuttingDown = isShuttingDown
            let fd = serverFD
            stateLock.unlock()
            if shuttingDown || fd < 0 { break }

            let clientFD = Darwin.accept(fd, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                if shuttingDown { break }
                usleep(50_000)
                continue
            }

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer { Darwin.close(fd) }

        var tv = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        let hasPeer = (getpeereid(fd, &peerUID, &peerGID) == 0)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        let response: IPCResponse
        do {
            let data = try IPCClient.readLine(fd: fd)
            let req = try decoder.decode(IPCRequest.self, from: data)
            response = handleRequest(req, authorized: hasPeer && isAuthorizedPeer(uid: peerUID, gid: peerGID))
        } catch {
            response = .error(error.localizedDescription)
        }

        if var payload = try? encoder.encode(response) {
            payload.append(0x0A)
            try? IPCClient.writeAll(fd: fd, data: payload)
        }
    }

    private func handleRequest(_ request: IPCRequest, authorized: Bool) -> IPCResponse {
        switch request {
        case .ping:
            return .pong(version: kDaemonVersion)

        case .getStatus:
            stateLock.lock()
            let st = latestStatus
            stateLock.unlock()
            if let st {
                return .status(st)
            }
            return .error("Status not ready yet")

        case .setConfig(let rawConfig):
            guard authorized else { return .error(IPCError.unauthorized.localizedDescription) }
            let sanitizedConfig = rawConfig.sanitized()

            // Serialize config persistence, timer updates, and immediate tick on controlQueue.
            controlQueue.sync {
                self.stateLock.lock()
                let oldInterval = self.config.smoothing.pollIntervalSeconds
                self.config = sanitizedConfig
                self.stateLock.unlock()

                do {
                    try ConfigStore.save(sanitizedConfig, to: self.configPath)
                } catch {
                    logMessage("Warning: failed to persist config: \(error.localizedDescription)")
                }

                self.rescheduleTimerIfNeededOnControlQueue(
                    oldInterval: oldInterval,
                    newInterval: sanitizedConfig.smoothing.pollIntervalSeconds
                )
                self.runControlTick()
            }

            stateLock.lock()
            let st = latestStatus
            stateLock.unlock()
            if let st { return .status(st) }
            return .error("Updated config but status unavailable")

        case .revertAllToAuto:
            guard authorized else { return .error(IPCError.unauthorized.localizedDescription) }
            controlQueue.sync {
                self.stateLock.lock()
                var updated = self.config
                for key in updated.fanModes.keys {
                    updated.fanModes[key] = .auto
                }
                updated.activePresetName = "Auto"
                self.config = updated
                self.stateLock.unlock()

                try? ConfigStore.save(updated, to: self.configPath)

                if !self.dryRun {
                    self.revertAllPhysicalFansToAuto(logPrefix: "User requested Auto")
                }
                self.engine.resetState()
                self.runControlTick()
            }

            stateLock.lock()
            let st = latestStatus
            stateLock.unlock()
            if let st { return .status(st) }
            return .error("Reverted to auto but status unavailable")
        }
    }
}

// MARK: - Entry Point

let args = CommandLine.arguments
let dryRun = args.contains("--dry-run")
let once = args.contains("--once")
let socketPath = args.firstIndex(of: "--socket").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? FanboyPaths.socketPath
let configPath = args.firstIndex(of: "--config").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? FanboyPaths.configPath

if once {
    // Quick diagnostic snapshot mode (read-only, no socket or SMC writes).
    let smc = SMCClient()
    do {
        try smc.open()
        let fans = smc.readPhysicalFans()
        let sensors = SensorManager(smc: smc).readAllSensors()
        print("Hardware: \(HardwareInfo.modelIdentifier())")
        print("Fans (\(fans.count)):")
        for f in fans {
            print(String(format: "  [%d] %@: current=%.0f min=%.0f max=%.0f target=%.0f forced=%@",
                         f.index, f.name, f.currentRPM, f.minRPM, f.maxRPM, f.targetRPM, f.isForcedMode ? "yes" : "no"))
        }
        print("Sensors (\(sensors.count)):")
        for s in sensors.prefix(25) {
            print(String(format: "  [%-16s] %-32s : %.1f °C",
                         (s.category.rawValue as NSString).utf8String!,
                         (s.name as NSString).utf8String!,
                         s.celsius))
        }
        smc.close()
        exit(0)
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

let daemon = FanboyDaemon(dryRun: dryRun, socketPath: socketPath, configPath: configPath)

// Set up reliable POSIX signal traps for failsafe auto-revert on shutdown
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
signal(SIGHUP, SIG_IGN)
signal(SIGPIPE, SIG_IGN)

func makeSignalSources(for daemon: FanboyDaemon) -> [DispatchSourceSignal] {
    let sigQueue = DispatchQueue(label: "io.fanboy.daemon.signals", qos: .userInteractive)
    return [SIGTERM, SIGINT, SIGHUP].map { sig in
        let src = DispatchSource.makeSignalSource(signal: sig, queue: sigQueue)
        src.setEventHandler {
            daemon.shutdown(reason: "signal \(sig)")
            exit(0)
        }
        src.resume()
        return src
    }
}

let signalSources = makeSignalSources(for: daemon)

do {
    try daemon.start()
} catch {
    logMessage("Fatal startup error: \(error.localizedDescription)")
    exit(1)
}

withExtendedLifetime(signalSources) {
    dispatchMain()
}
