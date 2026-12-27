import Testing
import Foundation
@testable import FanboyCore

@Suite("FanControlEngine Tests")
struct FanControlEngineTests {

    private func makeMacStudioFans(currentRPM: Double = 1000) -> [PhysicalFanInfo] {
        [
            PhysicalFanInfo(index: 0, name: "Fan 1", currentRPM: currentRPM, minRPM: 1000, maxRPM: 3600, targetRPM: currentRPM, isForcedMode: false),
            PhysicalFanInfo(index: 1, name: "Fan 2", currentRPM: currentRPM, minRPM: 1000, maxRPM: 3600, targetRPM: currentRPM, isForcedMode: false)
        ]
    }

    private func makeSensors(cpu: Double, gpu: Double) -> [SensorReading] {
        [
            SensorReading(id: VirtualSensorID.cpuCoreAverage, name: "CPU Core Average", shortName: "CPU", category: .summary, isVirtual: true, celsius: cpu),
            SensorReading(id: VirtualSensorID.gpuCoreAverage, name: "GPU Core Average", shortName: "GPU", category: .summary, isVirtual: true, celsius: gpu)
        ]
    }

    @Test("Multi-sensor OR picks whichever sensor demands higher RPM")
    func multiSensorORLogic() {
        let engine = FanControlEngine()
        var config = FanboyConfig.defaultConfig()
        config.smoothing = SmoothingConfig(
            emaAlpha: 1.0,
            hysteresisCelsius: 0.0,
            maxRampUpRPMPerSec: 10_000,
            maxRampDownRPMPerSec: 10_000,
            pollIntervalSeconds: 1.0
        )
        let cpuRule = SensorRule(sensorId: VirtualSensorID.cpuCoreAverage, sensorName: "CPU Core Average", minTemp: 55, maxTemp: 85)
        let gpuRule = SensorRule(sensorId: VirtualSensorID.gpuCoreAverage, sensorName: "GPU Core Average", minTemp: 50, maxTemp: 80)
        config.fanModes["dual-exhaust"] = .sensorBased(rules: [cpuRule, gpuRule])

        // Case 1: CPU idle (55°C -> 0%), GPU warm (65°C -> 50% -> 2300 RPM)
        let cmds1 = engine.evaluate(
            physicalFans: makeMacStudioFans(currentRPM: 1000),
            sensors: makeSensors(cpu: 55, gpu: 65),
            config: config,
            deltaTime: 1.0
        )
        #expect(cmds1.count == 1)
        #expect(cmds1[0].groupId == "dual-exhaust")
        #expect(cmds1[0].fanIndices == [0, 1])
        #expect(abs((cmds1[0].targetRPM ?? 0) - 2300) < 1.0)
        #expect(cmds1[0].ruleEvaluations.first(where: \.isWinning)?.sensorId == VirtualSensorID.gpuCoreAverage)

        // Case 2: CPU spikes to 85°C (100% -> 3600 RPM), GPU stays at 65°C (50%)
        let cmds2 = engine.evaluate(
            physicalFans: makeMacStudioFans(currentRPM: 2300),
            sensors: makeSensors(cpu: 85, gpu: 65),
            config: config,
            deltaTime: 1.0
        )
        #expect(abs((cmds2[0].targetRPM ?? 0) - 3600) < 1.0)
        #expect(cmds2[0].ruleEvaluations.first(where: \.isWinning)?.sensorId == VirtualSensorID.cpuCoreAverage)
    }

    @Test("Hysteresis prevents fan oscillation on small temperature dips")
    func hysteresisPreventsOscillation() {
        let engine = FanControlEngine()
        var config = FanboyConfig.defaultConfig()
        config.smoothing = SmoothingConfig(
            emaAlpha: 1.0,
            hysteresisCelsius: 3.0,
            maxRampUpRPMPerSec: 10_000,
            maxRampDownRPMPerSec: 10_000,
            pollIntervalSeconds: 1.0
        )
        let cpuRule = SensorRule(sensorId: VirtualSensorID.cpuCoreAverage, sensorName: "CPU Core Average", minTemp: 50, maxTemp: 90)
        config.fanModes["dual-exhaust"] = .sensorBased(rules: [cpuRule])

        // Heat up to 70°C -> 50% -> 2300 RPM
        let r1 = engine.evaluate(physicalFans: makeMacStudioFans(), sensors: makeSensors(cpu: 70, gpu: 40), config: config, deltaTime: 1.0)
        #expect(abs((r1[0].targetRPM ?? 0) - 2300) < 1.0)

        // Small dip to 68°C (within 3°C deadband): should hold at 2300 RPM!
        let r2 = engine.evaluate(physicalFans: makeMacStudioFans(currentRPM: 2300), sensors: makeSensors(cpu: 68, gpu: 40), config: config, deltaTime: 1.0)
        #expect(abs((r2[0].targetRPM ?? 0) - 2300) < 1.0)

        // Larger drop to 65°C (2°C past 3°C deadband -> effective 68°C): steps down smoothly
        let r3 = engine.evaluate(physicalFans: makeMacStudioFans(currentRPM: 2300), sensors: makeSensors(cpu: 65, gpu: 40), config: config, deltaTime: 1.0)
        #expect((r3[0].targetRPM ?? 9999) < 2300)
    }

    @Test("Asymmetric ramp-rate limiting ramps up faster than down")
    func asymmetricRampRateLimiting() {
        let engine = FanControlEngine()
        var config = FanboyConfig.defaultConfig()
        config.smoothing = SmoothingConfig(
            emaAlpha: 1.0,
            hysteresisCelsius: 0.0,
            maxRampUpRPMPerSec: 500,
            maxRampDownRPMPerSec: 150,
            pollIntervalSeconds: 1.0
        )
        config.fanModes["dual-exhaust"] = .constant(rpm: 3000)

        // Starting from 1000 RPM, after 1s should be capped at 1500 RPM (+500)
        let up = engine.evaluate(physicalFans: makeMacStudioFans(currentRPM: 1000), sensors: makeSensors(cpu: 50, gpu: 50), config: config, deltaTime: 1.0)
        #expect(abs((up[0].targetRPM ?? 0) - 1500) < 0.5)

        // Now ask to drop to 1000 RPM: after 1s should only drop by 150 RPM to 1350 RPM
        config.fanModes["dual-exhaust"] = .constant(rpm: 1000)
        let down = engine.evaluate(physicalFans: makeMacStudioFans(currentRPM: 1500), sensors: makeSensors(cpu: 50, gpu: 50), config: config, deltaTime: 1.0)
        #expect(abs((down[0].targetRPM ?? 0) - 1350) < 0.5)
    }

    @Test("Failsafe reverts to Auto after consecutive sensor read failures")
    func sensorFailureFailsafe() {
        let engine = FanControlEngine()
        var config = FanboyConfig.defaultConfig()
        config.failsafe.maxConsecutiveSensorFailures = 3
        config.fanModes["dual-exhaust"] = .constant(rpm: 2400)

        _ = engine.evaluate(physicalFans: makeMacStudioFans(), sensors: [], config: config, deltaTime: 1.0)
        #expect(!engine.failsafeTriggered)
        _ = engine.evaluate(physicalFans: makeMacStudioFans(), sensors: [], config: config, deltaTime: 1.0)
        #expect(!engine.failsafeTriggered)

        let third = engine.evaluate(physicalFans: makeMacStudioFans(), sensors: [], config: config, deltaTime: 1.0)
        #expect(engine.failsafeTriggered)
        #expect(third[0].targetRPM == nil)
        #expect(third[0].mode == .auto)
    }

    @Test("Emergency thermal override forces max RPM when overheating")
    func emergencyOverheatOverride() {
        let engine = FanControlEngine()
        var config = FanboyConfig.defaultConfig()
        config.failsafe.emergencyTempCelsius = 98.0
        config.fanModes["dual-exhaust"] = .constant(rpm: 1100)

        let hotSensors = [
            SensorReading(id: VirtualSensorID.cpuCoreMax, name: "CPU Core Max", shortName: "CPU Max", category: .summary, isVirtual: true, celsius: 101.0)
        ]
        let cmds = engine.evaluate(physicalFans: makeMacStudioFans(currentRPM: 1100), sensors: hotSensors, config: config, deltaTime: 1.0)
        #expect(cmds[0].emergencyOverrideActive)
        #expect(abs((cmds[0].targetRPM ?? 0) - 3600) < 0.5)
    }

    @Test("Dual-fan exhaust splits cleanly when linkDualExhaust is false")
    func splitDualExhaust() {
        let groups = FanControlEngine.buildFanGroups(physicalFans: makeMacStudioFans(), linkDualExhaust: false, hardwareModel: "Mac15,14")
        #expect(groups.count == 2)
        #expect(groups[0].id == "fan-0")
        #expect(groups[1].id == "fan-1")
    }

    @Test("Apple Silicon fan topologies: Air (0), mini (1), MBP (2 asymmetric), Mac Pro (4)")
    func allAppleSiliconFanTopologies() {
        // Fanless MacBook Air
        let airGroups = FanControlEngine.buildFanGroups(physicalFans: [], linkDualExhaust: true, hardwareModel: "Mac15,12")
        #expect(airGroups.isEmpty)

        // Single-fan Mac mini / 13" MBP
        let miniFan = [PhysicalFanInfo(index: 0, name: "Main Fan", currentRPM: 1700, minRPM: 1700, maxRPM: 4900, targetRPM: 1700, isForcedMode: false)]
        let miniGroups = FanControlEngine.buildFanGroups(physicalFans: miniFan, linkDualExhaust: true, hardwareModel: "Mac16,10")
        #expect(miniGroups.count == 1)
        #expect(miniGroups[0].id == "fan-0")

        // 14"/16" MacBook Pro with asymmetric Left/Right RPM bounds (1350-5399 vs 1458-5832)
        let mbpFans = [
            PhysicalFanInfo(index: 0, name: "Left Side", currentRPM: 0, minRPM: 1350, maxRPM: 5399, targetRPM: 0, isForcedMode: false),
            PhysicalFanInfo(index: 1, name: "Right Side", currentRPM: 0, minRPM: 1458, maxRPM: 5832, targetRPM: 0, isForcedMode: false)
        ]
        let mbpLinked = FanControlEngine.buildFanGroups(physicalFans: mbpFans, linkDualExhaust: true, hardwareModel: "Mac16,6")
        #expect(mbpLinked.count == 1)
        #expect(mbpLinked[0].name == "Left & Right Fans")

        let mbpSplit = FanControlEngine.buildFanGroups(physicalFans: mbpFans, linkDualExhaust: false, hardwareModel: "Mac16,6")
        #expect(mbpSplit.count == 2)
        #expect(mbpSplit[0].name == "Left Side")
        #expect(mbpSplit[1].name == "Right Side")

        // Mac Pro M2 Ultra (4 fans)
        let macProFans = (0..<4).map { i in
            PhysicalFanInfo(index: i, name: "Fan \(i + 1)", currentRPM: 800, minRPM: 800, maxRPM: 2800, targetRPM: 800, isForcedMode: false)
        }
        let proGroups = FanControlEngine.buildFanGroups(physicalFans: macProFans, linkDualExhaust: true, hardwareModel: "Mac14,8")
        #expect(proGroups.count == 4)
    }

    @Test("Wildcard preset applies cleanly to single-fan Macs like Mac mini")
    func wildcardPresetOnSingleFanMac() {
        let engine = FanControlEngine()
        var config = FanboyConfig.defaultConfig()
        config.smoothing = SmoothingConfig(emaAlpha: 1.0, hysteresisCelsius: 0.0, maxRampUpRPMPerSec: 10_000, maxRampDownRPMPerSec: 10_000)
        config.fanModes = config.presets[0].fanModes // uses "*" wildcard

        let miniFan = [PhysicalFanInfo(index: 0, name: "Exhaust", currentRPM: 1700, minRPM: 1700, maxRPM: 4900, targetRPM: 1700, isForcedMode: false)]
        let cmds = engine.evaluate(physicalFans: miniFan, sensors: makeSensors(cpu: 70, gpu: 50), config: config, deltaTime: 1.0)
        #expect(cmds.count == 1)
        #expect(cmds[0].groupId == "fan-0")
        // CPU 70°C is halfway between 55 and 85 -> 50% of 1700..4900 = 3300 RPM
        #expect(abs((cmds[0].targetRPM ?? 0) - 3300) < 1.0)
    }

    @Test("SMC key representative selector preserves M1/M2 sparse keys and collapses M3/M4 triplets")
    func smcCoreKeyClusteringAcrossGenerations() {
        // M1/M2 style sparse keys (all preserved)
        let m1Keys = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H"]
        #expect(SensorManager.selectRepresentativeKeys(m1Keys, preferMiddleInTriplet: true) == m1Keys)

        // M3/M4 style triplets (middle calibrated key picked per core)
        let m3Keys = ["Tp04", "Tp05", "Tp06", "Tp0C", "Tp0D", "Tp0E"]
        #expect(SensorManager.selectRepresentativeKeys(m3Keys, preferMiddleInTriplet: true) == ["Tp05", "Tp0D"])

        // M3/M4 GPU pairs (first key picked per pair)
        let gpuKeys = ["Tg00", "Tg01", "Tg04", "Tg05", "Tg0C", "Tg0D"]
        #expect(SensorManager.selectRepresentativeKeys(gpuKeys, preferMiddleInTriplet: false) == ["Tg00", "Tg04", "Tg0C"])
    }

    @Test("Emergency thermal override holds with 3°C release hysteresis to prevent thrashing")
    func emergencyOverrideReleaseHysteresis() {
        let engine = FanControlEngine()
        var config = FanboyConfig.defaultConfig()
        config.failsafe.emergencyTempCelsius = 98.0
        config.fanModes["dual-exhaust"] = .constant(rpm: 1200)

        func cpuMax(_ t: Double) -> [SensorReading] {
            [SensorReading(id: VirtualSensorID.cpuCoreMax, name: "CPU Core Max", shortName: "CPU Max", category: .summary, isVirtual: true, celsius: t)]
        }

        // Hits 98.5°C -> triggers emergency override (3600 RPM)
        let c1 = engine.evaluate(physicalFans: makeMacStudioFans(currentRPM: 1200), sensors: cpuMax(98.5), config: config, deltaTime: 1.0, hardwareModel: "Mac15,14")
        #expect(c1[0].emergencyOverrideActive)
        #expect(abs((c1[0].targetRPM ?? 0) - 3600) < 0.5)

        // Drops slightly to 96.0°C (within 3°C release band) -> stays latched in emergency override!
        let c2 = engine.evaluate(physicalFans: makeMacStudioFans(currentRPM: 3600), sensors: cpuMax(96.0), config: config, deltaTime: 1.0, hardwareModel: "Mac15,14")
        #expect(c2[0].emergencyOverrideActive)

        // Cools to 94.5°C (< 98 - 3) -> releases emergency override cleanly
        let c3 = engine.evaluate(physicalFans: makeMacStudioFans(currentRPM: 3600), sensors: cpuMax(94.5), config: config, deltaTime: 1.0, hardwareModel: "Mac15,14")
        #expect(!c3[0].emergencyOverrideActive)
    }

    @Test("FanboyConfig.sanitized clamps NaN and out-of-range values safely")
    func configSanitization() {
        var bad = FanboyConfig.defaultConfig()
        bad.smoothing = SmoothingConfig(
            emaAlpha: .nan,
            hysteresisCelsius: -5.0,
            maxRampUpRPMPerSec: .infinity,
            maxRampDownRPMPerSec: 0,
            pollIntervalSeconds: 0.01
        )
        bad.failsafe = FailsafeConfig(
            revertToAutoOnExit: true,
            maxConsecutiveSensorFailures: 0,
            emergencyTempCelsius: 999.0
        )
        bad.fanModes["dual-exhaust"] = .sensorBased(rules: [
            SensorRule(sensorId: VirtualSensorID.cpuCoreAverage, sensorName: "CPU", minTemp: 90, maxTemp: 40)
        ])

        let clean = bad.sanitized()
        #expect(clean.smoothing.emaAlpha == 0.35)
        #expect(clean.smoothing.hysteresisCelsius == 0.0)
        #expect(clean.smoothing.maxRampUpRPMPerSec == 450)
        #expect(clean.smoothing.maxRampDownRPMPerSec == 25)
        #expect(clean.smoothing.pollIntervalSeconds == 0.5)
        #expect(clean.failsafe.maxConsecutiveSensorFailures == 1)
        #expect(clean.failsafe.emergencyTempCelsius == 108.0)
        if case .sensorBased(let rules) = clean.fanModes["dual-exhaust"] {
            #expect(rules[0].maxTemp >= rules[0].minTemp + 2.0)
        } else {
            Issue.record("Expected sensorBased mode")
        }
    }
}
