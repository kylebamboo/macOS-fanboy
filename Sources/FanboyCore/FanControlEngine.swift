import Foundation

/// Output command for a single fan group produced by FanControlEngine on each tick.
public struct FanGroupCommand: Sendable, Equatable {
    public let groupId: String
    public let displayName: String
    public let fanIndices: [Int]
    public let mode: FanControlMode
    /// nil means release to macOS Auto mode. Non-nil means force this RPM.
    public let targetRPM: Double?
    public let emergencyOverrideActive: Bool
    public let ruleEvaluations: [RuleEvaluation]
}

/// Pure, stateful fan control engine implementing:
/// - Multi-sensor OR rules (each sensor has its own min/max temp ramp; fan uses max demanded RPM)
/// - Exponential moving average (EMA) temperature smoothing
/// - Per-rule hysteresis deadband to prevent rapid spin-up/spin-down hunting
/// - Asymmetric ramp-up / ramp-down RPM rate limiting
/// - Emergency thermal override & sensor-failure failsafe
public final class FanControlEngine: @unchecked Sendable {
    private var smoothedTemps: [String: Double] = [:]
    /// Per-rule latched effective temperature (for hysteresis on cool-down)
    private var latchedRuleTemps: [UUID: Double] = [:]
    /// Last commanded RPM per fan group (for smooth ramp-rate limiting)
    private var lastCommandedRPM: [String: Double] = [:]
    private var consecutiveSensorFailures: Int = 0

    public private(set) var failsafeTriggered: Bool = false
    public private(set) var failsafeReason: String?

    public init() {}

    public func resetState() {
        smoothedTemps.removeAll()
        latchedRuleTemps.removeAll()
        lastCommandedRPM.removeAll()
        consecutiveSensorFailures = 0
        failsafeTriggered = false
        failsafeReason = nil
    }

    /// Known Mac Studio model identifiers (M1 Max/Ultra, M2 Max/Ultra, M3 Ultra, M4 Max).
    private static let macStudioModels: Set<String> = [
        "Mac13,1", "Mac13,2",
        "Mac14,13", "Mac14,14",
        "Mac15,14", "Mac16,9"
    ]

    /// Groups physical fans according to config.linkDualExhaust and hardware topology.
    /// Works across all Apple Silicon Macs:
    /// - 0 fans (MacBook Air): returns empty list
    /// - 1 fan (Mac mini, 13" MBP, base 14" MBP, 2-port iMac): returns single fan group
    /// - 2 fans (Mac Studio, 14"/16" MBP Pro/Max, 4-port iMac): links as one group when linkDualExhaust is true,
    ///   or exposes Left/Right independently when false
    /// - 3+ fans (Mac Pro): exposes each fan independently
    public static func buildFanGroups(
        physicalFans: [PhysicalFanInfo],
        linkDualExhaust: Bool,
        hardwareModel: String = HardwareInfo.modelIdentifier()
    ) -> [(id: String, name: String, fans: [PhysicalFanInfo])] {
        if linkDualExhaust && physicalFans.count == 2 {
            let f0 = physicalFans[0]
            let f1 = physicalFans[1]
            let isStudio = macStudioModels.contains(hardwareModel)
            let identicalRange = abs(f0.minRPM - f1.minRPM) < 100 && abs(f0.maxRPM - f1.maxRPM) < 100
            let groupName = (isStudio || identicalRange) ? "Dual-fan exhaust" : "Left & Right Fans"
            return [("dual-exhaust", groupName, [f0, f1])]
        }
        return physicalFans.map { fan in
            let name = fan.name.isEmpty ? "Fan \(fan.index + 1)" : fan.name
            return ("fan-\(fan.index)", name, [fan])
        }
    }

    /// Evaluates one control tick and returns target commands for every fan group.
    public func evaluate(
        physicalFans: [PhysicalFanInfo],
        sensors: [SensorReading],
        config: FanboyConfig,
        deltaTime: Double
    ) -> [FanGroupCommand] {
        let dt = max(0.1, min(deltaTime, 10.0))
        let groups = Self.buildFanGroups(physicalFans: physicalFans, linkDualExhaust: config.linkDualExhaust)

        // Failsafe check: no valid sensors read
        if sensors.isEmpty {
            consecutiveSensorFailures += 1
            if consecutiveSensorFailures >= max(1, config.failsafe.maxConsecutiveSensorFailures) {
                failsafeTriggered = true
                failsafeReason = "Failed to read temperature sensors for \(consecutiveSensorFailures) consecutive ticks. Reverted fans to Auto."
                return groups.map { g in
                    FanGroupCommand(
                        groupId: g.id,
                        displayName: g.name,
                        fanIndices: g.fans.map(\.index),
                        mode: .auto,
                        targetRPM: nil,
                        emergencyOverrideActive: false,
                        ruleEvaluations: []
                    )
                }
            }
        } else {
            consecutiveSensorFailures = 0
            if failsafeTriggered {
                failsafeTriggered = false
                failsafeReason = nil
            }
        }

        // Build sensor lookup and update EMA smoothed temps
        let alpha = min(max(config.smoothing.emaAlpha, 0.05), 1.0)
        var rawSensorMap: [String: SensorReading] = [:]
        rawSensorMap.reserveCapacity(sensors.count)
        for s in sensors {
            rawSensorMap[s.id] = s
            if let prev = smoothedTemps[s.id] {
                smoothedTemps[s.id] = alpha * s.celsius + (1.0 - alpha) * prev
            } else {
                smoothedTemps[s.id] = s.celsius
            }
        }

        // Emergency overheat check across CPU/GPU aggregate/core sensors
        let maxCriticalTemp = sensors
            .filter { $0.id == VirtualSensorID.cpuCoreMax || $0.id == VirtualSensorID.gpuCoreMax || $0.category == .cpu || $0.category == .gpu }
            .map(\.celsius)
            .max() ?? 0
        let emergencyActive = maxCriticalTemp >= config.failsafe.emergencyTempCelsius

        var commands: [FanGroupCommand] = []
        commands.reserveCapacity(groups.count)

        for group in groups {
            let minRPM = group.fans.map(\.minRPM).min() ?? 1000
            let maxRPM = group.fans.map(\.maxRPM).max() ?? 3600
            let currentAvgRPM = group.fans.map(\.currentRPM).reduce(0, +) / Double(max(1, group.fans.count))
            let mode = config.fanModes[group.id] ?? config.fanModes["*"] ?? .auto

            if emergencyActive {
                lastCommandedRPM[group.id] = maxRPM
                commands.append(FanGroupCommand(
                    groupId: group.id,
                    displayName: group.name,
                    fanIndices: group.fans.map(\.index),
                    mode: mode,
                    targetRPM: maxRPM,
                    emergencyOverrideActive: true,
                    ruleEvaluations: []
                ))
                continue
            }

            switch mode {
            case .auto:
                lastCommandedRPM.removeValue(forKey: group.id)
                commands.append(FanGroupCommand(
                    groupId: group.id,
                    displayName: group.name,
                    fanIndices: group.fans.map(\.index),
                    mode: .auto,
                    targetRPM: nil,
                    emergencyOverrideActive: false,
                    ruleEvaluations: []
                ))

            case .constant(let requestedRPM):
                let clamped = min(max(requestedRPM, minRPM), maxRPM)
                let ramped = applyRampLimit(
                    groupId: group.id,
                    desiredRPM: clamped,
                    currentHardwareRPM: currentAvgRPM,
                    minRPM: minRPM,
                    maxRPM: maxRPM,
                    smoothing: config.smoothing,
                    dt: dt
                )
                commands.append(FanGroupCommand(
                    groupId: group.id,
                    displayName: group.name,
                    fanIndices: group.fans.map(\.index),
                    mode: mode,
                    targetRPM: ramped,
                    emergencyOverrideActive: false,
                    ruleEvaluations: []
                ))

            case .sensorBased(let rules):
                let enabledRules = rules.filter(\.enabled)
                guard !enabledRules.isEmpty else {
                    lastCommandedRPM.removeValue(forKey: group.id)
                    commands.append(FanGroupCommand(
                        groupId: group.id,
                        displayName: group.name,
                        fanIndices: group.fans.map(\.index),
                        mode: mode,
                        targetRPM: nil,
                        emergencyOverrideActive: false,
                        ruleEvaluations: []
                    ))
                    continue
                }

                let hysteresis = max(0, config.smoothing.hysteresisCelsius)
                var rawEvals: [(rule: SensorRule, rawTemp: Double, smoothedTemp: Double, demandedRPM: Double, fraction: Double)] = []

                for rule in enabledRules {
                    guard let reading = rawSensorMap[rule.sensorId] else {
                        continue
                    }
                    let smoothed = smoothedTemps[rule.sensorId] ?? reading.celsius

                    // Apply hysteresis deadband:
                    // Temperature rises immediately; temperature drops only after falling > hysteresis below latched temp.
                    let effectiveTemp: Double
                    if let latched = latchedRuleTemps[rule.id] {
                        if smoothed >= latched {
                            effectiveTemp = smoothed
                            latchedRuleTemps[rule.id] = smoothed
                        } else if smoothed < latched - hysteresis {
                            effectiveTemp = smoothed + hysteresis
                            latchedRuleTemps[rule.id] = effectiveTemp
                        } else {
                            effectiveTemp = latched
                        }
                    } else {
                        effectiveTemp = smoothed
                        latchedRuleTemps[rule.id] = smoothed
                    }

                    let span = max(1.0, rule.maxTemp - rule.minTemp)
                    let fraction = min(max((effectiveTemp - rule.minTemp) / span, 0.0), 1.0)
                    let demandedRPM = minRPM + fraction * (maxRPM - minRPM)

                    rawEvals.append((rule, reading.celsius, smoothed, demandedRPM, fraction))
                }

                // Failsafe: if NONE of the configured sensors could be read, revert to Auto!
                guard !rawEvals.isEmpty else {
                    lastCommandedRPM.removeValue(forKey: group.id)
                    commands.append(FanGroupCommand(
                        groupId: group.id,
                        displayName: group.name,
                        fanIndices: group.fans.map(\.index),
                        mode: mode,
                        targetRPM: nil,
                        emergencyOverrideActive: false,
                        ruleEvaluations: []
                    ))
                    continue
                }

                // Multi-sensor OR semantics: take the MAXIMUM demanded RPM across all enabled rules!
                let winningIndex = rawEvals.indices.max(by: { rawEvals[$0].demandedRPM < rawEvals[$1].demandedRPM }) ?? 0
                let maxDemandedRPM = rawEvals[winningIndex].demandedRPM

                let ramped = applyRampLimit(
                    groupId: group.id,
                    desiredRPM: maxDemandedRPM,
                    currentHardwareRPM: currentAvgRPM,
                    minRPM: minRPM,
                    maxRPM: maxRPM,
                    smoothing: config.smoothing,
                    dt: dt
                )

                let evaluations: [RuleEvaluation] = rawEvals.enumerated().map { idx, item in
                    RuleEvaluation(
                        id: item.rule.id,
                        sensorId: item.rule.sensorId,
                        sensorName: item.rule.sensorName,
                        rawTemp: item.rawTemp,
                        smoothedTemp: item.smoothedTemp,
                        demandedRPM: item.demandedRPM,
                        demandFraction: item.fraction,
                        isWinning: idx == winningIndex
                    )
                }

                commands.append(FanGroupCommand(
                    groupId: group.id,
                    displayName: group.name,
                    fanIndices: group.fans.map(\.index),
                    mode: mode,
                    targetRPM: ramped,
                    emergencyOverrideActive: false,
                    ruleEvaluations: evaluations
                ))
            }
        }

        return commands
    }

    private func applyRampLimit(
        groupId: String,
        desiredRPM: Double,
        currentHardwareRPM: Double,
        minRPM: Double,
        maxRPM: Double,
        smoothing: SmoothingConfig,
        dt: Double
    ) -> Double {
        let clampedDesired = min(max(desiredRPM, minRPM), maxRPM)
        let baseline = lastCommandedRPM[groupId] ?? min(max(currentHardwareRPM, minRPM), maxRPM)

        let next: Double
        if clampedDesired > baseline {
            let maxStep = max(10, smoothing.maxRampUpRPMPerSec) * dt
            next = min(clampedDesired, baseline + maxStep)
        } else if clampedDesired < baseline {
            let maxStep = max(10, smoothing.maxRampDownRPMPerSec) * dt
            next = max(clampedDesired, baseline - maxStep)
        } else {
            next = clampedDesired
        }

        lastCommandedRPM[groupId] = next
        return next
    }
}
