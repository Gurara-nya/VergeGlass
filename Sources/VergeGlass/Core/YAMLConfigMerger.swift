import Foundation

public enum YAMLConfigError: LocalizedError, Sendable {
    case emptyContent
    case likelyHTMLPage
    case likelyBase64Subscription
    case missingProxySections

    public var errorDescription: String? {
        switch self {
        case .emptyContent:
            return "订阅内容为空。"
        case .likelyHTMLPage:
            return "订阅链接返回了 HTML 网页（可能链接已失效或触发了防爬验证），而非 Clash YAML 配置。"
        case .likelyBase64Subscription:
            return "该链接返回的是 Base64 节点列表而非 Clash YAML 配置，请使用 Clash 专用订阅地址。"
        case .missingProxySections:
            return "未检测到有效的 Clash 配置段（proxies / proxy-groups / proxy-providers）。"
        }
    }
}

/// Lossless top-level YAML section splitter & merger.
/// Keeps every proxy entry, quote, Unicode name, and YAML anchor (`&`/`*`) byte-for-byte intact
/// while injecting live Mihomo runtime settings (`mixed-port`, `tun`, `dns`, `mode`, `external-controller-unix`).
public struct YAMLConfigMerger: Sendable {
    public struct TopLevelBlock: Equatable, Sendable {
        public let key: String
        public let rawText: String
    }

    private static let runtimeManagedKeys: Set<String> = [
        "mode",
        "port",
        "socks-port",
        "redir-port",
        "tproxy-port",
        "mixed-port",
        "allow-lan",
        "bind-address",
        "log-level",
        "ipv6",
        "unified-delay",
        "find-process-mode",
        "external-controller",
        "external-controller-unix",
        "external-controller-cors",
        "secret",
        "profile",
        "tun"
    ]

    public init() {}

    /// Validates that downloaded text is genuinely a Clash/Mihomo YAML config.
    public static func validateClashYAML(_ raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw YAMLConfigError.emptyContent
        }
        let lowerPrefix = String(trimmed.prefix(256)).lowercased()
        if lowerPrefix.contains("<!doctype html") || lowerPrefix.contains("<html") || lowerPrefix.contains("<head>") {
            throw YAMLConfigError.likelyHTMLPage
        }

        let blocks = splitTopLevelBlocks(trimmed)
        let keys = Set(blocks.map(\.key))
        let hasValidSection = keys.contains("proxies")
            || keys.contains("proxy-groups")
            || keys.contains("proxy-providers")
            || keys.contains("rules")

        if !hasValidSection {
            // Heuristic: pure Base64 subscription without YAML colons
            let firstLine = trimmed.components(separatedBy: .newlines).first ?? ""
            if firstLine.count > 40 && !firstLine.contains(":") && !firstLine.contains(" ") {
                throw YAMLConfigError.likelyBase64Subscription
            }
            throw YAMLConfigError.missingProxySections
        }
    }

    /// Splits a YAML string into ordered top-level key blocks without altering inner indentation or anchors.
    public static func splitTopLevelBlocks(_ yaml: String) -> [TopLevelBlock] {
        let normalized = yaml
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let lines = normalized.components(separatedBy: "\n")
        var blocks: [TopLevelBlock] = []
        var currentKey: String?
        var currentLines: [String] = []

        func flush() {
            if let key = currentKey {
                // Trim trailing blank lines for clean reassembly
                while currentLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    currentLines.removeLast()
                }
                blocks.append(TopLevelBlock(key: key, rawText: currentLines.joined(separator: "\n")))
            }
            currentKey = nil
            currentLines.removeAll(keepingCapacity: true)
        }

        for line in lines {
            if let key = matchTopLevelKey(line) {
                flush()
                currentKey = key
                currentLines = [line]
            } else if currentKey != nil {
                if line == "..." {
                    flush()
                } else {
                    currentLines.append(line)
                }
            }
        }
        flush()
        return blocks
    }

    /// Counts proxy entries inside a Clash YAML file quickly without full parsing.
    public static func countProxies(in yaml: String) -> Int {
        let blocks = splitTopLevelBlocks(yaml)
        guard let proxiesBlock = blocks.first(where: { $0.key == "proxies" }) else {
            return 0
        }
        var count = 0
        for line in proxiesBlock.rawText.components(separatedBy: "\n").dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- ") || trimmed == "-" {
                // Only count list items directly under proxies (not nested lists like alpn/nameserver)
                let leadingSpaces = line.prefix(while: { $0 == " " }).count
                if leadingSpaces <= 2 {
                    count += 1
                }
            }
        }
        return count
    }

    /// Merges a profile YAML with Clash Verge's runtime base YAML and current live Mihomo config.
    public static func merge(
        profileYAML: String,
        runtimeBaseYAML: String?,
        liveConfig: CoreConfig?,
        socketPath: String
    ) -> String {
        let baseBlocks = runtimeBaseYAML.map { splitTopLevelBlocks($0) } ?? []
        let baseMap = Dictionary(baseBlocks.map { ($0.key, $0.rawText) }, uniquingKeysWith: { _, new in new })

        let profileBlocks = splitTopLevelBlocks(profileYAML)
        let profileKeys = Set(profileBlocks.map(\.key))

        var outputSections: [String] = ["# Merged Runtime Config by VergeGlass"]

        // 1. Essential live runtime scalars
        let mode = liveConfig?.proxyMode.rawValue ?? "rule"
        let mixedPort = liveConfig?.mixedPort ?? 7897
        let allowLan = liveConfig?.allowLan ?? false
        let ipv6 = liveConfig?.ipv6 ?? false
        let logLevel = liveConfig?.logLevel ?? "info"

        outputSections.append("mode: \(mode)")
        outputSections.append("mixed-port: \(mixedPort)")
        outputSections.append("allow-lan: \(allowLan ? "true" : "false")")
        outputSections.append("log-level: \(logLevel)")
        outputSections.append("ipv6: \(ipv6 ? "true" : "false")")
        outputSections.append("unified-delay: true")
        outputSections.append("find-process-mode: always")
        outputSections.append("external-controller-unix: \(socketPath)")

        if let extCtl = baseMap["external-controller"] {
            outputSections.append(extCtl)
        }
        if let secret = baseMap["secret"] {
            outputSections.append(secret)
        }
        if let cors = baseMap["external-controller-cors"] {
            outputSections.append(cors)
        }
        if let profilePersistence = baseMap["profile"] {
            outputSections.append(profilePersistence)
        } else {
            outputSections.append("profile:\n  store-selected: true\n  store-fake-ip: true")
        }

        // 2. TUN block synchronized with live TUN state
        let tunEnabled = liveConfig?.tun?.enable ?? false
        let tunStack = liveConfig?.tun?.stack?.lowercased() ?? "mips"
        let tunBlock = """
        tun:
          enable: \(tunEnabled ? "true" : "false")
          stack: \(tunStack)
          auto-route: \(liveConfig?.tun?.autoRoute == false ? "false" : "true")
          auto-detect-interface: \(liveConfig?.tun?.autoDetectInterface == false ? "false" : "true")
          dns-hijack:
            - any:53
        """
        outputSections.append(tunBlock)

        // 3. DNS block: preserve Clash Verge's TUN-compatible DNS block when present (or fallback)
        if let baseDNS = baseMap["dns"], (tunEnabled || !profileKeys.contains("dns")) {
            outputSections.append(baseDNS)
        } else if !profileKeys.contains("dns") {
            outputSections.append(Self.defaultSafeDNSBlock)
        }

        // 4. All profile sections in original order (preserving YAML anchors, proxies, groups, rules, etc.)
        let skipProfileDNS = (baseMap["dns"] != nil) && tunEnabled
        for block in profileBlocks {
            if runtimeManagedKeys.contains(block.key) {
                continue
            }
            if block.key == "dns" && skipProfileDNS {
                continue
            }
            outputSections.append(block.rawText)
        }

        return outputSections.joined(separator: "\n") + "\n"
    }

    private static func matchTopLevelKey(_ line: String) -> String? {
        guard !line.isEmpty else { return nil }
        guard let first = line.first, first != " ", first != "\t", first != "#", first != "-" else {
            return nil
        }
        if line == "---" || line == "..." { return nil }
        guard let colonIdx = line.firstIndex(of: ":") else { return nil }
        let keyPart = String(line[..<colonIdx])
        // Valid YAML simple top-level key (no spaces or quotes)
        guard !keyPart.isEmpty,
              keyPart.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }) else {
            return nil
        }
        let afterColon = line.index(after: colonIdx)
        if afterColon < line.endIndex {
            let nextChar = line[afterColon]
            guard nextChar == " " || nextChar == "\t" || nextChar == "\r" else {
                return nil
            }
        }
        return keyPart
    }

    private static let defaultSafeDNSBlock = """
    dns:
      enable: true
      listen: 0.0.0.0:1053
      ipv6: false
      enhanced-mode: fake-ip
      fake-ip-range: 198.18.0.1/16
      fake-ip-filter:
        - '*.lan'
        - '*.local'
        - localhost.ptlogin2.qq.com
      default-nameserver:
        - 223.5.5.5
        - 119.29.29.29
      nameserver:
        - https://dns.alidns.com/dns-query
        - https://doh.pub/dns-query
    """
}
