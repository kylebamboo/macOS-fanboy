import Foundation
import Darwin

public enum IPCError: Error, LocalizedError, Sendable {
    case socketCreationFailed(Int32)
    case connectFailed(String)
    case ioFailed(String)
    case invalidResponse(String)
    case unauthorized

    public var errorDescription: String? {
        switch self {
        case .socketCreationFailed(let err):
            return "Socket creation failed (errno \(err))."
        case .connectFailed(let msg):
            return "Unable to connect to fanboyd: \(msg)"
        case .ioFailed(let msg):
            return "IPC communication error: \(msg)"
        case .invalidResponse(let msg):
            return "Invalid response from fanboyd: \(msg)"
        case .unauthorized:
            return "Client is not authorized to modify fan configuration."
        }
    }
}

/// Client for talking to the root `fanboyd` Unix domain socket.
public final class IPCClient: Sendable {
    public let socketPath: String

    public init(socketPath: String = FanboyPaths.socketPath) {
        self.socketPath = socketPath
    }

    public func send(_ request: IPCRequest, timeoutSeconds: Double = 2.0) throws -> IPCResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw IPCError.socketCreationFailed(errno)
        }
        defer { Darwin.close(fd) }

        var tv = timeval(
            tv_sec: Int(timeoutSeconds),
            tv_usec: Int32((timeoutSeconds.truncatingRemainder(dividingBy: 1.0)) * 1_000_000)
        )
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard pathBytes.count <= maxLen else {
            throw IPCError.connectFailed("Socket path too long")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for i in 0..<pathBytes.count {
                raw[i] = pathBytes[i]
            }
            raw[pathBytes.count] = 0
        }

        let connectRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectRes == 0 else {
            let msg = String(cString: strerror(errno))
            throw IPCError.connectFailed(msg)
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var payload = try encoder.encode(request)
        payload.append(0x0A) // newline frame delimiter

        try Self.writeAll(fd: fd, data: payload)
        let responseData = try Self.readLine(fd: fd)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(IPCResponse.self, from: responseData)
    }

    public static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalSent = 0
            while totalSent < data.count {
                let sent = Darwin.write(fd, base.advanced(by: totalSent), data.count - totalSent)
                if sent < 0 {
                    if errno == EINTR { continue }
                    throw IPCError.ioFailed(String(cString: strerror(errno)))
                }
                if sent == 0 {
                    throw IPCError.ioFailed("Connection closed during write")
                }
                totalSent += sent
            }
        }
    }

    public static func readLine(fd: Int32, maxBytes: Int = 2 * 1024 * 1024) throws -> Data {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count < maxBytes {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw IPCError.ioFailed(String(cString: strerror(errno)))
            }
            if n == 0 {
                break
            }
            if let nlIndex = chunk[0..<n].firstIndex(of: 0x0A) {
                buffer.append(contentsOf: chunk[0..<nlIndex])
                return buffer
            }
            buffer.append(contentsOf: chunk[0..<n])
        }
        guard !buffer.isEmpty else {
            throw IPCError.ioFailed("Empty response")
        }
        return buffer
    }
}

/// Helper to read hardware model string via sysctl (e.g. "Mac15,14").
public enum HardwareInfo {
    public static func modelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(bytes: bytes, encoding: .utf8) ?? "Mac"
    }

    /// Checks whether another known fan-control app is actively running
    /// (ignores idle XPC helpers like `com.crystalidea.macsfancontrol.smcwrite` left behind after quitting the app).
    public static func detectCompetingFanController() -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        task.arguments = ["-fl", "-i", "Macs Fan Control\\.app|TG Pro\\.app"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do {
            try task.run()
            task.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let output = String(data: data, encoding: .utf8), !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            if output.localizedCaseInsensitiveContains("Macs Fan Control.app") {
                return "Macs Fan Control"
            }
            if output.localizedCaseInsensitiveContains("TG Pro.app") {
                return "TG Pro"
            }
            return nil
        } catch {
            return nil
        }
    }
}

/// Config persistence helper.
public enum ConfigStore {
    public static func load(from path: String = FanboyPaths.configPath) -> FanboyConfig {
        let url = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: url) else {
            return FanboyConfig.defaultConfig()
        }
        let decoder = JSONDecoder()
        return ((try? decoder.decode(FanboyConfig.self, from: data)) ?? FanboyConfig.defaultConfig()).sanitized()
    }

    public static func save(_ config: FanboyConfig, to path: String = FanboyPaths.configPath) throws {
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config.sanitized())
        let tmp = dir.appendingPathComponent(".config.\(UUID().uuidString).tmp")
        try data.write(to: tmp, options: .atomic)
        _ = chmod(tmp.path, 0o644)
        do {
            if FileManager.default.fileExists(atPath: path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }
}
