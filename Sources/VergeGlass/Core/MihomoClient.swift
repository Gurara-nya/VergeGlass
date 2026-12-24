import Foundation

public final class MihomoClient: ProxyCoreClient, Sendable {
    public let endpoint: CoreEndpoint
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder
    private let tunnel: TUNChannel?

    init(tunnel: TUNChannel) {
        self.endpoint = .unixSocket(path: HelperPaths.socket)
        self.tunnel = tunnel
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
    }

    public init(endpoint: CoreEndpoint) {
        self.endpoint = endpoint
        self.tunnel = nil
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
    }

    // MARK: - REST Requests

    public func fetchVersion() async throws -> CoreVersion {
        let data = try await request(method: "GET", path: "/version")
        return try decode(CoreVersion.self, from: data)
    }

    public func fetchConfig() async throws -> CoreConfig {
        let data = try await request(method: "GET", path: "/configs")
        return try decode(CoreConfig.self, from: data)
    }

    public func patchConfig(_ patch: ConfigPatch) async throws {
        let body = try encoder.encode(patch)
        _ = try await request(method: "PATCH", path: "/configs", body: body)
    }

    public func reloadConfig(payload: String, force: Bool = true) async throws {
        struct ReloadPayload: Encodable {
            let path: String
            let payload: String
        }
        let body = try encoder.encode(ReloadPayload(path: "", payload: payload))
        let query = force ? "?force=true" : ""
        _ = try await request(method: "PUT", path: "/configs\(query)", body: body, timeoutSeconds: 20.0)
    }

    public func fetchProxies() async throws -> [String: ProxyItem] {
        let data = try await request(method: "GET", path: "/proxies")
        let response = try decode(ProxiesResponse.self, from: data)
        return response.proxies
    }

    public func selectProxy(group: String, proxy: String) async throws {
        let encodedGroup = Self.encodePathSegment(group)
        let body = try encoder.encode(["name": proxy])
        _ = try await request(method: "PUT", path: "/proxies/\(encodedGroup)", body: body)
    }

    public func measureDelay(proxy: String, testURL: String, timeoutMs: Int) async throws -> Int {
        let encodedProxy = Self.encodePathSegment(proxy)
        let encodedURL = Self.encodeQueryValue(testURL)
        let path = "/proxies/\(encodedProxy)/delay?url=\(encodedURL)&timeout=\(timeoutMs)"
        let timeoutSec = max(Double(timeoutMs) / 1000.0 + 3.0, 6.0)
        let data = try await request(method: "GET", path: path, timeoutSeconds: timeoutSec)
        let response = try decode(DelayResponse.self, from: data)
        return response.delay
    }

    public func fetchConnections() async throws -> ConnectionsSnapshot {
        let data = try await request(method: "GET", path: "/connections")
        return try decode(ConnectionsSnapshot.self, from: data)
    }

    public func closeConnection(id: String) async throws {
        let encoded = Self.encodePathSegment(id)
        _ = try await request(method: "DELETE", path: "/connections/\(encoded)")
    }

    public func closeAllConnections() async throws {
        _ = try await request(method: "DELETE", path: "/connections")
    }

    public func fetchRules() async throws -> [RuleItem] {
        let data = try await request(method: "GET", path: "/rules")
        let response = try decode(RulesResponse.self, from: data)
        return response.rules
    }

    public func flushFakeIP() async throws {
        _ = try await request(method: "POST", path: "/cache/fakeip/flush")
    }

    // MARK: - Streaming Endpoints

    public func trafficStream() -> AsyncThrowingStream<TrafficPayload, Error> {
        streamJSONLines(path: "/traffic", as: TrafficPayload.self)
    }

    public func memoryStream() -> AsyncThrowingStream<MemoryInfo, Error> {
        streamJSONLines(path: "/memory", as: MemoryInfo.self)
    }

    public func logStream(level: LogLevel) -> AsyncThrowingStream<RawLogPayload, Error> {
        streamJSONLines(path: "/logs?level=\(level.rawValue)", as: RawLogPayload.self)
    }

    // MARK: - Transport Dispatch

    private func request(
        method: String,
        path: String,
        body: Data? = nil,
        timeoutSeconds: Double = 8.0
    ) async throws -> Data {
        switch endpoint {
        case .unixSocket(let socketPath):
            let transport = UnixSocketHTTPTransport(socketPath: socketPath)
            if let tunnel {
                return try await tunnel.request(HelperMessage(action: .api, method: method, path: path,
                                                              body: body, timeout: timeoutSeconds))
            }
            let response = try await transport.send(
                method: method,
                path: path,
                body: body,
                timeoutSeconds: timeoutSeconds
            )
            guard (200..<300).contains(response.statusCode) else {
                let message = String(data: response.body, encoding: .utf8) ?? ""
                throw CoreClientError.httpError(statusCode: response.statusCode, message: message)
            }
            return response.body

        case .http(let host, let port, let secret):
            let formattedHost = Self.formatHTTPHost(host)
            guard let url = URL(string: "http://\(formattedHost):\(port)\(path)") else {
                throw CoreClientError.connectionFailed("Invalid URL: http://\(formattedHost):\(port)\(path)")
            }
            var req = URLRequest(url: url, timeoutInterval: timeoutSeconds)
            req.httpMethod = method
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if let secret, !secret.isEmpty {
                req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
            }
            if let body {
                req.httpBody = body
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let httpResp = resp as? HTTPURLResponse else {
                throw CoreClientError.invalidResponse("Non-HTTP response")
            }
            guard (200..<300).contains(httpResp.statusCode) else {
                let msg = String(data: data, encoding: .utf8) ?? ""
                throw CoreClientError.httpError(statusCode: httpResp.statusCode, message: msg)
            }
            return data
        }
    }

    private func streamJSONLines<T: Decodable & Sendable>(
        path: String,
        as type: T.Type
    ) -> AsyncThrowingStream<T, Error> {
        switch endpoint {
        case .unixSocket(let socketPath):
            let transport = UnixSocketHTTPTransport(socketPath: socketPath)
            let rawStream = tunnel?.stream(path) ?? transport.streamLines(path: path)
            return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(512)) { continuation in
                let task = Task {
                    let localDecoder = JSONDecoder()
                    do {
                        for try await lineData in rawStream {
                            if let item = try? localDecoder.decode(T.self, from: lineData) {
                                continuation.yield(item)
                            }
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in
                    task.cancel()
                }
            }

        case .http(let host, let port, let secret):
            let formattedHost = Self.formatHTTPHost(host)
            return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(512)) { continuation in
                let task = Task {
                    guard let url = URL(string: "http://\(formattedHost):\(port)\(path)") else {
                        continuation.finish(throwing: CoreClientError.connectionFailed("Invalid stream URL"))
                        return
                    }
                    var req = URLRequest(url: url)
                    req.timeoutInterval = .infinity
                    if let secret, !secret.isEmpty {
                        req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
                    }
                    do {
                        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                        guard let httpResp = resp as? HTTPURLResponse, (200..<300).contains(httpResp.statusCode) else {
                            throw CoreClientError.invalidResponse("Stream rejected")
                        }
                        let localDecoder = JSONDecoder()
                        for try await line in bytes.lines {
                            guard let data = line.data(using: .utf8), !data.isEmpty else { continue }
                            if let item = try? localDecoder.decode(T.self, from: data) {
                                continuation.yield(item)
                            }
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in
                    task.cancel()
                }
            }
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw CoreClientError.invalidResponse(error.localizedDescription)
        }
    }

    static func formatHTTPHost(_ rawHost: String) -> String {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.lowercased().hasPrefix("http://") {
            host = String(host.dropFirst(7))
        } else if host.lowercased().hasPrefix("https://") {
            host = String(host.dropFirst(8))
        }
        if let slash = host.firstIndex(of: "/") {
            host = String(host[..<slash])
        }
        if host.contains(":") && !host.hasPrefix("[") && !host.hasSuffix("]") {
            return "[\(host)]"
        }
        return host
    }

    static func encodePathSegment(_ segment: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%[]+&=")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }

    static func encodeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=?#%+ ")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}
