import Foundation
import Testing
@testable import VergeGlass

@Suite("Physical DNS for native TUN")
struct PhysicalDNSTests {
    @Test("Use service DNS rather than the global TUN DNS and bind IPv6 link-local addresses")
    func physicalSelection() {
        var records: [String: PhysicalDNS.Object] = [
            "State:/Network/Global/IPv4": ["PrimaryService": "vpn"],
            "State:/Network/Global/DNS": ["ServerAddresses": ["198.18.0.2"]],
            "Setup:/Network/Global/IPv4": ["ServiceOrder": ["vpn", "wifi", "ethernet"]],
            "State:/Network/Service/vpn/IPv4": ["InterfaceName": "utun4"],
            "State:/Network/Service/vpn/DNS": ["ServerAddresses": ["10.9.8.7"]],
            "State:/Network/Service/wifi/IPv4": ["InterfaceName": "en0"],
            "State:/Network/Service/wifi/DNS": ["ServerAddresses": ["198.18.0.2", "fdfe:dcba:9876::2",
                "10.0.0.1", "10.0.0.1", "fe80::1", "fe80::2%en1", "0.0.0.0", "::1", "127.0.0.1", "bad#en0"]],
            "State:/Network/Service/ethernet/IPv4": ["InterfaceName": "en7"],
            "State:/Network/Service/ethernet/DNS": ["ServerAddresses": ["172.16.0.1"]]
        ]
        #expect(PhysicalDNS.servers(in: records) == ["udp://10.0.0.1:53#en0", "udp://[fe80::1%25en0]:53#en0"])
        records["Setup:/Network/Service/wifi/DNS"] = ["ServerAddresses": ["10.1.0.2"]]
        #expect(PhysicalDNS.servers(in: records) == ["udp://10.1.0.2:53#en0"])
        records["State:/Network/Global/IPv4"] = ["PrimaryService": "ethernet"]
        #expect(PhysicalDNS.servers(in: records) == ["udp://172.16.0.1:53#en7"])
        #expect(PhysicalDNS.servers(in: [:]).isEmpty)
    }

    @Test("Runtime substitution retains fake-IP filters, custom DNS, route order and the original profile")
    func preserveProfile() throws {
        let normal = "https://example.org/dns-query"
        let rule = "DOMAIN-SUFFIX,example.org,DIRECT"
        let servers = ["udp://10.1.0.2:53#en0"]
        let source = try RuntimeConfig.json([
            "rules": [rule, "MATCH,REJECT"],
            "dns": [
                "fake-ip-filter": ["+.example.org"],
                "nameserver": [normal],
                "direct-nameserver": ["system"],
                "nameserver-policy": ["+.example.org": ["system"], "intranet": "system://", "keep": normal],
                "proxy-server-nameserver-policy": ["+.example.net": [normal, "dhcp://system", "system"]]
            ] as RuntimeConfig.Object
        ])
        let input = try RuntimeConfig.render(source, port: 17897, socket: "/tmp/demo.sock", tun: true)
        let bound = try PhysicalDNS.bind(input, servers: servers)
        #expect(bound.usesSystem)
        let validated = try RuntimeConfig.render(bound.data, port: 17897, socket: HelperPaths.socket, tun: true)
        let result = try RuntimeConfig.object(validated)
        let dns = try #require(result["dns"] as? RuntimeConfig.Object)
        let policy = try #require(dns["nameserver-policy"] as? RuntimeConfig.Object)
        #expect(result["rules"] as? [String] == [rule, "MATCH,REJECT"])
        #expect(policy["+.example.org"] as? [String] == servers)
        #expect(policy["intranet"] as? [String] == servers)
        #expect(policy["keep"] as? String == normal)
        #expect(dns["direct-nameserver"] as? [String] == servers)
        #expect(dns["nameserver"] as? [String] == [normal])
        #expect(dns["fake-ip-filter"] as? [String] == ["+.example.org"])
        let bootstrap = try #require(dns["proxy-server-nameserver-policy"] as? [String: [String]])
        #expect(bootstrap["+.example.net"] == [normal] + servers)
        #expect(try PhysicalDNS.bind(bound.data, servers: servers).usesSystem == false)
        #expect(try PhysicalDNS.bind(input, servers: []).data == input)
        let original = try #require(try RuntimeConfig.object(source)["dns"] as? RuntimeConfig.Object)
        #expect(original["direct-nameserver"] as? [String] == ["system"])
    }

    @Test("Only refresh after a stable DNS change and do not restart when a link briefly goes away")
    func rebinding() {
        var state = ResolverBinding(["a", "b"])
        let checks = [["b", "a"], ["c"], [], ["c"], ["c"]].map { state.needsRefresh($0) }
        #expect(checks == [false, false, false, false, true])
        var cold = ResolverBinding([])
        let restored = [["c"], ["c"]].map { cold.needsRefresh($0) }
        #expect(restored == [false, true])
    }
}
