import CryptoKit
import Foundation
import Security

enum TUNInstaller {
    private static func currentHash() throws -> String {
        var running: SecCode?
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let metadata = info as? [String: Any], let digest = metadata[kSecCodeInfoUnique as String] as? Data,
              digest.count == 20 else { throw RuntimeFailure("无法读取应用签名，请从应用程序目录运行已签名版本。") }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static var installed: Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: HelperPaths.plist)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let args = plist["ProgramArguments"] as? [String], let hash = try? currentHash() else { return false }
        return args == [HelperPaths.binaryDirectory + "/VergeGlassHelper", String(getuid()), hash]
    }

    @concurrent
    static func install() async throws {
        let cdhash = try currentHash()
        let binaries = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        guard Bundle.main.bundleURL.path == "/Applications/VergeGlass.app" else {
            throw RuntimeFailure("请先将 VergeGlass 放入「应用程序」目录，再安装 TUN 服务。")
        }
        let daemon = HelperPaths.binaryDirectory + "/VergeGlassHelper"
        let plist: [String: Any] = [
            "Label": HelperPaths.label,
            "ProgramArguments": [daemon, String(getuid()), cdhash],
            "AssociatedBundleIdentifiers": ["dev.vergeglass.app"],
            "MachServices": [HelperPaths.label: true],
            "ProcessType": "Interactive",
            "Umask": 63
        ]
        let encoded = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .base64EncodedString()
        let base = HelperPaths.binaryDirectory
        // Stage in a root-owned directory. Pin each file before launchd can run it.
        var script = """
        set -eu
        umask 077
        /usr/bin/install -d -o root -g wheel -m 755 '\(base)'
        stage=$(/usr/bin/mktemp -d '\(base)/stage.XXXXXXXX')

        """
        for name in ["VergeGlassHelper", "mihomo"] {
            let source = binaries.appendingPathComponent(name)
            let digest = SHA256.hash(data: try Data(contentsOf: source, options: .mappedIfSafe))
                .map { String(format: "%02x", $0) }.joined()
            script += """
            /usr/bin/install -o root -g wheel -m 755 '\(source.path)' "$stage/\(name)"
            cd "$stage"
            /bin/echo '\(digest)  \(name)' | /usr/bin/shasum -a 256 -c - >/dev/null
            /usr/bin/codesign --verify --strict "$stage/\(name)"

            """ + "\n"
        }
        script += """
        /bin/echo '\(encoded)' | /usr/bin/base64 -D > "$stage/service.plist"
        /bin/chmod 644 "$stage/service.plist"
        /bin/launchctl bootout system/\(HelperPaths.label) >/dev/null 2>&1 || :
        /bin/mv -f "$stage/VergeGlassHelper" '\(daemon)'
        /bin/mv -f "$stage/mihomo" '\(base)/mihomo'
        /bin/mv -f "$stage/service.plist" '\(HelperPaths.plist)'
        cd /
        /bin/rmdir "$stage"
        /bin/launchctl bootstrap system '\(HelperPaths.plist)'
        """
        try authorize(script)
    }

    @concurrent
    static func uninstall() async throws {
        let base = HelperPaths.binaryDirectory
        try authorize("""
        set -eu
        /bin/launchctl bootout system/\(HelperPaths.label) >/dev/null 2>&1 || :
        for file in '\(HelperPaths.plist)' '\(base)/mihomo' '\(base)/VergeGlassHelper'; do
            if [ -f "$file" ]; then /bin/unlink "$file"; fi
        done
        /bin/rmdir '\(base)' 2>/dev/null || :
        """)
    }

    private static func authorize(_ script: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        let quoted = script.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        process.arguments = ["-e", "do shell script \"\(quoted)\" with administrator privileges"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw RuntimeFailure("后台服务操作被取消或失败，请检查系统设置中的后台项目。")
        }
    }
}

/// Receives newline-delimited JSON from the privileged core. Avoid retaining the
/// channel from its own XPC exported object.
private final class EventReceiver: NSObject, HelperEvents, @unchecked Sendable {
    typealias Stream = AsyncThrowingStream<Data, Error>
    private let lock = NSLock()
    private var streams: [String: Stream.Continuation] = [:]

    func add(_ id: String, _ stream: Stream.Continuation) {
        lock.withLock { streams[id] = stream }
    }

    func remove(_ id: String) {
        _ = lock.withLock { streams.removeValue(forKey: id) }
    }

    func receive(_ identifier: String, data: Data?, failure: String?) {
        guard let stream = lock.withLock({ streams[identifier] }) else { return }
        if let data { stream.yield(data) }
        else if let failure { stream.finish(throwing: RuntimeFailure(failure)) }
        else { stream.finish() }
    }

    func finish() {
        let all = lock.withLock { let all = Array(streams.values); streams.removeAll(); return all }
        for stream in all { stream.finish(throwing: CoreClientError.connectionFailed("TUN 服务已停止。")) }
    }
}

private final class ContinuationOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        let cont = lock.withLock { () -> CheckedContinuation<T, Error>? in
            let current = continuation
            continuation = nil
            return current
        }
        cont?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        let cont = lock.withLock { () -> CheckedContinuation<T, Error>? in
            let current = continuation
            continuation = nil
            return current
        }
        cont?.resume(throwing: error)
    }
}

final class TUNChannel: @unchecked Sendable {
    private let connection: NSXPCConnection
    private let receiver = EventReceiver()
    private let stateLock = NSLock()
    private var alive = true

    var isAlive: Bool {
        stateLock.withLock { alive }
    }

    init() {
        connection = NSXPCConnection(machServiceName: HelperPaths.label, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: HelperService.self)
        connection.exportedInterface = NSXPCInterface(with: HelperEvents.self)
        connection.exportedObject = receiver
        let markDead: @Sendable () -> Void = { [stateLock, weak self] in
            stateLock.withLock { self?.alive = false }
        }
        connection.interruptionHandler = { [receiver, weak connection] in
            markDead()
            receiver.finish()
            connection?.invalidate()
        }
        connection.invalidationHandler = { [receiver] in
            markDead()
            receiver.finish()
        }
        connection.resume()
    }

    static func checkAvailability() async throws {
        let channel = TUNChannel()
        defer { channel.close() }
        _ = try await channel.request(HelperMessage(action: .ping))
    }

    deinit {
        stateLock.withLock { alive = false }
        connection.invalidate()
    }

    func close() {
        stateLock.withLock { alive = false }
        connection.invalidate()
    }

    func request(_ message: HelperMessage) async throws -> Data {
        guard isAlive else {
            throw CoreClientError.connectionFailed("TUN 服务连接已断开。")
        }
        let data = try JSONEncoder().encode(message)
        return try await withCheckedThrowingContinuation { continuation in
            let once = ContinuationOnce(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self] _ in
                self?.stateLock.withLock { self?.alive = false }
                once.resume(throwing: RuntimeFailure("无法连接 TUN 服务，请在设置中重新授权服务。"))
            }
            guard let service = proxy as? HelperService else {
                once.resume(throwing: CoreClientError.connectionFailed("TUN 服务不可用。"))
                return
            }
            service.perform(data) { body, reason in
                if let body { once.resume(returning: body) }
                else { once.resume(throwing: RuntimeFailure(reason ?? "TUN 服务出错。")) }
            }
        }
    }

    func stream(_ path: String) -> AsyncThrowingStream<Data, Error> {
        let id = UUID().uuidString
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(512)) { [self] stream in
            receiver.add(id, stream)
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in stream.finish(throwing: error) }
            stream.onTermination = { [weak self] _ in
                self?.receiver.remove(id)
                (self?.connection.remoteObjectProxy as? HelperService)?.end(id)
            }
            (proxy as? HelperService)?.begin(path, identifier: id)
        }
    }
}
