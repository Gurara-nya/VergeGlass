import Darwin
import Foundation

enum BackendMode: String, CaseIterable, Identifiable, Sendable {
    case standalone, compatible
    var id: String { rawValue }
    var title: String { self == .standalone ? "独立运行" : "兼容模式" }
}

actor EmbeddedRuntime {
    static var embeddedBinary: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/mihomo")
    }

    struct Session: Sendable {
        let client: MihomoClient
        let config: CoreConfig
    }

    private let binary: URL
    private let home: URL
    private var socket: String { home.appendingPathComponent("core.sock").path }
    private var task: Process?
    private var channel: TUNChannel?
    private var lastPort: Int?
    private var generation: UInt = 0
    private var resolverBinding: ResolverBinding?

    init(binary: URL = EmbeddedRuntime.embeddedBinary, home: URL = StandalonePaths.runtime) {
        self.binary = binary
        self.home = home
    }

    static func otherTun() async -> Bool {
        let path = CoreEndpoint.defaultClashVergeSocketPath
        guard FileManager.default.fileExists(atPath: path) else { return false }
        if let config = try? await MihomoClient(endpoint: .autoDetected).fetchConfig() {
            return config.tun?.enable == true
        }
        // An unreachable controller must not be treated as consent to replace its routes.
        return FileManager.default.fileExists(atPath: path)
    }

    static func workingTunnel(_ config: CoreConfig) -> Bool {
        guard let tun = config.tun, tun.enable == true, tun.autoRoute == true,
              let device = tun.device, device.hasPrefix("utun"),
              device.dropFirst(4).allSatisfy(\.isNumber), if_nametoindex(device) > 0 else { return false }
        return true
    }

    /// Consult the local routing table only. No packet is sent to the probe address.
    static func routedThrough(_ config: CoreConfig) async -> Bool {
        guard workingTunnel(config), let device = config.tun?.device else { return false }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let route = Process()
                let output = Pipe()
                route.executableURL = URL(fileURLWithPath: "/sbin/route")
                route.arguments = ["-n", "get", "-inet", "203.0.113.1"]
                route.standardOutput = output
                route.standardError = FileHandle.nullDevice
                do {
                    try route.run()
                } catch {
                    continuation.resume(returning: false)
                    return
                }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                route.waitUntilExit()
                let matched = String(decoding: data, as: UTF8.self).split(separator: "\n").contains {
                    $0.split(whereSeparator: \.isWhitespace).map(String.init) == ["interface:", device]
                }
                continuation.resume(returning: matched)
            }
        }
    }

    func checkRoutes(_ config: CoreConfig) async -> Bool {
        await Self.routedThrough(config)
    }

    func needsResolverRefresh() -> Bool {
        guard channel?.isAlive == true, resolverBinding != nil else { return false }
        return resolverBinding?.needsRefresh(PhysicalDNS.current()) == true
    }

    private func availablePort(_ preferred: Int) throws -> Int {
        for candidate in [lastPort, preferred, 17897, 17898, 17899, 0].compactMap({ $0 }) {
            guard candidate == 0 || (1024...65535).contains(candidate) else { continue }
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }
            defer { Darwin.close(fd) }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(candidate).bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let success = withUnsafeMutablePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0
                }
            }
            if success { return Int(UInt16(bigEndian: addr.sin_port)) }
        }
        throw RuntimeFailure("没有可用的本地代理端口。")
    }

    func validate(_ source: Data, library: URL) throws {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: binary.path) else {
            throw RuntimeFailure("安装包内缺少 Mihomo，请重新安装完整版 VergeGlass。")
        }
        try StandalonePaths.createPrivate(home)
        let temp = home.appendingPathComponent("Check-\(UUID().uuidString)")
        try StandalonePaths.createPrivate(temp)
        defer { try? fm.removeItem(at: temp) }
        for name in StandalonePaths.geoFiles {
            let file = library.appendingPathComponent(name)
            let fallback = home.appendingPathComponent(name)
            let from = fm.fileExists(atPath: file.path) ? file : fallback
            if fm.fileExists(atPath: from.path) {
                try fm.copyItem(at: from, to: temp.appendingPathComponent(name))
            }
        }
        let config = try RuntimeConfig.render(source, port: 17897, socket: socket, tun: false)
        try ManagedProcess.validate(executable: binary, home: temp, config: config)
    }

    func running(tun: Bool) -> Bool {
        tun ? (channel?.isAlive == true) : (task?.isRunning == true)
    }

    func stop() async {
        generation &+= 1
        resolverBinding = nil
        let previous = channel
        channel = nil
        let oldTask = task
        task = nil
        ManagedProcess.stop(oldTask)
        if let previous {
            _ = try? await previous.request(HelperMessage(action: .stop))
            previous.close()
        }
        if oldTask != nil { try? FileManager.default.removeItem(atPath: socket) }
    }

    func launch(source: Data, library: URL, tun: Bool, selections: [String: String]) async throws -> Session {
        if tun {
            guard TUNInstaller.installed else { throw RuntimeFailure("请先授权安装当前版本的 TUN 服务。") }
            guard !(await Self.otherTun()) else { throw RuntimeFailure("Clash Verge 正在接管 TUN，请先退出它。") }
        }
        let fm = FileManager.default
        try StandalonePaths.createPrivate(home)
        guard fm.isExecutableFile(atPath: binary.path) else { throw RuntimeFailure("没有找到随应用安装的 Mihomo。") }
        let preferred = try RuntimeConfig.object(source)["mixed-port"] as? Int ?? 7897
        try Task.checkCancellation()
        await stop()
        let token = generation
        let port = try availablePort(preferred)
        let config = try RuntimeConfig.render(source, port: port, socket: socket, tun: tun)
        let api: MihomoClient
        do {
            if tun {
                // Bind only the in-memory copy sent to the privileged service.
                // The helper still revalidates the complete runtime configuration.
                let servers = PhysicalDNS.current()
                let bound = try PhysicalDNS.bind(config, servers: servers)
                if bound.usesSystem { resolverBinding = ResolverBinding(servers) }
                let service = TUNChannel()
                channel = service
                _ = try await service.request(HelperMessage(action: .start, body: bound.data, port: port))
                api = MihomoClient(tunnel: service)
            } else {
                for name in StandalonePaths.geoFiles {
                    let file = library.appendingPathComponent(name)
                    let to = home.appendingPathComponent(name)
                    guard fm.fileExists(atPath: file.path) else { continue }
                    let srcSize = (try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value
                    let dstSize = (try? fm.attributesOfItem(atPath: to.path)[.size] as? NSNumber)?.int64Value
                    if !fm.fileExists(atPath: to.path) || (srcSize != nil && srcSize != dstSize) {
                        try? fm.removeItem(at: to)
                        try fm.copyItem(at: file, to: to)
                    }
                }
                try? fm.removeItem(atPath: socket)
                task = try ManagedProcess.launch(executable: binary, home: home, config: config)
                api = MihomoClient(endpoint: .unixSocket(path: socket))
            }
            for attempt in 0..<200 {
                try Task.checkCancellation()
                guard generation == token else { throw CancellationError() }
                if !tun && task?.isRunning != true { throw RuntimeFailure("内核退出，请检查端口与订阅配置。") }
                if let actual = try? await api.fetchConfig(), actual.activePort == port {
                    let routeReady = tun ? await Self.routedThrough(actual) : true
                    if !routeReady {
                        if attempt > 80 { throw RuntimeFailure("未确认 utun 网卡与路由已生效，已撤回接管。") }
                    } else {
                        lastPort = port
                        if !selections.isEmpty, let proxies = try? await api.fetchProxies() {
                            for (group, name) in selections where proxies[group]?.canManuallySelect == true &&
                                proxies[group]?.all?.contains(name) == true && proxies[group]?.now != name {
                                try? await api.selectProxy(group: group, proxy: name)
                            }
                        }
                        guard token == generation else { throw CancellationError() }
                        return Session(client: api, config: actual)
                    }
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw RuntimeFailure("等待内核就绪超时，请检查网络和规则提供器。")
        } catch {
            if token == generation { await stop() }
            throw error
        }
    }
}
