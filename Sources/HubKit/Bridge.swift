import Darwin
import Foundation
import HubProviders

/// Where the desktop app keeps its data, shared by the app and by the MCP entry point.
public enum HubPaths {
    public static func dataDirectory(environment: [String:String] = ProcessInfo.processInfo.environment,
                                     development: Bool) throws -> URL {
        if let path = environment["AGENTHUB_DATA_DIR"], !path.isEmpty {
            guard path.hasPrefix("/"), path != "/" else { throw HubStoreError.invalid("AGENTHUB_DATA_DIR 需要指向专用的绝对路径。") }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return support.appendingPathComponent(development ? "org.agenthub.desktop.development" : "org.agenthub.desktop", isDirectory: true)
    }

    /// The bridge socket for a data directory. Unix socket paths are limited to 104 bytes, so a long data
    /// directory uses a per-user 0700 folder under /tmp keyed by a hash of the directory.
    public static func bridgeSocket(dataDirectory: URL) -> URL {
        let direct = dataDirectory.appendingPathComponent("bridge.sock")
        if direct.path.utf8.count < 100 { return direct }
        var hash: UInt64 = 1469598103934665603
        for byte in dataDirectory.standardizedFileURL.path.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        let folder = URL(fileURLWithPath: "/tmp/agenthub-\(getuid())", isDirectory: true)
        return folder.appendingPathComponent(String(hash, radix: 16) + ".sock")
    }
}

/// One request over the bridge: newline-delimited JSON, one response per request.
public struct BridgeRequest: Codable, Sendable {
    public var id: String
    public var method: String
    public var params: [String: BridgeValue]
    public init(id: String = UUID().uuidString, method: String, params: [String: BridgeValue] = [:]) {
        self.id = id
        self.method = method
        self.params = params
    }
    public func string(_ key: String) -> String? {
        if case .string(let v)? = params[key] { return v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : v }
        return nil
    }
    public func number(_ key: String) -> Double? {
        switch params[key] {
        case .number(let v)?: return v
        case .string(let v)?: return Double(v)
        default: return nil
        }
    }
    public func strings(_ key: String) -> [String] {
        switch params[key] {
        case .array(let values)?: return values.compactMap { if case .string(let s) = $0 { return s } else { return nil } }
        case .string(let v)?: return v.split(separator: "\n").map(String.init)
        default: return []
        }
    }
}

public struct BridgeResponse: Codable, Sendable {
    public var id: String
    public var result: BridgeValue?
    public var error: String?
    public init(id: String, result: BridgeValue? = nil, error: String? = nil) {
        self.id = id
        self.result = result
        self.error = error
    }
}

/// A JSON value that round-trips through Codable.
public indirect enum BridgeValue: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([BridgeValue]), object([String: BridgeValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([BridgeValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: BridgeValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    /// Any Encodable value as a bridge value.
    public static func from<T: Encodable>(_ value: T) throws -> BridgeValue {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try JSONDecoder().decode(BridgeValue.self, from: encoder.encode(value))
    }

    public var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let v): return v
        case .number(let v): return v
        case .string(let v): return v
        case .array(let v): return v.map(\.any)
        case .object(let v): return v.mapValues(\.any)
        }
    }
}

/// The desktop side: a Unix socket that only this user can reach. Each connection carries one or more
/// newline-delimited requests; the handler runs on the app's own engine.
public final class HubBridgeServer: @unchecked Sendable {
    public typealias Handler = @Sendable (BridgeRequest) async -> BridgeResponse
    public let socketURL: URL
    private let handler: Handler
    private var listener: Int32 = -1
    private let lock = NSLock()
    private var running = false

    public init(socketURL: URL, handler: @escaping Handler) {
        self.socketURL = socketURL
        self.handler = handler
    }

    public func start() throws {
        let folder = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        // A folder this user owns but left open to others (for example a data directory made with the default
        // umask) is narrowed to 0700. A folder owned by someone else, or a symbolic link, is still refused.
        if lstat(folder.path, &info) == 0, info.st_uid == getuid(), (info.st_mode & S_IFMT) == S_IFDIR,
           (info.st_mode & 0o077) != 0, !folder.path.hasPrefix(NSHomeDirectory()) {
            _ = chmod(folder.path, 0o700)
        }
        guard lstat(folder.path, &info) == 0, info.st_uid == getuid(), (info.st_mode & 0o077) == 0 || folder.path.hasPrefix(NSHomeDirectory()) else {
            throw HubStoreError.invalid("派单入口的目录权限不安全：\(folder.path)")
        }
        unlink(socketURL.path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HubStoreError.invalid("无法创建派单入口。") }
        var address = Self.address(socketURL.path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(socketURL.path, 0o600) == 0, listen(fd, 16) == 0 else {
            close(fd)
            throw HubStoreError.invalid("无法监听派单入口：\(String(cString: strerror(errno)))")
        }
        lock.withLock { listener = fd; running = true }
        let thread = Thread { [weak self] in self?.acceptLoop(fd) }
        thread.name = "AgentHub bridge"
        thread.start()
    }

    public func stop() {
        let fd: Int32 = lock.withLock { running = false; let f = listener; listener = -1; return f }
        if fd >= 0 { shutdown(fd, SHUT_RDWR); close(fd) }
        unlink(socketURL.path)
    }

    private func acceptLoop(_ fd: Int32) {
        while lock.withLock({ running }) {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { if errno == EINTR { continue } else { return } }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { close(client); continue }
            let thread = Thread { [handler] in Self.serve(client, handler: handler) }
            thread.start()
        }
    }

    private static func serve(_ fd: Int32, handler: @escaping Handler) {
        defer { close(fd) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(fd, &chunk, chunk.count)
            guard count > 0 else { return }
            buffer.append(contentsOf: chunk[0..<count])
            guard buffer.count < 4_000_000 else { return }
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                let response: BridgeResponse
                if let request = try? JSONDecoder().decode(BridgeRequest.self, from: line) {
                    let box = ResponseBox()
                    let done = DispatchSemaphore(value: 0)
                    Task { box.value = await handler(request); done.signal() }
                    done.wait()
                    response = box.value ?? BridgeResponse(id: request.id, error: "没有结果。")
                } else {
                    response = BridgeResponse(id: "", error: "无法解析请求。")
                }
                guard var data = try? JSONEncoder().encode(response) else { return }
                data.append(0x0A)
                let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
                guard written == data.count else { return }
            }
        }
    }

    private final class ResponseBox: @unchecked Sendable { var value: BridgeResponse? }

    static func address(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8.prefix(103))
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }
}

/// The client side, used by the MCP entry point and by tests.
public enum HubBridgeClient {
    public static func call(_ request: BridgeRequest, socket: URL, timeout: TimeInterval = 120) throws -> BridgeResponse {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HubStoreError.invalid("无法连接 Agent Hub。") }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var address = HubBridgeServer.address(socket.path)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else {
            throw HubStoreError.invalid("Agent Hub 桌面端没有运行，或派单入口不可用（\(socket.path)）。请先打开 Agent Hub。")
        }
        var data = try JSONEncoder().encode(request)
        data.append(0x0A)
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        guard written == data.count else { throw HubStoreError.invalid("发送请求失败。") }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while buffer.firstIndex(of: 0x0A) == nil {
            let count = read(fd, &chunk, chunk.count)
            guard count > 0 else { throw HubStoreError.invalid("Agent Hub 没有返回结果（超时或连接已关闭）。") }
            buffer.append(contentsOf: chunk[0..<count])
        }
        let line = buffer[buffer.startIndex..<buffer.firstIndex(of: 0x0A)!]
        return try JSONDecoder().decode(BridgeResponse.self, from: line)
    }
}
