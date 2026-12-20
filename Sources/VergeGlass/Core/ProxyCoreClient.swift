import Foundation

/// Common API for an external core and both managed runtimes.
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
