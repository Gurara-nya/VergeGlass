import Darwin
import Foundation
import SystemConfiguration

/// A native TUN resolver becomes the default in /etc/resolv.conf. Use the DNS of
/// the active network service instead, never the global or supplemental DNS key.
enum PhysicalDNS {
    typealias Object = [String: Any]

    static func current() -> [String] {
        let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6",
                    "Setup:/Network/Global/IPv4", "Setup:/Network/Global/IPv6"]
        let patterns = ["State:/Network/Service/[^/]+/(IPv4|IPv6|DNS)",
                        "Setup:/Network/Service/[^/]+/(Interface|DNS)"]
        guard let snapshot = SCDynamicStoreCopyMultiple(nil, keys as CFArray, patterns as CFArray)
                as? [String: Object] else { return [] }
        return servers(in: snapshot)
    }

    static func servers(in snapshot: [String: Object]) -> [String] {
        var services: [String] = []
        for family in ["IPv4", "IPv6"] {
            if let service = snapshot["State:/Network/Global/\(family)"]?["PrimaryService"] as? String {
                services.append(service)
            }
        }
        for family in ["IPv4", "IPv6"] {
            services += snapshot["Setup:/Network/Global/\(family)"]?["ServiceOrder"] as? [String] ?? []
        }
        var visited = Set<String>()
        for service in services where visited.insert(service).inserted {
            let state = "State:/Network/Service/\(service)/"
            let setup = "Setup:/Network/Service/\(service)/"
            let v4 = snapshot[state + "IPv4"]?["InterfaceName"] as? String
            let v6 = snapshot[state + "IPv6"]?["InterfaceName"] as? String
            guard let device = v4 ?? v6,
                  device.hasPrefix("en") || device.hasPrefix("bridge"),
                  device.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }) else { continue }
            if let physical = snapshot[setup + "Interface"]?["DeviceName"] as? String, physical != device {
                continue
            }
            // A manually configured server takes precedence over DHCP for this service.
            for key in [setup + "DNS", state + "DNS"] {
                guard let addresses = snapshot[key]?["ServerAddresses"] as? [String] else { continue }
                var result: [String] = []
                for address in addresses {
                    guard let server = endpoint(address, device: device), !result.contains(server) else { continue }
                    result.append(server)
                }
                if !result.isEmpty { return result }
            }
        }
        return []
    }

    private static func endpoint(_ address: String, device: String) -> String? {
        var ip4 = in_addr()
        guard !address.contains("\0") else { return nil }
        if inet_pton(AF_INET, address, &ip4) == 1 {
            let ip = UInt32(bigEndian: ip4.s_addr)
            // Exclude unspecified, loopback, fake IPs (198.18.0.0/15), and multicast.
            guard ip >> 24 != 0, ip >> 24 != 127, (ip & 0xfffe0000) != 0xc6120000,
                  ip >> 24 < 224 else { return nil }
            return "udp://\(address):53#\(device)"
        }
        let components = address.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        guard let literal = components.first, components.count == 1 || components[1] == device else { return nil }
        var ip6 = in6_addr()
        guard inet_pton(AF_INET6, String(literal), &ip6) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: ip6) { Array($0) }
        guard !bytes.prefix(12).allSatisfy({ $0 == 0 }), bytes[0] != 0xff,
              !bytes.starts(with: [0xfd, 0xfe, 0xdc, 0xba, 0x98, 0x76]),
              !bytes.starts(with: Array(repeating: UInt8(0), count: 10) + [0xff, 0xff]) else { return nil }
        let local = bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80
        let zone = local ? "%25" + device : ""
        return "udp://[\(literal)\(zone)]:53#\(device)"
    }

    /// Only substitutions in the ephemeral TUN payload. Keep the original source
    /// intact for re-rendering on the next network and for compatibility mode.
    static func bind(_ data: Data, servers: [String]) throws -> (data: Data, usesSystem: Bool) {
        var config = try RuntimeConfig.object(data)
        guard var dns = config["dns"] as? Object else { return (data, false) }
        var usesSystem = false
        func expand(_ value: Any) -> Any {
            let items: [String]
            if let s = value as? String { items = [s] }
            else if let array = value as? [String] { items = array }
            else { return value }
            var changed = false
            var result: [String] = []
            for item in items {
                switch item.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "system", "system://", "dhcp://system":
                    usesSystem = true
                    changed = true
                    result.append(contentsOf: servers)
                default:
                    result.append(item)
                }
            }
            guard changed, !servers.isEmpty else { return value }
            var seen = Set<String>()
            return result.filter { seen.insert($0).inserted }
        }
        for key in ["nameserver", "direct-nameserver", "proxy-server-nameserver", "fallback", "default-nameserver"] {
            if let value = dns[key] { dns[key] = expand(value) }
        }
        for key in ["nameserver-policy", "proxy-server-nameserver-policy"] {
            if let policy = dns[key] as? Object { dns[key] = policy.mapValues(expand) }
        }
        guard usesSystem, !servers.isEmpty else { return (data, usesSystem) }
        config["dns"] = dns
        return (try RuntimeConfig.json(config), true)
    }
}

/// Ignore short DHCP transitions and DNS order changes. The health loop checks
/// again after wake and after switching networks; a stable change is applied once.
struct ResolverBinding {
    let original: [String]
    private var pending: Set<String>?

    init(_ original: [String]) { self.original = original }

    mutating func needsRefresh(_ current: [String]) -> Bool {
        let set = Set(current)
        guard !set.isEmpty, set != Set(original) else {
            pending = nil
            return false
        }
        if pending == set { return true }
        pending = set
        return false
    }
}
