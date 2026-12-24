import Foundation
import SystemConfiguration

public struct SystemProxyStatus: Equatable, Sendable {
    public let httpEnabled: Bool
    public let httpsEnabled: Bool
    public let socksEnabled: Bool
    public let host: String?
    public let port: Int?
    public let primaryServiceName: String?

    public var isEnabled: Bool {
        httpEnabled || httpsEnabled || socksEnabled
    }

    public static let disabled = SystemProxyStatus(
        httpEnabled: false,
        httpsEnabled: false,
        socksEnabled: false,
        host: nil,
        port: nil,
        primaryServiceName: nil
    )
}

public enum SystemProxyError: LocalizedError, Sendable {
    case noActiveNetworkService
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noActiveNetworkService:
            return "未检测到可用的 macOS 网络服务（如 Wi-Fi 或以太网）。"
        case .commandFailed(let message):
            return "设置系统代理失败：\(message)"
        }
    }
}

/// Native macOS System Proxy reader (via SystemConfiguration SCDynamicStore, zero subprocesses)
/// and writer (via macOS `networksetup` targeting active primary hardware services).
public struct SystemProxyController: Sendable {
    public static let defaultBypassDomains: [String] = [
        "127.0.0.1",
        "localhost",
        "*.local",
        "169.254.0.0/16",
        "10.0.0.0/8",
        "172.16.0.0/12",
        "192.168.0.0/16",
        "100.64.0.0/10",
        "198.18.0.0/16",
        "::1",
        "fc00::/7",
        "fe80::/10"
    ]

    private static let storeLock = NSLock()
    private static nonisolated(unsafe) let sharedDynamicStore: SCDynamicStore? = SCDynamicStoreCreate(
        nil,
        "VergeGlass" as CFString,
        nil,
        nil
    )

    public init() {}

    /// Fast, zero-subprocess snapshot of live macOS proxy configuration.
    public func readStatus() -> SystemProxyStatus {
        guard let dict = SCDynamicStoreCopyProxies(nil) as? [String: Any] else {
            return .disabled
        }

        let httpEnabled = (dict[kSCPropNetProxiesHTTPEnable as String] as? Int ?? 0) != 0
        let httpsEnabled = (dict[kSCPropNetProxiesHTTPSEnable as String] as? Int ?? 0) != 0
        let socksEnabled = (dict[kSCPropNetProxiesSOCKSEnable as String] as? Int ?? 0) != 0

        let host = (dict[kSCPropNetProxiesHTTPProxy as String] as? String)
            ?? (dict[kSCPropNetProxiesHTTPSProxy as String] as? String)
            ?? (dict[kSCPropNetProxiesSOCKSProxy as String] as? String)

        let port = (dict[kSCPropNetProxiesHTTPPort as String] as? Int)
            ?? (dict[kSCPropNetProxiesHTTPSPort as String] as? Int)
            ?? (dict[kSCPropNetProxiesSOCKSPort as String] as? Int)

        let primaryService = resolvePrimaryServiceNameFast()

        return SystemProxyStatus(
            httpEnabled: httpEnabled,
            httpsEnabled: httpsEnabled,
            socksEnabled: socksEnabled,
            host: host,
            port: port,
            primaryServiceName: primaryService
        )
    }

    /// Off-main-thread snapshot so periodic health checks never stall UI rendering on configd IPC.
    public func readStatusAsync() async -> SystemProxyStatus {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: readStatus())
            }
        }
    }

    public func setEnabled(_ enabled: Bool, host: String = "127.0.0.1", port: Int) async throws -> SystemProxyStatus {
        let services = try await targetNetworkServices()
        guard !services.isEmpty else {
            throw SystemProxyError.noActiveNetworkService
        }

        for service in services {
            if enabled {
                try await runNetworkSetup(["-setwebproxy", service, host, "\(port)"])
                try await runNetworkSetup(["-setsecurewebproxy", service, host, "\(port)"])
                try await runNetworkSetup(["-setsocksfirewallproxy", service, host, "\(port)"])
                try await runNetworkSetup(["-setwebproxystate", service, "on"])
                try await runNetworkSetup(["-setsecurewebproxystate", service, "on"])
                try await runNetworkSetup(["-setsocksfirewallproxystate", service, "on"])
                _ = try? await runNetworkSetup(["-setproxybypassdomains", service] + Self.defaultBypassDomains)
            } else {
                try await runNetworkSetup(["-setwebproxystate", service, "off"])
                try await runNetworkSetup(["-setsecurewebproxystate", service, "off"])
                try await runNetworkSetup(["-setsocksfirewallproxystate", service, "off"])
            }
        }

        // Wait briefly for SystemConfiguration dynamic store to reflect the update
        try? await Task.sleep(for: .milliseconds(120))
        return readStatus()
    }

    // MARK: - Active Network Service Resolution

    private func resolvePrimaryInterfaceName() -> String? {
        Self.storeLock.withLock {
            guard let store = Self.sharedDynamicStore,
                  let ipv4 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] else {
                return nil
            }
            return ipv4["PrimaryInterface"] as? String
        }
    }

    private func resolvePrimaryServiceNameFast() -> String? {
        Self.storeLock.withLock {
            guard let store = Self.sharedDynamicStore,
                  let ipv4 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
                  let serviceID = ipv4["PrimaryService"] as? String,
                  let setup = SCDynamicStoreCopyValue(store, "Setup:/Network/Service/\(serviceID)" as CFString) as? [String: Any] else {
                return nil
            }
            return setup["UserDefinedName"] as? String
        }
    }

    private func targetNetworkServices() async throws -> [String] {
        if let fastPrimary = resolvePrimaryServiceNameFast(), !fastPrimary.isEmpty {
            return [fastPrimary]
        }

        let output = try await runNetworkSetup(["-listnetworkserviceorder"])
        let primaryDev = resolvePrimaryInterfaceName()

        var matchedPrimary: String?
        var activeCandidates: [String] = []

        let lines = output.components(separatedBy: .newlines)
        var currentService: String?
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("("), let closeIdx = trimmed.firstIndex(of: ")") {
                let after = trimmed[trimmed.index(after: closeIdx)...].trimmingCharacters(in: .whitespaces)
                if !after.hasPrefix("*") && !after.hasPrefix("Hardware Port:") && !after.isEmpty {
                    currentService = after
                } else {
                    currentService = nil
                }
            } else if trimmed.hasPrefix("(Hardware Port:"), let svc = currentService {
                if let devRange = trimmed.range(of: "Device: ") {
                    let dev = trimmed[devRange.upperBound...]
                        .trimmingCharacters(in: CharacterSet(charactersIn: ") "))
                    if let primaryDev, dev == primaryDev {
                        matchedPrimary = svc
                    }
                    let lower = svc.lowercased()
                    if lower.contains("wi-fi") || lower.contains("ethernet") || lower.contains("lan") || dev.hasPrefix("en") {
                        activeCandidates.append(svc)
                    }
                }
            }
        }

        if let matchedPrimary {
            return [matchedPrimary]
        }
        if !activeCandidates.isEmpty {
            return activeCandidates
        }

        // Last fallback: list all enabled services excluding Thunderbolt Bridge
        let allOut = try await runNetworkSetup(["-listallnetworkservices"])
        let all = allOut.components(separatedBy: .newlines)
            .dropFirst()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("*") && !$0.localizedCaseInsensitiveContains("Thunderbolt Bridge") }
        return all
    }

    @discardableResult
    private func runNetworkSetup(_ arguments: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
                process.arguments = arguments

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                    process.waitUntilExit()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let outStr = String(data: outData, encoding: .utf8) ?? ""
                    let errStr = String(data: errData, encoding: .utf8) ?? ""

                    if process.terminationStatus == 0 {
                        continuation.resume(returning: outStr)
                    } else {
                        let msg = (errStr.isEmpty ? outStr : errStr).trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(throwing: SystemProxyError.commandFailed(msg.isEmpty ? "exit \(process.terminationStatus)" : msg))
                    }
                } catch {
                    continuation.resume(throwing: SystemProxyError.commandFailed(error.localizedDescription))
                }
            }
        }
    }
}
