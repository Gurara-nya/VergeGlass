import Foundation

struct RuntimeFailure: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// JSON is a YAML subset. Rebuild the runtime from typed values so a second YAML
/// document, anchor or duplicate controller key cannot override a managed setting.
enum RuntimeConfig {
    typealias Object = [String: Any]
    static let topLevel: Set<String> = [
        "proxies", "proxy-groups", "proxy-providers", "rule-providers", "rules", "sub-rules",
        "hosts", "dns", "tun", "sniffer", "mode", "mixed-port", "allow-lan", "log-level",
        "ipv6", "find-process-mode", "unified-delay", "tcp-concurrent", "profile",
        "geodata-mode", "geodata-loader", "geo-auto-update", "geo-update-interval",
        "global-client-fingerprint", "global-ua", "keep-alive-interval", "keep-alive-idle",
        "disable-keep-alive", "authentication", "skip-auth-prefixes", "lan-allowed-ips",
        "lan-disallowed-ips", "dns-hijack", "proxy-server-nameserver", "routing-mark"
    ]

    static func json(_ object: Object) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else {
            throw RuntimeFailure("配置含不兼容的 YAML 值，原文件已保留。")
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func object(_ data: Data) throws -> Object {
        guard data.count <= 24 * 1024 * 1024,
              let value = try JSONSerialization.jsonObject(with: data) as? Object else {
            throw RuntimeFailure("内核运行配置无效或超过 24 MB。")
        }
        return value
    }

    static func render(_ source: Data, port: Int, socket: String, tun enabled: Bool) throws -> Data {
        guard (1024...65535).contains(port), socket.utf8.count < 104 else {
            throw RuntimeFailure("内核端口或本地通信路径无效。")
        }
        var cfg = try object(source).filter { topLevel.contains($0.key) }
        cfg["mixed-port"] = port
        cfg["mode"] = cfg["mode"] ?? "rule"
        cfg["log-level"] = cfg["log-level"] ?? "info"
        cfg["find-process-mode"] = "always"
        cfg["external-controller-unix"] = socket
        cfg["allow-lan"] = cfg["allow-lan"] as? Bool ?? false
        cfg["profile"] = ["store-selected": true, "store-fake-ip": true]
        cfg["unified-delay"] = cfg["unified-delay"] ?? true
        var dns = cfg["dns"] as? Object ?? [:]
        dns.removeValue(forKey: "listen")
        dns["enable"] = true
        dns["enhanced-mode"] = dns["enhanced-mode"] ?? "fake-ip"
        dns["fake-ip-range"] = dns["fake-ip-range"] ?? "198.18.0.1/16"
        dns["ipv6"] = dns["ipv6"] ?? cfg["ipv6"] as? Bool ?? false
        if (dns["nameserver"] as? [String] ?? []).isEmpty {
            dns["nameserver"] = ["https://dns.alidns.com/dns-query", "https://doh.pub/dns-query"]
        }
        cfg["dns"] = dns
        if enabled && cfg["sniffer"] == nil {
            cfg["sniffer"] = [
                "enable": true,
                "parse-pure-ip": true,
                "override-destination": false,
                "sniff": [
                    "TLS": ["ports": [443, 8443]],
                    "HTTP": ["ports": [80, 8080]]
                ],
                "skip-domain": ["Mijia Cloud", "+.push.apple.com"]
            ] as Object
        }
        let old = cfg["tun"] as? Object ?? [:]
        let allowed = ["route-exclude-address", "inet4-route-exclude-address", "inet6-route-exclude-address",
                       "exclude-interface", "udp-timeout", "strict-route", "endpoint-independent-nat"]
        var tun = old.filter { allowed.contains($0.key) }
        let stack = (old["stack"] as? String)?.lowercased() ?? "mips"
        tun["enable"] = enabled
        tun["stack"] = ["mips", "mixed", "system", "gvisor"].contains(stack) ? stack : "mips"
        tun["mtu"] = min(9000, max(1280, old["mtu"] as? Int ?? 1500))
        tun["auto-route"] = true
        tun["auto-detect-interface"] = true
        tun["dns-mode"] = "native"
        tun["dns-hijack"] = ["any:53", "tcp://any:53"]
        cfg["tun"] = tun
        if enabled {
            // This runs again on the privileged side. A subscription may never define
            // a process, a controller, an arbitrary file destination or an extra listener.
            try checkPaths(cfg)
            for kind in ["proxy-providers", "rule-providers"] {
                guard var providers = cfg[kind] as? [String: Object] else { continue }
                for (i, key) in providers.keys.sorted().enumerated() {
                    var item = providers[key]!
                    let type = (item["type"] as? String ?? "").lowercased()
                    guard type == "http" || type == "inline" else {
                        throw RuntimeFailure("TUN 仅接受 HTTP 或内联规则与节点提供器，请先将本地文件合并进配置。")
                    }
                    if type == "http" { item["path"] = "./\(kind)/\(i).cache" }
                    providers[key] = item
                }
                cfg[kind] = providers
            }
        }
        return try json(cfg)
    }

    private static func checkPaths(_ value: Any, depth: Int = 0) throws {
        guard depth < 64 else { throw RuntimeFailure("配置嵌套过深。") }
        if let object = value as? Object {
            for (field, item) in object {
                let key = field.lowercased()
                if ["private-key-path", "certificate-path", "ca-file", "private-key-file",
                    "client-certificate", "client-key", "external-ui", "post-up", "post-down"].contains(key) {
                    throw RuntimeFailure("TUN 不允许配置指定本地证书文件或外部脚本。")
                }
                if ["certificate", "private-key"].contains(key), let text = item as? String,
                   text.contains("/") && (text.hasPrefix("/") || text.hasPrefix(".") || text.hasPrefix("~")) {
                    throw RuntimeFailure("TUN 不允许引用外部密钥文件。")
                }
                try checkPaths(item, depth: depth + 1)
            }
        } else if let array = value as? [Any] {
            for item in array { try checkPaths(item, depth: depth + 1) }
        }
    }
}
