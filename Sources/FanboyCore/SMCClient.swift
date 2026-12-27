import Foundation
import CSMC

public enum SMCError: Error, LocalizedError, Sendable {
    case connectionFailed
    case keyNotFound(String)
    case readFailed(String, Int32)
    case writeFailed(String, Int32)
    case unsupportedType(String, String)

    public var errorDescription: String? {
        switch self {
        case .connectionFailed:
            return "Unable to open AppleSMC connection."
        case .keyNotFound(let k):
            return "SMC key not found: \(k)"
        case .readFailed(let k, let rc):
            return "Failed to read SMC key \(k) (code \(rc))."
        case .writeFailed(let k, let rc):
            return "Failed to write SMC key \(k) (code \(rc)). Root privileges are required."
        case .unsupportedType(let k, let t):
            return "Unsupported SMC data type '\(t)' for key \(k)."
        }
    }
}

public struct SMCKeyMetadata: Sendable {
    public let key: String
    public let dataType: String
    public let dataSize: UInt32
}

/// Thread-safe wrapper around AppleSMC via CSMC.
public final class SMCClient: @unchecked Sendable {
    private let lock = NSLock()
    private var conn: io_connect_t = 0
    private var keyInfoCache: [String: SMCKeyMetadata] = [:]
    private var fanBoundsCache: [Int: (min: Double, max: Double)] = [:]

    public init() {}

    deinit {
        close()
    }

    public func open() throws {
        lock.lock()
        defer { lock.unlock() }
        if conn != 0 { return }
        let c = csmc_open()
        guard c != 0 else { throw SMCError.connectionFailed }
        conn = c
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if conn != 0 {
            csmc_close(conn)
            conn = 0
        }
        keyInfoCache.removeAll()
        fanBoundsCache.removeAll()
    }

    public static func fourCC(_ s: String) -> UInt32 {
        var result: UInt32 = 0
        for b in s.utf8.prefix(4) {
            result = (result << 8) | UInt32(b)
        }
        return result
    }

    public static func fourCCString(_ v: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((v >> 24) & 0xFF),
            UInt8((v >> 16) & 0xFF),
            UInt8((v >> 8) & 0xFF),
            UInt8(v & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    private func ensureOpenLocked() throws -> io_connect_t {
        if conn == 0 {
            let c = csmc_open()
            guard c != 0 else { throw SMCError.connectionFailed }
            conn = c
        }
        return conn
    }

    public func keyInfo(_ key: String) -> SMCKeyMetadata? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = keyInfoCache[key] { return cached }
        guard let c = try? ensureOpenLocked() else { return nil }
        var info = SMCKeyData_keyInfo_t()
        let rc = csmc_get_key_info(c, Self.fourCC(key), &info)
        guard rc == 0 else { return nil }
        let meta = SMCKeyMetadata(
            key: key,
            dataType: Self.fourCCString(info.dataType),
            dataSize: info.dataSize
        )
        keyInfoCache[key] = meta
        return meta
    }

    public func readRaw(_ key: String) throws -> (type: String, bytes: [UInt8]) {
        lock.lock()
        defer { lock.unlock() }
        let c = try ensureOpenLocked()
        var val = SMCVal_t()
        let rc = csmc_read_key(c, Self.fourCC(key), &val)
        guard rc == 0 else {
            throw SMCError.readFailed(key, rc)
        }
        let typeStr = Self.fourCCString(val.dataType)
        let size = min(Int(val.dataSize), 32)
        let bytes = withUnsafeBytes(of: val.bytes) { Array($0.prefix(size)) }
        keyInfoCache[key] = SMCKeyMetadata(key: key, dataType: typeStr, dataSize: val.dataSize)
        return (typeStr, bytes)
    }

    public func readDouble(_ key: String) -> Double? {
        guard let (type, bytes) = try? readRaw(key) else { return nil }
        return Self.decodeNumeric(type: type, bytes: bytes)
    }

    public func readUInt8(_ key: String) -> UInt8? {
        guard let (_, bytes) = try? readRaw(key), let first = bytes.first else { return nil }
        return first
    }

    public func readUInt16(_ key: String) -> UInt16? {
        guard let (_, bytes) = try? readRaw(key), bytes.count >= 2 else { return nil }
        return (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
    }

    public func readUInt32(_ key: String) -> UInt32? {
        guard let (_, bytes) = try? readRaw(key), bytes.count >= 4 else { return nil }
        return (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
    }

    public func readFanDescription(_ index: Int) -> String? {
        let key = "F\(index)ID"
        guard let (type, bytes) = try? readRaw(key), type == "fds{", bytes.count >= 16 else {
            return nil
        }
        let nameBytes = bytes[4..<16].prefix { $0 != 0 }
        let str = String(bytes: nameBytes, encoding: .ascii)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (str?.isEmpty == false) ? str : nil
    }

    public func enumerateKeys(withPrefix prefix: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard let c = try? ensureOpenLocked() else { return [] }
        var countVal = SMCVal_t()
        guard csmc_read_key(c, Self.fourCC("#KEY"), &countVal) == 0, countVal.dataSize == 4 else {
            return []
        }
        let count = withUnsafeBytes(of: countVal.bytes) { buf -> UInt32 in
            (UInt32(buf[0]) << 24) | (UInt32(buf[1]) << 16) | (UInt32(buf[2]) << 8) | UInt32(buf[3])
        }
        var results: [String] = []
        results.reserveCapacity(256)
        for i in 0..<count {
            var k: UInt32 = 0
            if csmc_get_key_at_index(c, i, &k) == 0 {
                let s = Self.fourCCString(k)
                if s.hasPrefix(prefix) {
                    results.append(s)
                }
            }
        }
        return results
    }

    public func writeBytes(_ key: String, bytes: [UInt8]) throws {
        lock.lock()
        defer { lock.unlock() }
        let c = try ensureOpenLocked()
        let rc = bytes.withUnsafeBufferPointer { ptr -> Int32 in
            csmc_write_key(c, Self.fourCC(key), UInt32(bytes.count), ptr.baseAddress)
        }
        guard rc == 0 else {
            throw SMCError.writeFailed(key, rc)
        }
    }

    public func writeNumeric(_ key: String, value: Double) throws {
        guard let meta = keyInfo(key) else {
            throw SMCError.keyNotFound(key)
        }
        let encoded = try Self.encodeNumeric(value: value, type: meta.dataType, size: Int(meta.dataSize), key: key)
        try writeBytes(key, bytes: encoded)
    }

    // MARK: - Fan Operations

    public func fanCount() -> Int {
        Int(readUInt8("FNum") ?? 0)
    }

    public func readPhysicalFans() -> [PhysicalFanInfo] {
        let count = fanCount()
        guard count > 0 else { return [] }
        let fsForceMask = readUInt16("FS! ")
        var fans: [PhysicalFanInfo] = []
        fans.reserveCapacity(count)

        for i in 0..<count {
            let current = readDouble("F\(i)Ac") ?? 0
            let minRPM = readDouble("F\(i)Mn") ?? 1000
            let maxRPM = readDouble("F\(i)Mx") ?? 3500
            lock.lock()
            fanBoundsCache[i] = (minRPM, maxRPM)
            lock.unlock()
            let target = readDouble("F\(i)Tg") ?? current

            // Apple Silicon uses F{i}md (lowercase md); older Macs use F{i}Md or FS! bitmask.
            let modeByte = readUInt8("F\(i)md") ?? readUInt8("F\(i)Md")
            let isForced: Bool
            if let m = modeByte {
                isForced = m != 0
            } else if let mask = fsForceMask {
                isForced = (mask & (1 << i)) != 0
            } else {
                isForced = false
            }

            let desc = readFanDescription(i) ?? "Fan \(i + 1)"
            fans.append(PhysicalFanInfo(
                index: i,
                name: desc,
                currentRPM: current,
                minRPM: minRPM,
                maxRPM: maxRPM,
                targetRPM: target,
                isForcedMode: isForced
            ))
        }
        return fans
    }

    /// Sets a single fan back to macOS automatic thermal control.
    public func setFanAuto(index: Int) throws {
        let lowerModeKey = "F\(index)md"
        let upperModeKey = "F\(index)Md"
        if keyInfo(lowerModeKey) != nil {
            try writeBytes(lowerModeKey, bytes: [0])
        } else if keyInfo(upperModeKey) != nil {
            try writeBytes(upperModeKey, bytes: [0])
        }
        // Intel fallback: clear bit in FS!
        if keyInfo("FS! ") != nil, let mask = readUInt16("FS! ") {
            let updated = mask & ~(UInt16(1) << index)
            try writeBytes("FS! ", bytes: [UInt8((updated >> 8) & 0xFF), UInt8(updated & 0xFF)])
        }
    }

    /// Releases the Apple Silicon `Ftst` thermalmonitord unlock key (present on M1/M2/M3/M4 MacBooks,
    /// Mac minis, and iMacs) back to 0 so macOS resumes full automatic fan management.
    public func releaseThermalTestLockIfPresent() {
        if keyInfo("Ftst") != nil, readUInt8("Ftst") != 0 {
            try? writeBytes("Ftst", bytes: [0])
        }
    }

    /// Forces a fan to a specific target RPM (clamped to hardware min/max).
    /// Supports all Apple Silicon (M1/M2/M3/M4/M5+: Ftst + F{i}md + flt F{i}Tg) and Intel Macs (FS! / F{i}Md + fpe2).
    public func setFanTargetRPM(index: Int, rpm: Double) throws {
        lock.lock()
        let cachedBounds = fanBoundsCache[index]
        lock.unlock()

        let minRPM: Double
        let maxRPM: Double
        if let cachedBounds {
            minRPM = cachedBounds.min
            maxRPM = cachedBounds.max
        } else {
            minRPM = readDouble("F\(index)Mn") ?? 1000
            maxRPM = readDouble("F\(index)Mx") ?? 3600
            lock.lock()
            fanBoundsCache[index] = (minRPM, maxRPM)
            lock.unlock()
        }
        let clamped = min(max(rpm, minRPM), maxRPM)

        // On M1/M2/M3/M4 MacBook Pro, Mac mini, and iMac, thermalmonitord requires Ftst=1
        // to allow manual SMC fan targets without fighting or immediately resetting them.
        if keyInfo("Ftst") != nil, readUInt8("Ftst") != 1 {
            try writeBytes("Ftst", bytes: [1])
        }

        let lowerModeKey = "F\(index)md"
        let upperModeKey = "F\(index)Md"
        if keyInfo(lowerModeKey) != nil {
            try writeBytes(lowerModeKey, bytes: [1])
        } else if keyInfo(upperModeKey) != nil {
            try writeBytes(upperModeKey, bytes: [1])
        } else if keyInfo("FS! ") != nil, let mask = readUInt16("FS! ") {
            let updated = mask | (UInt16(1) << index)
            try writeBytes("FS! ", bytes: [UInt8((updated >> 8) & 0xFF), UInt8(updated & 0xFF)])
        }

        try writeNumeric("F\(index)Tg", value: clamped)
    }

    // MARK: - Encoding / Decoding

    public static func decodeNumeric(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "flt ":
            guard bytes.count == 4 else { return nil }
            let val = bytes.withUnsafeBytes { $0.load(as: Float.self) }
            guard val.isFinite else { return nil }
            return Double(val)
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        case "ui8 ":
            guard bytes.count >= 1 else { return nil }
            return Double(bytes[0])
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            let v = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            return Double(v)
        case "si16":
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw)
        default:
            return nil
        }
    }

    public static func encodeNumeric(value: Double, type: String, size: Int, key: String) throws -> [UInt8] {
        switch type {
        case "flt ":
            var f = Float(value)
            return withUnsafeBytes(of: &f) { Array($0) }
        case "fpe2":
            let clamped = max(0, min(16383.75, value))
            let raw = UInt16((clamped * 4.0).rounded())
            return [UInt8((raw >> 8) & 0xFF), UInt8(raw & 0xFF)]
        case "ui8 ":
            let raw = UInt8(max(0, min(255, value.rounded())))
            return [raw]
        case "ui16":
            let raw = UInt16(max(0, min(65535, value.rounded())))
            return [UInt8((raw >> 8) & 0xFF), UInt8(raw & 0xFF)]
        default:
            throw SMCError.unsupportedType(key, type)
        }
    }
}
