import Foundation

/// Abstract backend interface so VergeGlass can talk to Clash Verge's running Mihomo socket (Plan A)
/// and later swap in a self-managed Mihomo daemon + profile engine (Plan B) without touching the UI.
public protocol ProxyCoreClient: Sendable {
    var endpoint: CoreEndpoint { get }

    func fetchVersion() async throws -> CoreVersion
    func fetchConfig() async throws -> CoreConfig
    func patchConfig(_ patch: ConfigPatch) async throws
    func reloadConfig(payload: String, force: Bool) async throws
    func fetchProxies() async throws -> [String: ProxyItem]
    func selectProxy(group: String, proxy: String) async throws
    func measureDelay(proxy: String, testURL: String, timeoutMs: Int) async throws -> Int
    func fetchConnections() async throws -> ConnectionsSnapshot
    func closeConnection(id: String) async throws
    func closeAllConnections() async throws
    func fetchRules() async throws -> [RuleItem]
    func flushFakeIP() async throws

    func trafficStream() -> AsyncThrowingStream<TrafficPayload, Error>
    func memoryStream() -> AsyncThrowingStream<MemoryInfo, Error>
    func logStream(level: LogLevel) -> AsyncThrowingStream<RawLogPayload, Error>
}

public enum CoreClientError: LocalizedError, Sendable {
    case socketNotFound(String)
    case connectionFailed(String)
    case invalidResponse(String)
    case httpError(statusCode: Int, message: String)
    case timeout
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .socketNotFound(let path):
            return "未找到 Mihomo Socket：\(path)\n请确认 Clash Verge 已启动。"
        case .connectionFailed(let msg):
            return "无法连接到代理内核：\(msg)"
        case .invalidResponse(let msg):
            return "内核响应格式异常：\(msg)"
        case .httpError(let code, let msg):
            return "内核返回 HTTP \(code)：\(msg)"
        case .timeout:
            return "请求超时"
        case .cancelled:
            return "请求已取消"
        }
    }
}
