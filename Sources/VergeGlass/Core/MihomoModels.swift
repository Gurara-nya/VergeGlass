import Foundation

// MARK: - Connection Endpoint

public enum CoreEndpoint: Codable, Equatable, Hashable, Sendable {
    case unixSocket(path: String)
    case http(host: String, port: Int, secret: String?)

    public static var defaultClashVergeSocketPath: String {
        "/var/run/clash-verge-service/users/\(getuid())/verge-mihomo.sock"
    }

    public static var autoDetected: CoreEndpoint {
        .unixSocket(path: defaultClashVergeSocketPath)
    }

    public var displayTitle: String {
        switch self {
        case .unixSocket(let path):
            return URL(fileURLWithPath: path).lastPathComponent
        case .http(let host, let port, _):
            return "\(host):\(port)"
        }
    }

    public var detailPath: String {
        switch self {
        case .unixSocket(let path):
            return path
        case .http(let host, let port, _):
            return "http://\(host):\(port)"
        }
    }
}

// MARK: - Core Version & Config

public struct CoreVersion: Codable, Equatable, Sendable {
    public let meta: Bool?
    public let version: String
}

public enum ProxyMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case rule
    case global
    case direct

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .rule: return "规则"
        case .global: return "全局"
        case .direct: return "直连"
        }
    }

    public var englishTitle: String {
        switch self {
        case .rule: return "Rule"
        case .global: return "Global"
        case .direct: return "Direct"
        }
    }

    public var symbolName: String {
        switch self {
        case .rule: return "point.3.connected.trianglepath.dotted"
        case .global: return "globe"
        case .direct: return "arrow.up.right.circle"
        }
    }
}

public struct TunConfig: Codable, Equatable, Sendable {
    public let enable: Bool?
    public let device: String?
    public let stack: String?
    public let autoRoute: Bool?
    public let autoDetectInterface: Bool?
    public let mtu: Int?

    enum CodingKeys: String, CodingKey {
        case enable, device, stack, mtu
        case autoRoute = "auto-route"
        case autoDetectInterface = "auto-detect-interface"
    }
}

public struct CoreConfig: Codable, Equatable, Sendable {
    public let port: Int?
    public let socksPort: Int?
    public let mixedPort: Int?
    public let allowLan: Bool?
    public let mode: String?
    public let logLevel: String?
    public let ipv6: Bool?
    public let sniffing: Bool?
    public let tcpConcurrent: Bool?
    public let tun: TunConfig?

    enum CodingKeys: String, CodingKey {
        case port, mode, ipv6, sniffing, tun
        case socksPort = "socks-port"
        case mixedPort = "mixed-port"
        case allowLan = "allow-lan"
        case logLevel = "log-level"
        case tcpConcurrent = "tcp-concurrent"
    }

    public var proxyMode: ProxyMode {
        ProxyMode(rawValue: (mode ?? "rule").lowercased()) ?? .rule
    }

    public var activePort: Int? {
        if let mixedPort, mixedPort > 0 { return mixedPort }
        if let port, port > 0 { return port }
        if let socksPort, socksPort > 0 { return socksPort }
        return nil
    }
}

public struct TunPatch: Encodable, Sendable {
    public var enable: Bool
    public var stack: String?
    public var autoRoute: Bool?
    public var autoDetectInterface: Bool?
    public var dnsHijack: [String]?

    public init(
        enable: Bool,
        stack: String? = nil,
        autoRoute: Bool? = nil,
        autoDetectInterface: Bool? = nil,
        dnsHijack: [String]? = nil
    ) {
        self.enable = enable
        self.stack = stack
        self.autoRoute = autoRoute
        self.autoDetectInterface = autoDetectInterface
        self.dnsHijack = dnsHijack
    }

    enum CodingKeys: String, CodingKey {
        case enable, stack
        case autoRoute = "auto-route"
        case autoDetectInterface = "auto-detect-interface"
        case dnsHijack = "dns-hijack"
    }
}

public struct ConfigPatch: Encodable, Sendable {
    public var mode: String?
    public var allowLan: Bool?
    public var ipv6: Bool?
    public var logLevel: String?
    public var tun: TunPatch?

    public init(
        mode: String? = nil,
        allowLan: Bool? = nil,
        ipv6: Bool? = nil,
        logLevel: String? = nil,
        tun: TunPatch? = nil
    ) {
        self.mode = mode
        self.allowLan = allowLan
        self.ipv6 = ipv6
        self.logLevel = logLevel
        self.tun = tun
    }

    enum CodingKeys: String, CodingKey {
        case mode, ipv6, tun
        case allowLan = "allow-lan"
        case logLevel = "log-level"
    }
}

// MARK: - Proxies

public struct ProxiesResponse: Codable, Sendable {
    public let proxies: [String: ProxyItem]
}

public struct DelayHistoryEntry: Codable, Equatable, Sendable {
    public let time: String?
    public let delay: Int
}

public struct ProxyItem: Codable, Equatable, Identifiable, Sendable {
    public let name: String
    public let type: String
    public let now: String?
    public let all: [String]?
    public let alive: Bool?
    public let udp: Bool?
    public let tfo: Bool?
    public let hidden: Bool?
    public let icon: String?
    public let testUrl: String?
    public let history: [DelayHistoryEntry]?

    public var id: String { name }

    public var isGroup: Bool {
        guard let all else { return false }
        return !all.isEmpty
    }

    public var isSelectableGroup: Bool {
        isGroup && (type == "Selector" || type == "Fallback" || type == "URLTest" || type == "LoadBalance")
    }

    public var canManuallySelect: Bool {
        isGroup && type == "Selector"
    }

    public var isBuiltInPolicy: Bool {
        ["Direct", "Reject", "RejectDrop", "Compatible", "Pass", "PassRule"].contains(type)
    }

    public var latestDelay: Int? {
        guard let last = history?.last else { return nil }
        return last.delay
    }
}

public struct DelayResponse: Codable, Sendable {
    public let delay: Int
}

// MARK: - Traffic & Memory

public struct TrafficPayload: Codable, Sendable {
    public let up: Int64
    public let down: Int64
    public let upTotal: Int64?
    public let downTotal: Int64?
}

public struct TrafficSample: Identifiable, Equatable, Sendable {
    private static nonisolated(unsafe) var sequenceCounter: UInt64 = 0
    private static let sequenceLock = NSLock()

    private static func nextID() -> UInt64 {
        sequenceLock.lock()
        defer { sequenceLock.unlock() }
        sequenceCounter &+= 1
        return sequenceCounter
    }

    public let id: UInt64
    public let timestamp: Date
    public let up: Int64
    public let down: Int64
    public let upTotal: Int64?
    public let downTotal: Int64?

    public init(id: UInt64? = nil, timestamp: Date = Date(), up: Int64, down: Int64, upTotal: Int64? = nil, downTotal: Int64? = nil) {
        self.id = id ?? Self.nextID()
        self.timestamp = timestamp
        self.up = up
        self.down = down
        self.upTotal = upTotal
        self.downTotal = downTotal
    }
}

public struct MemoryInfo: Codable, Equatable, Sendable {
    public let inuse: Int64
    public let oslimit: Int64
}

// MARK: - Connections & Per-App Aggregation

public struct ConnectionsSnapshot: Codable, Sendable {
    public let downloadTotal: Int64
    public let uploadTotal: Int64
    public let connections: [ActiveConnection]?
    public let memory: Int64?
}

public struct ActiveConnection: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let metadata: ConnectionMetadata
    public let upload: Int64
    public let download: Int64
    public let start: String
    public let chains: [String]
    public let rule: String
    public let rulePayload: String?

    public var displayHost: String {
        if let sniff = metadata.sniffHost, !sniff.isEmpty { return sniff }
        if let host = metadata.host, !host.isEmpty { return host }
        if let dest = metadata.destinationIP, !dest.isEmpty { return dest }
        return metadata.remoteDestination ?? "Unknown"
    }

    public var displayProcess: String {
        if let proc = metadata.process, !proc.isEmpty { return proc }
        if let path = metadata.processPath, !path.isEmpty {
            return URL(fileURLWithPath: path).lastPathComponent
        }
        return "System / Unknown"
    }

    public var primaryChain: String {
        chains.first ?? "DIRECT"
    }

    public var exitProxy: String {
        chains.last ?? "DIRECT"
    }
}

public struct ConnectionMetadata: Codable, Equatable, Sendable {
    public let network: String?
    public let type: String?
    public let sourceIP: String?
    public let destinationIP: String?
    public let sourcePort: String?
    public let destinationPort: String?
    public let inboundName: String?
    public let host: String?
    public let sniffHost: String?
    public let process: String?
    public let processPath: String?
    public let remoteDestination: String?
}

public struct LiveConnectionRow: Identifiable, Equatable, Sendable {
    public let connection: ActiveConnection
    public let upSpeed: Int64
    public let downSpeed: Int64
    public let startedAt: Date?

    public var id: String { connection.id }
    public var totalSpeed: Int64 { upSpeed + downSpeed }
}

public struct AppTrafficSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let processName: String
    public let processPath: String?
    public let connectionCount: Int
    public let uploadTotal: Int64
    public let downloadTotal: Int64
    public let upSpeed: Int64
    public let downSpeed: Int64
    public let topHosts: [String]
    public let primaryProxies: [String]
    public let connections: [LiveConnectionRow]

    public var totalBytes: Int64 { uploadTotal + downloadTotal }
    public var totalSpeed: Int64 { upSpeed + downSpeed }
}

// MARK: - Rules

public struct RulesResponse: Codable, Sendable {
    public let rules: [RuleItem]

    public init(rules: [RuleItem]) {
        self.rules = rules
    }

    public init(from decoder: Decoder) throws {
        struct RawRule: Decodable {
            let index: Int?
            let type: String
            let payload: String
            let proxy: String
            let size: Int?
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawRules = try container.decode([RawRule].self, forKey: .rules)
        var built: [RuleItem] = []
        built.reserveCapacity(rawRules.count)
        for (offset, raw) in rawRules.enumerated() {
            built.append(RuleItem(
                id: offset,
                index: raw.index ?? offset,
                type: raw.type,
                payload: raw.payload,
                proxy: raw.proxy,
                size: raw.size
            ))
        }
        self.rules = built
    }

    enum CodingKeys: String, CodingKey {
        case rules
    }
}

public struct RuleItem: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let index: Int?
    public let type: String
    public let payload: String
    public let proxy: String
    public let size: Int?

    public init(id: Int? = nil, index: Int? = nil, type: String, payload: String, proxy: String, size: Int? = nil) {
        let resolved = id ?? index ?? 0
        self.id = resolved
        self.index = index ?? resolved
        self.type = type
        self.payload = payload
        self.proxy = proxy
        self.size = size
    }
}

// MARK: - Logs

public enum LogLevel: String, CaseIterable, Identifiable, Codable, Sendable {
    case debug
    case info
    case warning
    case error

    public var id: String { rawValue }

    public var displayTitle: String {
        rawValue.uppercased()
    }
}

public struct RawLogPayload: Codable, Sendable {
    public let type: String
    public let payload: String
}

public struct LogEntry: Identifiable, Equatable, Sendable {
    private static nonisolated(unsafe) var sequenceCounter: UInt64 = 0
    private static let sequenceLock = NSLock()

    private static func nextID() -> UInt64 {
        sequenceLock.lock()
        defer { sequenceLock.unlock() }
        sequenceCounter &+= 1
        return sequenceCounter
    }

    public static func formatHMS(_ date: Date) -> String {
        var secs = time_t(date.timeIntervalSince1970)
        var tmVal = tm()
        localtime_r(&secs, &tmVal)
        return String(format: "%02d:%02d:%02d", tmVal.tm_hour, tmVal.tm_min, tmVal.tm_sec)
    }

    public let id: UInt64
    public let timestamp: Date
    public let timeText: String
    public let level: String
    public let payload: String

    public init(id: UInt64? = nil, timestamp: Date = Date(), level: String, payload: String) {
        self.id = id ?? Self.nextID()
        self.timestamp = timestamp
        self.timeText = Self.formatHMS(timestamp)
        self.level = level
        self.payload = payload
    }
}

// MARK: - Connection State

public enum CoreConnectionState: Equatable, Sendable {
    case connecting
    case connected(version: String)
    case disconnected(reason: String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}
