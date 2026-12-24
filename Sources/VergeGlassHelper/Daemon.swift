import Foundation
import Darwin
import SystemConfiguration

private actor CoreOwner {
    static let shared = CoreOwner()
    private var process: Process?
    private var owner: UUID?
    private let home = URL(fileURLWithPath: HelperPaths.runtime, isDirectory: true)
    private let api = UnixSocketHTTPTransport(socketPath: HelperPaths.socket)

    func stop(_ identifier: UUID) {
        guard owner == identifier else { return }
        ManagedProcess.stop(process)
        process = nil
        owner = nil
        try? FileManager.default.removeItem(atPath: HelperPaths.socket)
        try? FileManager.default.removeItem(at: home.appendingPathComponent("runtime.json"))
    }

    func run(_ request: HelperMessage, from id: UUID, allowedUser: uid_t) async throws -> Data {
        switch request.action {
        case .ping: return Data()
        case .stop:
            stop(id)
            return Data()
        case .start:
            guard owner == nil || owner == id, let data = request.body else {
                throw RuntimeFailure("另一个 VergeGlass 实例正在使用 TUN。")
            }
            let config = try RuntimeConfig.render(data, port: request.port, socket: HelperPaths.socket, tun: true)
            let binary = URL(fileURLWithPath: HelperPaths.binaryDirectory + "/mihomo")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let attrs = try FileManager.default.attributesOfItem(atPath: home.path)
            guard attrs[.type] as? FileAttributeType == .typeDirectory,
                  attrs[.ownerAccountID] as? Int == 0 else { throw RuntimeFailure("服务运行目录不安全。") }
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: home.path)
            syncGeoDatabases(for: allowedUser)
            try ManagedProcess.validate(executable: binary, home: home, config: config)
            stop(id)
            try? FileManager.default.removeItem(atPath: HelperPaths.socket)
            process = try ManagedProcess.launch(executable: binary, home: home, config: config)
            owner = id
            return Data()
        case .api:
            guard owner == id, process?.isRunning == true else {
                throw RuntimeFailure("TUN 内核未运行。")
            }
            try validate(request)
            let response = try await api.send(method: request.method, path: request.path, body: request.body,
                                              timeoutSeconds: min(22, max(1, request.timeout)))
            guard (200..<300).contains(response.statusCode) else {
                throw RuntimeFailure("TUN 内核请求失败（HTTP \(response.statusCode)）。")
            }
            return response.body
        }
    }

    /// Safely copies regular geo database files from the authorized user's standalone library
    /// using O_NOFOLLOW + uid/size verification so offline TUN validation never stalls on GEOIP/GEOSITE rules.
    private func syncGeoDatabases(for uid: uid_t) {
        guard uid > 0, let pw = getpwuid(uid), let dirPtr = pw.pointee.pw_dir else { return }
        let userHome = String(cString: dirPtr)
        let libraryDir = URL(fileURLWithPath: userHome, isDirectory: true)
            .appendingPathComponent("Library/Application Support/VergeGlass/Library", isDirectory: true)
        let geoNames = ["Country.mmdb", "ASN.mmdb", "geoip.dat", "geosite.dat"]
        let fm = FileManager.default

        for name in geoNames {
            let srcPath = libraryDir.appendingPathComponent(name).path
            let dstURL = home.appendingPathComponent(name)
            let fd = Darwin.open(srcPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { Darwin.close(fd) }

            var st = stat()
            guard Darwin.fstat(fd, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFREG,
                  st.st_uid == uid,
                  st.st_size > 0,
                  st.st_size <= 128 * 1024 * 1024 else { continue }

            if let dstAttrs = try? fm.attributesOfItem(atPath: dstURL.path),
               dstAttrs[.type] as? FileAttributeType == .typeRegular,
               (dstAttrs[.size] as? NSNumber)?.int64Value == Int64(st.st_size) {
                continue
            }

            var data = Data(count: Int(st.st_size))
            let readOK = data.withUnsafeMutableBytes { rawBuf -> Bool in
                guard let base = rawBuf.baseAddress else { return false }
                var offset = 0
                while offset < rawBuf.count {
                    let n = Darwin.read(fd, base.advanced(by: offset), rawBuf.count - offset)
                    if n > 0 { offset += n }
                    else if n < 0 && errno == EINTR { continue }
                    else { return false }
                }
                return true
            }
            guard readOK else { continue }
            try? data.write(to: dstURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dstURL.path)
        }
    }

    // Never forward the general configuration reloader, firmware updater or a user
    // supplied path. The protected controller is not accessible outside the helper.
    private func validate(_ req: HelperMessage) throws {
        let path = req.path
        guard path.utf8.count < 8192, path.utf8.allSatisfy({ (33...126).contains($0) }),
              !Self.hasTraversalSegment(path), (req.body?.count ?? 0) < 65536 else {
            throw RuntimeFailure("无效请求。")
        }
        switch req.method {
        case "GET":
            if ["/version", "/configs", "/proxies", "/connections", "/rules"].contains(path) { return }
            if path.hasPrefix("/proxies/"), path.contains("/delay?url=") { return }
        case "POST":
            if path == "/cache/fakeip/flush" { return }
        case "DELETE":
            if path == "/connections" || path.hasPrefix("/connections/") { return }
        case "PUT":
            if path.hasPrefix("/proxies/"), let data = req.body,
               let obj = try? RuntimeConfig.object(data), obj.count == 1, obj["name"] is String { return }
        case "PATCH":
            if path == "/configs", let data = req.body, let obj = try? RuntimeConfig.object(data),
               obj.keys.allSatisfy({ ["mode", "ipv6", "allow-lan", "log-level"].contains($0) }) {
                if let level = obj["log-level"] {
                    guard let levelStr = level as? String,
                          ["debug", "info", "warning", "error", "silent"].contains(levelStr) else {
                        throw RuntimeFailure("无效日志级别。")
                    }
                }
                return
            }
        default: break
        }
        throw RuntimeFailure("后台服务已拒绝未授权的请求。")
    }

    private static func hasTraversalSegment(_ rawPath: String) -> Bool {
        let pathOnly = rawPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? rawPath
        for segment in pathOnly.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." || segment == ".." { return true }
            if let decoded = segment.removingPercentEncoding {
                if decoded == "." || decoded == ".." || decoded.contains("/") || decoded.contains("\0") {
                    return true
                }
            }
        }
        return false
    }

    func stream(_ path: String, from id: UUID) throws -> AsyncThrowingStream<Data, Error> {
        let allowed = ["/traffic", "/memory", "/logs?level=info", "/logs?level=debug",
                       "/logs?level=warning", "/logs?level=error"]
        guard allowed.contains(path), owner == id, process?.isRunning == true else {
            throw RuntimeFailure("无法打开 TUN 数据流。")
        }
        return api.streamLines(path: path)
    }
}

private final class Session: NSObject, HelperService, @unchecked Sendable {
    private let id = UUID()
    private let allowedUser: uid_t
    private let lock = NSLock()
    private var streams: [String: Task<Void, Never>] = [:]
    private var closed = false
    private weak var connection: NSXPCConnection?

    init(_ connection: NSXPCConnection, allowedUser: uid_t) {
        self.connection = connection
        self.allowedUser = allowedUser
    }

    func perform(_ request: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
        let uid = allowedUser
        Task {
            do {
                guard !lock.withLock({ closed }), request.count < 36 * 1024 * 1024 else {
                    throw RuntimeFailure("服务连接已关闭或请求过大。")
                }
                let packet = try JSONDecoder().decode(HelperMessage.self, from: request)
                let response = try await CoreOwner.shared.run(packet, from: id, allowedUser: uid)
                if lock.withLock({ closed }) { await CoreOwner.shared.stop(id) }
                reply(response, nil)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func begin(_ path: String, identifier: String) {
        lock.withLock {
            guard !closed, streams.count < 12, streams[identifier] == nil,
                  let client = connection?.remoteObjectProxy as? HelperEvents else { return }
            streams[identifier] = Task { [id] in
                do {
                    let source = try await CoreOwner.shared.stream(path, from: id)
                    for try await data in source {
                        if Task.isCancelled { return }
                        client.receive(identifier, data: data, failure: nil)
                    }
                    client.receive(identifier, data: nil, failure: nil)
                } catch { client.receive(identifier, data: nil, failure: error.localizedDescription) }
            }
        }
    }

    func end(_ identifier: String) {
        lock.withLock { streams.removeValue(forKey: identifier) }?.cancel()
    }

    func close() {
        lock.withLock {
            closed = true
            for stream in streams.values { stream.cancel() }
            streams.removeAll()
        }
        Task { [id] in await CoreOwner.shared.stop(id) }
    }
}

private final class Delegate: NSObject, NSXPCListenerDelegate {
    let allowedUser: uid_t
    let clientHash: String
    init(user: uid_t, hash: String) { allowedUser = user; self.clientHash = hash }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        var console: uid_t = 0
        guard connection.effectiveUserIdentifier == allowedUser,
              SCDynamicStoreCopyConsoleUser(nil, &console, nil) != nil,
              allowedUser == console else { return false }
        connection.setCodeSigningRequirement("identifier \"dev.vergeglass.app\" and cdhash H\"\(clientHash)\"")
        let session = Session(connection, allowedUser: allowedUser)
        connection.exportedInterface = NSXPCInterface(with: HelperService.self)
        connection.remoteObjectInterface = NSXPCInterface(with: HelperEvents.self)
        connection.exportedObject = session
        connection.invalidationHandler = { session.close() }
        connection.interruptionHandler = { [weak connection] in connection?.invalidate() }
        connection.resume()
        return true
    }
}

@main
enum ServiceMain {
    // This branch is intentionally unavailable to the root service. Both the
    // executable and the config are fixed relative to the packaged user runtime.
    private static func supervise() -> Never {
        let parent = getppid()
        guard parent > 1 else { exit(1) }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent().appendingPathComponent("mihomo")
        let home = FileManager.default.currentDirectoryPath
        child.arguments = ["-d", home, "-f", home + "/runtime.json"]
        child.terminationHandler = { process in exit(process.terminationStatus) }
        do { try child.run() } catch { exit(1) }
        signal(SIGTERM, SIG_IGN)
        let exited = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        let stopped = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        let stopChild: @Sendable () -> Void = { ManagedProcess.stop(child); exit(0) }
        exited.setEventHandler(handler: stopChild)
        stopped.setEventHandler(handler: stopChild)
        exited.activate()
        stopped.activate()
        if getppid() != parent { stopChild() }
        withExtendedLifetime((exited, stopped)) { dispatchMain() }
    }

    static func main() {
        let args = CommandLine.arguments
        if geteuid() != 0 && args.count == 2 && args[1] == "--supervise" { supervise() }
        guard geteuid() == 0, args.count == 3, let uid = uid_t(args[1]), uid > 0,
              args[2].count == 40, args[2].allSatisfy(\.isHexDigit) else { exit(64) }
        umask(0o077)
        let delegate = Delegate(user: uid, hash: args[2])
        let listener = NSXPCListener(machServiceName: HelperPaths.label)
        listener.delegate = delegate
        listener.resume()
        withExtendedLifetime((listener, delegate)) { dispatchMain() }
    }
}
