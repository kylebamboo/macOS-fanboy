import Foundation

/// Discovers and reads macOS hardware temperature sensors via AppleSMC and IOHID,
/// and computes virtual aggregate sensors (CPU Core Average, GPU Core Average, etc.).
public final class SensorManager: @unchecked Sendable {
    private struct DiscoveredSMCSensor {
        let key: String
        let name: String
        let shortName: String
        let category: SensorCategory
        let role: Role

        enum Role {
            case airflow
            case cpuEfficiency
            case cpuPerformance
            case cpuGeneric
            case gpu
            case storage
            case battery
            case system
        }
    }

    private let lock = NSLock()
    private let smc: SMCClient
    private let hid = IOHIDSensorReader()
    private var discovered: [DiscoveredSMCSensor] = []
    private var hasDiscovered = false

    private static let knownNamedKeys: [String: (name: String, short: String, cat: SensorCategory, role: DiscoveredSMCSensor.Role)] = [
        // Airflow (Mac Studio / Mac Pro / MacBook / iMac)
        "TaFL": ("Airflow Front Left", "Air FL", .airflow, .airflow),
        "TaFR": ("Airflow Front Right", "Air FR", .airflow, .airflow),
        "TaRL": ("Airflow Rear Left", "Air RL", .airflow, .airflow),
        "TaRR": ("Airflow Rear Right", "Air RR", .airflow, .airflow),
        "TaLP": ("Airflow Left", "Air L", .airflow, .airflow),
        "TaRF": ("Airflow Right", "Air R", .airflow, .airflow),
        "TA0P": ("Ambient Airflow", "Amb", .airflow, .airflow),
        "TA0V": ("Airflow Proximity", "Air", .airflow, .airflow),
        // Battery (Apple Silicon & Intel MacBooks)
        "TB0T": ("Battery 1", "Bat 1", .battery, .battery),
        "TB1T": ("Battery 2", "Bat 2", .battery, .battery),
        "TB2T": ("Battery 3", "Bat 3", .battery, .battery),
        // Storage / SSD
        "TH0a": ("SSD Thermal Diode A", "SSD A", .storage, .storage),
        "TH0b": ("SSD Thermal Diode B", "SSD B", .storage, .storage),
        "TH0c": ("SSD Thermal Diode C", "SSD C", .storage, .storage),
        "TH0x": ("SSD Thermal Max", "SSD", .storage, .storage),
        "TH0A": ("SSD Drive A", "SSD A", .storage, .storage),
        "TH0B": ("SSD Drive B", "SSD B", .storage, .storage),
        // Power & System
        "TPSD": ("Power Supply Diode", "PSU", .system, .system),
        "TPSp": ("Power Supply Proximity", "PSU", .system, .system),
        "TPMp": ("Power Manager Proximity", "PMU", .system, .system),
        "TMVR": ("Memory VRM", "VRM", .system, .system),
        "TS0p": ("System Proximity 1", "Sys 1", .system, .system),
        "TS1p": ("System Proximity 2", "Sys 2", .system, .system),
        "Ts0P": ("Palm Rest Left", "Palm L", .system, .system),
        "Ts1P": ("Palm Rest Right", "Palm R", .system, .system),
        "TW0P": ("Wireless Module", "Wi-Fi", .system, .system),
        "TSVL": ("System Rail Left", "Rail L", .system, .system),
        "TSVR": ("System Rail Right", "Rail R", .system, .system),
        "TVD0": ("SoC Voltage Diode", "SoC", .system, .system),
        "TVS0": ("VRM Sensor 1", "VRM 1", .system, .system),
        "TVS1": ("VRM Sensor 2", "VRM 2", .system, .system),
        "TCMb": ("CPU Package Base", "Pkg", .system, .system),
        "TCMz": ("CPU Package Peak", "Pkg", .system, .system),
        // Intel Mac fallbacks
        "TC0P": ("CPU Proximity", "CPU", .cpu, .cpuGeneric),
        "TC0D": ("CPU Die", "CPU", .cpu, .cpuGeneric),
        "TC0E": ("CPU Die Virtual", "CPU", .cpu, .cpuGeneric),
        "TG0P": ("GPU Proximity", "GPU", .gpu, .gpu),
        "TG0D": ("GPU Die", "GPU", .gpu, .gpu),
        "Tp0P": ("Power Supply", "PSU", .system, .system)
    ]

    public init(smc: SMCClient) {
        self.smc = smc
    }

    public func rediscover() {
        lock.lock()
        hasDiscovered = false
        discovered.removeAll()
        lock.unlock()
        discoverIfNeeded()
    }

    public func discoverIfNeeded() {
        lock.lock()
        if hasDiscovered {
            lock.unlock()
            return
        }
        lock.unlock()

        let allTKeys = smc.enumerateKeys(withPrefix: "T").sorted()
        var found: [DiscoveredSMCSensor] = []
        var usedKeys = Set<String>()

        // 1. Known named keys
        for key in allTKeys {
            guard let spec = Self.knownNamedKeys[key] else { continue }
            guard let val = smc.readDouble(key), Self.isPlausibleTemp(val) else { continue }
            found.append(DiscoveredSMCSensor(
                key: key,
                name: spec.name,
                shortName: spec.short,
                category: spec.cat,
                role: spec.role
            ))
            usedKeys.insert(key)
        }

        // 2. Apple Silicon CPU Efficiency Cores (Te*)
        let effKeys = filterRepresentativeCoreKeys(
            allTKeys.filter { $0.hasPrefix("Te") && !usedKeys.contains($0) },
            preferMiddleInTriplet: true
        )
        for (idx, key) in effKeys.enumerated() {
            found.append(DiscoveredSMCSensor(
                key: key,
                name: "CPU Efficiency Core \(idx + 1)",
                shortName: "E\(idx + 1)",
                category: .cpu,
                role: .cpuEfficiency
            ))
            usedKeys.insert(key)
        }

        // 3. Apple Silicon CPU Performance Cores (Tp*, excluding TpD* PMU die sensors)
        let perfKeys = filterRepresentativeCoreKeys(
            allTKeys.filter { $0.hasPrefix("Tp") && !$0.hasPrefix("TpD") && !usedKeys.contains($0) },
            preferMiddleInTriplet: true
        )
        for (idx, key) in perfKeys.enumerated() {
            found.append(DiscoveredSMCSensor(
                key: key,
                name: "CPU Performance Core \(idx + 1)",
                shortName: "P\(idx + 1)",
                category: .cpu,
                role: .cpuPerformance
            ))
            usedKeys.insert(key)
        }

        // 4. Apple Silicon GPU Cores (Tg*)
        let gpuKeys = filterRepresentativeCoreKeys(
            allTKeys.filter { $0.hasPrefix("Tg") && !usedKeys.contains($0) },
            preferMiddleInTriplet: false
        )
        for (idx, key) in gpuKeys.enumerated() {
            found.append(DiscoveredSMCSensor(
                key: key,
                name: "GPU Core \(idx + 1)",
                shortName: "GPU \(idx + 1)",
                category: .gpu,
                role: .gpu
            ))
            usedKeys.insert(key)
        }

        lock.lock()
        discovered = found
        hasDiscovered = true
        lock.unlock()
    }

    /// Reads all discovered SMC sensors + IOHID NAND/PMU sensors and computes virtual averages/peaks.
    public func readAllSensors() -> [SensorReading] {
        discoverIfNeeded()

        lock.lock()
        let currentDiscovered = discovered
        lock.unlock()

        var rawReadings: [SensorReading] = []
        rawReadings.reserveCapacity(currentDiscovered.count + 16)

        var airflowVals: [Double] = []
        var cpuEffVals: [Double] = []
        var cpuPerfVals: [Double] = []
        var cpuAllVals: [Double] = []
        var gpuVals: [Double] = []
        var storageVals: [Double] = []
        var hasBatterySMC = false

        for sensor in currentDiscovered {
            guard let val = smc.readDouble(sensor.key), Self.isPlausibleTemp(val) else {
                continue
            }
            rawReadings.append(SensorReading(
                id: "smc.\(sensor.key)",
                name: sensor.name,
                shortName: sensor.shortName,
                category: sensor.category,
                isVirtual: false,
                rawKey: sensor.key,
                celsius: val
            ))

            switch sensor.role {
            case .airflow:
                airflowVals.append(val)
            case .cpuEfficiency:
                cpuEffVals.append(val)
                cpuAllVals.append(val)
            case .cpuPerformance:
                cpuPerfVals.append(val)
                cpuAllVals.append(val)
            case .cpuGeneric:
                cpuAllVals.append(val)
            case .gpu:
                gpuVals.append(val)
            case .storage:
                storageVals.append(val)
            case .battery:
                hasBatterySMC = true
            case .system:
                break
            }
        }

        // Supplement & fallback via IOHID sensors (crucial for M1/M2 where eACC/pACC/GPU MTR/gas gauge
        // are often only exposed over IOHID, and for NAND CH0 temp across M1/M2/M3/M4/M5+).
        let hidTemps = hid.readTemperatures()
        let needHIDEff = cpuEffVals.isEmpty
        let needHIDPerf = cpuPerfVals.isEmpty
        let needHIDGPU = gpuVals.isEmpty
        var hidDieCandidates: [(String, Double)] = []

        for item in hidTemps {
            let lower = item.name.lowercased()
            if lower.contains("nand") {
                storageVals.append(item.celsius)
                rawReadings.append(SensorReading(
                    id: "hid.\(item.name)",
                    name: "SSD NAND (\(item.name))",
                    shortName: "NAND",
                    category: .storage,
                    isVirtual: false,
                    rawKey: item.name,
                    celsius: item.celsius
                ))
            } else if !hasBatterySMC && lower.contains("battery") {
                rawReadings.append(SensorReading(
                    id: "hid.\(item.name)",
                    name: "Battery",
                    shortName: "Bat",
                    category: .battery,
                    isVirtual: false,
                    rawKey: item.name,
                    celsius: item.celsius
                ))
            } else if needHIDEff && lower.hasPrefix("eacc") {
                cpuEffVals.append(item.celsius)
                cpuAllVals.append(item.celsius)
                rawReadings.append(SensorReading(
                    id: "hid.\(item.name)",
                    name: "CPU Efficiency (\(item.name))",
                    shortName: "CPU-E",
                    category: .cpu,
                    isVirtual: false,
                    rawKey: item.name,
                    celsius: item.celsius
                ))
            } else if needHIDPerf && lower.hasPrefix("pacc") {
                cpuPerfVals.append(item.celsius)
                cpuAllVals.append(item.celsius)
                rawReadings.append(SensorReading(
                    id: "hid.\(item.name)",
                    name: "CPU Performance (\(item.name))",
                    shortName: "CPU-P",
                    category: .cpu,
                    isVirtual: false,
                    rawKey: item.name,
                    celsius: item.celsius
                ))
            } else if needHIDGPU && lower.hasPrefix("gpu") {
                gpuVals.append(item.celsius)
                rawReadings.append(SensorReading(
                    id: "hid.\(item.name)",
                    name: "GPU (\(item.name))",
                    shortName: "GPU",
                    category: .gpu,
                    isVirtual: false,
                    rawKey: item.name,
                    celsius: item.celsius
                ))
            } else if lower.contains("ane mtr") {
                rawReadings.append(SensorReading(
                    id: "hid.\(item.name)",
                    name: "Neural Engine (\(item.name))",
                    shortName: "ANE",
                    category: .system,
                    isVirtual: false,
                    rawKey: item.name,
                    celsius: item.celsius
                ))
            } else if lower.contains("tdie") || lower.hasPrefix("soc mtr") {
                hidDieCandidates.append((item.name, item.celsius))
            }
        }

        // Last-resort CPU die fallback (e.g. future Apple Silicon if both SMC and MTR keys change)
        if cpuAllVals.isEmpty {
            for (name, temp) in hidDieCandidates {
                cpuAllVals.append(temp)
                rawReadings.append(SensorReading(
                    id: "hid.\(name)",
                    name: "SoC Die (\(name))",
                    shortName: "Die",
                    category: .cpu,
                    isVirtual: false,
                    rawKey: name,
                    celsius: temp
                ))
            }
        }

        // Build virtual aggregate sensors (placed cleanly in .summary for instant access)
        var virtuals: [SensorReading] = []

        if !cpuAllVals.isEmpty {
            let avg = cpuAllVals.reduce(0, +) / Double(cpuAllVals.count)
            let peak = cpuAllVals.max() ?? avg
            virtuals.append(SensorReading(
                id: VirtualSensorID.cpuCoreAverage,
                name: "CPU Core Average",
                shortName: "CPU",
                category: .summary,
                isVirtual: true,
                celsius: avg
            ))
            virtuals.append(SensorReading(
                id: VirtualSensorID.cpuCoreMax,
                name: "CPU Core Max",
                shortName: "CPU Max",
                category: .summary,
                isVirtual: true,
                celsius: peak
            ))
        }

        if !gpuVals.isEmpty {
            let avg = gpuVals.reduce(0, +) / Double(gpuVals.count)
            let peak = gpuVals.max() ?? avg
            virtuals.append(SensorReading(
                id: VirtualSensorID.gpuCoreAverage,
                name: "GPU Core Average",
                shortName: "GPU",
                category: .summary,
                isVirtual: true,
                celsius: avg
            ))
            virtuals.append(SensorReading(
                id: VirtualSensorID.gpuCoreMax,
                name: "GPU Core Max",
                shortName: "GPU Max",
                category: .summary,
                isVirtual: true,
                celsius: peak
            ))
        }

        if !cpuPerfVals.isEmpty {
            let avg = cpuPerfVals.reduce(0, +) / Double(cpuPerfVals.count)
            virtuals.append(SensorReading(
                id: VirtualSensorID.cpuPerfAverage,
                name: "CPU Performance Core Average",
                shortName: "CPU-P",
                category: .summary,
                isVirtual: true,
                celsius: avg
            ))
        }

        if !cpuEffVals.isEmpty {
            let avg = cpuEffVals.reduce(0, +) / Double(cpuEffVals.count)
            virtuals.append(SensorReading(
                id: VirtualSensorID.cpuEffAverage,
                name: "CPU Efficiency Core Average",
                shortName: "CPU-E",
                category: .summary,
                isVirtual: true,
                celsius: avg
            ))
        }

        if !airflowVals.isEmpty {
            let avg = airflowVals.reduce(0, +) / Double(airflowVals.count)
            virtuals.append(SensorReading(
                id: VirtualSensorID.airflowAverage,
                name: "Airflow Average",
                shortName: "Air",
                category: .summary,
                isVirtual: true,
                celsius: avg
            ))
        }

        if !storageVals.isEmpty {
            let avg = storageVals.reduce(0, +) / Double(storageVals.count)
            virtuals.append(SensorReading(
                id: VirtualSensorID.storageAverage,
                name: "SSD / NAND Average",
                shortName: "SSD",
                category: .summary,
                isVirtual: true,
                celsius: avg
            ))
        }

        // Order: virtuals first, then airflow, cpu, gpu, storage, system
        let categoryOrder: [SensorCategory: Int] = [
            .summary: 0,
            .airflow: 1,
            .cpu: 2,
            .gpu: 3,
            .storage: 4,
            .battery: 5,
            .system: 6
        ]
        let sortedRaw = rawReadings.sorted { lhs, rhs in
            let lCat = categoryOrder[lhs.category] ?? 99
            let rCat = categoryOrder[rhs.category] ?? 99
            if lCat != rCat { return lCat < rCat }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        return virtuals + sortedRaw
    }

    // MARK: - Core Key Clustering

    /// On M3/M4 Apple Silicon, each physical CPU/GPU core often exposes 2 or 3 consecutive SMC keys
    /// (e.g., Tp04 raw, Tp05 calibrated, Tp06 peak; or Tg00 base, Tg01 offset).
    /// This clusters consecutive keys sharing the same 3-char prefix and selects one representative
    /// calibrated key per core, while keeping all singletons intact for M1/M2/Intel.
    public static func selectRepresentativeKeys(_ sortedValidKeys: [String], preferMiddleInTriplet: Bool) -> [String] {
        guard !sortedValidKeys.isEmpty else { return [] }

        // Group into consecutive ASCII runs on the 4th character sharing the same 3-char prefix.
        var clusters: [[String]] = []
        for key in sortedValidKeys {
            guard key.count == 4 else { continue }
            if var lastCluster = clusters.last,
               let lastKey = lastCluster.last,
               lastKey.prefix(3) == key.prefix(3),
               let lastChar = lastKey.utf8.last,
               let curChar = key.utf8.last,
               curChar == lastChar + 1,
               lastCluster.count < 3 {
                lastCluster.append(key)
                clusters[clusters.count - 1] = lastCluster
            } else {
                clusters.append([key])
            }
        }

        return clusters.compactMap { cluster in
            switch cluster.count {
            case 1:
                return cluster[0]
            case 2:
                return cluster[0]
            default:
                return preferMiddleInTriplet ? cluster[1] : cluster[0]
            }
        }
    }

    private func filterRepresentativeCoreKeys(_ candidateKeys: [String], preferMiddleInTriplet: Bool) -> [String] {
        let validKeys = candidateKeys.filter { key in
            guard let val = smc.readDouble(key) else { return false }
            return Self.isPlausibleTemp(val)
        }.sorted()

        return Self.selectRepresentativeKeys(validKeys, preferMiddleInTriplet: preferMiddleInTriplet)
    }

    public static func isPlausibleTemp(_ value: Double) -> Bool {
        value.isFinite && value >= 15.0 && value <= 125.0
    }
}
