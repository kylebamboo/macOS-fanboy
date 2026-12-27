import Foundation

// MARK: - Constants & Paths

public enum FanboyPaths {
    public static let supportDirectory = "/Library/Application Support/Fanboy"
    public static let configPath = "/Library/Application Support/Fanboy/config.json"
    public static let daemonBinaryPath = "/Library/Application Support/Fanboy/fanboyd"
    public static let socketPath = "/var/run/fanboyd.sock"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/io.fanboy.daemon.plist"
    public static let launchDaemonLabel = "io.fanboy.daemon"
    public static let logPath = "/var/log/fanboyd.log"
}

// MARK: - Sensors

public enum SensorCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case summary = "Averages & Peaks"
    case airflow = "Airflow"
    case cpu = "CPU"
    case gpu = "GPU"
    case storage = "Storage"
    case battery = "Battery"
    case system = "Power & System"

    public var id: String { rawValue }
}

public struct SensorReading: Codable, Sendable, Equatable, Identifiable {
    public let id: String          // e.g. "virtual.cpu.avg", "smc.TaFL", "hid.nand"
    public let name: String        // e.g. "CPU Core Average"
    public let shortName: String   // e.g. "CPU" for menu bar
    public let category: SensorCategory
    public let isVirtual: Bool
    public let rawKey: String?     // e.g. "TaFL"
    public let celsius: Double

    public init(
        id: String,
        name: String,
        shortName: String,
        category: SensorCategory,
        isVirtual: Bool,
        rawKey: String? = nil,
        celsius: Double
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.category = category
        self.isVirtual = isVirtual
        self.rawKey = rawKey
        self.celsius = celsius
    }
}

public enum VirtualSensorID {
    public static let cpuCoreAverage = "virtual.cpu.avg"
    public static let cpuCoreMax = "virtual.cpu.max"
    public static let cpuPerfAverage = "virtual.cpu.perf.avg"
    public static let cpuEffAverage = "virtual.cpu.eff.avg"
    public static let gpuCoreAverage = "virtual.gpu.avg"
    public static let gpuCoreMax = "virtual.gpu.max"
    public static let airflowAverage = "virtual.airflow.avg"
    public static let storageAverage = "virtual.storage.avg"

    public static func fallbackShortName(for id: String) -> String {
        switch id {
        case cpuCoreAverage: return "CPU"
        case cpuCoreMax: return "CPU Max"
        case cpuPerfAverage: return "CPU-P"
        case cpuEffAverage: return "CPU-E"
        case gpuCoreAverage: return "GPU"
        case gpuCoreMax: return "GPU Max"
        case airflowAverage: return "Air"
        case storageAverage: return "SSD"
        default:
            if id.hasPrefix("smc.") {
                return String(id.dropFirst(4))
            }
            return "Temp"
        }
    }
}

// MARK: - Fan Hardware Readings

public struct PhysicalFanInfo: Codable, Sendable, Equatable, Identifiable {
    public let index: Int
    public let name: String
    public let currentRPM: Double
    public let minRPM: Double
    public let maxRPM: Double
    public let targetRPM: Double
    public let isForcedMode: Bool

    public var id: Int { index }

    public init(
        index: Int,
        name: String,
        currentRPM: Double,
        minRPM: Double,
        maxRPM: Double,
        targetRPM: Double,
        isForcedMode: Bool
    ) {
        self.index = index
        self.name = name
        self.currentRPM = currentRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.targetRPM = targetRPM
        self.isForcedMode = isForcedMode
    }
}

// MARK: - Fan Control Configuration

public struct SensorRule: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var sensorId: String
    public var sensorName: String
    public var minTemp: Double
    public var maxTemp: Double
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        sensorId: String,
        sensorName: String,
        minTemp: Double = 55,
        maxTemp: Double = 85,
        enabled: Bool = true
    ) {
        self.id = id
        self.sensorId = sensorId
        self.sensorName = sensorName
        self.minTemp = minTemp
        self.maxTemp = maxTemp
        self.enabled = enabled
    }
}

public enum FanControlMode: Codable, Sendable, Equatable {
    case auto
    case constant(rpm: Double)
    case sensorBased(rules: [SensorRule])

    public var isAuto: Bool {
        if case .auto = self { return true }
        return false
    }

    public var shortLabel: String {
        switch self {
        case .auto:
            return "Auto"
        case .constant(let rpm):
            return "\(Int(rpm.rounded())) RPM"
        case .sensorBased(let rules):
            let active = rules.filter(\.enabled)
            if active.isEmpty {
                return "Auto"
            }
            if active.count == 1 {
                return "Based on \(active[0].sensorName)"
            }
            let names = active.prefix(2).map { compactRuleSensorName($0.sensorName) }
            let joined = names.joined(separator: " ∨ ")
            if active.count > 2 {
                return "\(joined) +\(active.count - 2)"
            }
            return joined
        }
    }
}

public func compactRuleSensorName(_ name: String) -> String {
    switch name {
    case "CPU Core Average": return "CPU Avg"
    case "CPU Core Max": return "CPU Max"
    case "CPU Performance Core Average": return "CPU P-Avg"
    case "CPU Efficiency Core Average": return "CPU E-Avg"
    case "GPU Core Average": return "GPU Avg"
    case "GPU Core Max": return "GPU Max"
    case "Airflow Average": return "Airflow"
    case "SSD / NAND Average": return "SSD Avg"
    default:
        if name.count > 14 {
            return String(name.prefix(13)) + "…"
        }
        return name
    }
}

public struct SmoothingConfig: Codable, Sendable, Equatable {
    /// Exponential moving average alpha (0.1 = very smooth, 1.0 = raw instantaneous)
    public var emaAlpha: Double
    /// Degrees C below peak-trigger temperature before allowing RPM to step down
    public var hysteresisCelsius: Double
    /// Maximum RPM increase per second
    public var maxRampUpRPMPerSec: Double
    /// Maximum RPM decrease per second
    public var maxRampDownRPMPerSec: Double
    /// Control loop poll interval in seconds
    public var pollIntervalSeconds: Double

    public init(
        emaAlpha: Double = 0.35,
        hysteresisCelsius: Double = 2.0,
        maxRampUpRPMPerSec: Double = 450,
        maxRampDownRPMPerSec: Double = 160,
        pollIntervalSeconds: Double = 1.0
    ) {
        self.emaAlpha = emaAlpha
        self.hysteresisCelsius = hysteresisCelsius
        self.maxRampUpRPMPerSec = maxRampUpRPMPerSec
        self.maxRampDownRPMPerSec = maxRampDownRPMPerSec
        self.pollIntervalSeconds = pollIntervalSeconds
    }
}

public struct FailsafeConfig: Codable, Sendable, Equatable {
    /// Revert all fans to macOS Auto when daemon terminates cleanly or on signal
    public var revertToAutoOnExit: Bool
    /// Consecutive failed sensor reads before reverting fans to macOS Auto
    public var maxConsecutiveSensorFailures: Int
    /// Emergency temperature (°C): if any CPU/GPU core hits this, override fan to max RPM
    public var emergencyTempCelsius: Double

    public init(
        revertToAutoOnExit: Bool = true,
        maxConsecutiveSensorFailures: Int = 5,
        emergencyTempCelsius: Double = 98.0
    ) {
        self.revertToAutoOnExit = revertToAutoOnExit
        self.maxConsecutiveSensorFailures = maxConsecutiveSensorFailures
        self.emergencyTempCelsius = emergencyTempCelsius
    }
}

public struct MenuBarConfig: Codable, Sendable, Equatable {
    public var showRPM: Bool
    public var pinnedSensorIds: [String]

    public init(
        showRPM: Bool = true,
        pinnedSensorIds: [String] = [VirtualSensorID.cpuCoreAverage, VirtualSensorID.gpuCoreAverage]
    ) {
        self.showRPM = showRPM
        self.pinnedSensorIds = pinnedSensorIds
    }
}

public struct FanPreset: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var fanModes: [String: FanControlMode]

    public init(id: UUID = UUID(), name: String, fanModes: [String: FanControlMode]) {
        self.id = id
        self.name = name
        self.fanModes = fanModes
    }
}

public struct FanboyConfig: Codable, Sendable, Equatable {
    /// When true and 2 identical exhaust fans exist (e.g., Mac Studio), present & control as one "Dual-fan exhaust"
    public var linkDualExhaust: Bool
    /// Fan control mode keyed by fan group ID ("dual-exhaust" or "fan-0", "fan-1", ...)
    public var fanModes: [String: FanControlMode]
    public var smoothing: SmoothingConfig
    public var failsafe: FailsafeConfig
    public var menuBar: MenuBarConfig
    public var presets: [FanPreset]
    public var activePresetName: String?

    public init(
        linkDualExhaust: Bool = true,
        fanModes: [String: FanControlMode] = [:],
        smoothing: SmoothingConfig = SmoothingConfig(),
        failsafe: FailsafeConfig = FailsafeConfig(),
        menuBar: MenuBarConfig = MenuBarConfig(),
        presets: [FanPreset] = [],
        activePresetName: String? = "Auto"
    ) {
        self.linkDualExhaust = linkDualExhaust
        self.fanModes = fanModes
        self.smoothing = smoothing
        self.failsafe = failsafe
        self.menuBar = menuBar
        self.presets = presets
        self.activePresetName = activePresetName
    }

    public static func defaultConfig() -> FanboyConfig {
        let balancedPreset = FanPreset(
            name: "CPU ∨ GPU Balanced",
            fanModes: [
                "*": .sensorBased(rules: [
                    SensorRule(
                        sensorId: VirtualSensorID.cpuCoreAverage,
                        sensorName: "CPU Core Average",
                        minTemp: 55,
                        maxTemp: 85
                    ),
                    SensorRule(
                        sensorId: VirtualSensorID.gpuCoreAverage,
                        sensorName: "GPU Core Average",
                        minTemp: 50,
                        maxTemp: 80
                    )
                ])
            ]
        )
        return FanboyConfig(
            linkDualExhaust: true,
            fanModes: [:],
            smoothing: SmoothingConfig(),
            failsafe: FailsafeConfig(),
            menuBar: MenuBarConfig(),
            presets: [balancedPreset],
            activePresetName: "Auto"
        )
    }

    /// Clamps all numeric fields to safe, finite bounds so invalid/NaN client configs
    /// can never poison smoothing state or disable thermal failsafes.
    public func sanitized() -> FanboyConfig {
        func clampFinite(_ v: Double, fallback: Double, min lo: Double, max hi: Double) -> Double {
            guard v.isFinite else { return fallback }
            return Swift.min(Swift.max(v, lo), hi)
        }

        func sanitizeMode(_ mode: FanControlMode) -> FanControlMode {
            switch mode {
            case .auto:
                return .auto
            case .constant(let rpm):
                return .constant(rpm: clampFinite(rpm, fallback: 1500, min: 0, max: 12_000))
            case .sensorBased(let rules):
                let cleanRules = rules.map { r -> SensorRule in
                    let minT = clampFinite(r.minTemp, fallback: 55, min: 15, max: 105)
                    let maxT = clampFinite(r.maxTemp, fallback: 85, min: minT + 2, max: 110)
                    return SensorRule(
                        id: r.id,
                        sensorId: r.sensorId,
                        sensorName: r.sensorName,
                        minTemp: minT,
                        maxTemp: maxT,
                        enabled: r.enabled
                    )
                }
                return .sensorBased(rules: cleanRules)
            }
        }

        var copy = self
        copy.smoothing = SmoothingConfig(
            emaAlpha: clampFinite(smoothing.emaAlpha, fallback: 0.35, min: 0.05, max: 1.0),
            hysteresisCelsius: clampFinite(smoothing.hysteresisCelsius, fallback: 2.0, min: 0.0, max: 15.0),
            maxRampUpRPMPerSec: clampFinite(smoothing.maxRampUpRPMPerSec, fallback: 450, min: 25, max: 5000),
            maxRampDownRPMPerSec: clampFinite(smoothing.maxRampDownRPMPerSec, fallback: 160, min: 25, max: 5000),
            pollIntervalSeconds: clampFinite(smoothing.pollIntervalSeconds, fallback: 1.0, min: 0.5, max: 5.0)
        )
        copy.failsafe = FailsafeConfig(
            revertToAutoOnExit: failsafe.revertToAutoOnExit,
            maxConsecutiveSensorFailures: min(max(failsafe.maxConsecutiveSensorFailures, 1), 60),
            emergencyTempCelsius: clampFinite(failsafe.emergencyTempCelsius, fallback: 98.0, min: 75.0, max: 108.0)
        )
        copy.fanModes = fanModes.mapValues(sanitizeMode)
        copy.presets = presets.map { p in
            FanPreset(id: p.id, name: p.name, fanModes: p.fanModes.mapValues(sanitizeMode))
        }
        return copy
    }
}

// MARK: - Live Runtime Status (Daemon -> UI)

public struct RuleEvaluation: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let sensorId: String
    public let sensorName: String
    public let rawTemp: Double
    public let smoothedTemp: Double
    public let demandedRPM: Double
    public let demandFraction: Double // 0...1
    public let isWinning: Bool

    public init(
        id: UUID,
        sensorId: String,
        sensorName: String,
        rawTemp: Double,
        smoothedTemp: Double,
        demandedRPM: Double,
        demandFraction: Double,
        isWinning: Bool
    ) {
        self.id = id
        self.sensorId = sensorId
        self.sensorName = sensorName
        self.rawTemp = rawTemp
        self.smoothedTemp = smoothedTemp
        self.demandedRPM = demandedRPM
        self.demandFraction = demandFraction
        self.isWinning = isWinning
    }
}

public struct FanGroupStatus: Codable, Sendable, Equatable, Identifiable {
    public let id: String                  // "dual-exhaust" or "fan-0"
    public let displayName: String         // "Dual-fan exhaust" or "Fan 1"
    public let fanIndices: [Int]
    public let physicalFans: [PhysicalFanInfo]
    public let minRPM: Double
    public let currentRPM: Double
    public let maxRPM: Double
    public let commandedRPM: Double?       // nil when in Auto mode
    public let mode: FanControlMode
    public let isForcedActive: Bool
    public let emergencyOverrideActive: Bool
    public let ruleEvaluations: [RuleEvaluation]

    public var winningRule: RuleEvaluation? {
        ruleEvaluations.first(where: \.isWinning)
    }

    public init(
        id: String,
        displayName: String,
        fanIndices: [Int],
        physicalFans: [PhysicalFanInfo],
        minRPM: Double,
        currentRPM: Double,
        maxRPM: Double,
        commandedRPM: Double?,
        mode: FanControlMode,
        isForcedActive: Bool,
        emergencyOverrideActive: Bool = false,
        ruleEvaluations: [RuleEvaluation] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.fanIndices = fanIndices
        self.physicalFans = physicalFans
        self.minRPM = minRPM
        self.currentRPM = currentRPM
        self.maxRPM = maxRPM
        self.commandedRPM = commandedRPM
        self.mode = mode
        self.isForcedActive = isForcedActive
        self.emergencyOverrideActive = emergencyOverrideActive
        self.ruleEvaluations = ruleEvaluations
    }
}

public struct DaemonStatus: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let daemonVersion: String
    public let daemonPID: Int32
    public let uptimeSeconds: Double
    public let hardwareModel: String
    public let fans: [FanGroupStatus]
    public let sensors: [SensorReading]
    public let config: FanboyConfig
    public let failsafeTriggered: Bool
    public let failsafeReason: String?
    public let competingControllerDetected: String?
    public let lastWriteError: String?

    public init(
        timestamp: Date,
        daemonVersion: String,
        daemonPID: Int32,
        uptimeSeconds: Double,
        hardwareModel: String,
        fans: [FanGroupStatus],
        sensors: [SensorReading],
        config: FanboyConfig,
        failsafeTriggered: Bool = false,
        failsafeReason: String? = nil,
        competingControllerDetected: String? = nil,
        lastWriteError: String? = nil
    ) {
        self.timestamp = timestamp
        self.daemonVersion = daemonVersion
        self.daemonPID = daemonPID
        self.uptimeSeconds = uptimeSeconds
        self.hardwareModel = hardwareModel
        self.fans = fans
        self.sensors = sensors
        self.config = config
        self.failsafeTriggered = failsafeTriggered
        self.failsafeReason = failsafeReason
        self.competingControllerDetected = competingControllerDetected
        self.lastWriteError = lastWriteError
    }
}

// MARK: - IPC Protocol

public enum IPCRequest: Codable, Sendable {
    case ping
    case getStatus
    case setConfig(FanboyConfig)
    case revertAllToAuto
}

public enum IPCResponse: Codable, Sendable {
    case pong(version: String)
    case status(DaemonStatus)
    case error(String)
}
