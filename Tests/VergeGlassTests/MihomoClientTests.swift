import Foundation
import Testing
@testable import VergeGlass

@Suite("VergeGlass Core, Proxy & Subscription Tests")
struct MihomoClientTests {

    @Test("Chunked transfer decoder handles split chunks and extensions")
    func testChunkedStreamDecoder() throws {
        var decoder = ChunkedStreamDecoder()
        let wire = Data("4;ext=1\r\n{\"a\"\r\n5\r\n:123}\r\n0\r\n\r\n".utf8)

        var collected = Data()
        var finished = false
        for byte in wire {
            let (out, isDone) = try decoder.feed(Data([byte]))
            collected.append(out)
            if isDone { finished = true }
        }

        #expect(finished)
        #expect(String(data: collected, encoding: .utf8) == "{\"a\":123}")
    }

    @Test("Path segment encoding escapes emoji, Chinese, spaces, and slashes")
    func testPathEncoding() {
        let encoded = MihomoClient.encodePathSegment("🚀 节点/选择 [HK]+1")
        #expect(!encoded.contains("/"))
        #expect(!encoded.contains(" "))
        #expect(!encoded.contains("["))
        #expect(!encoded.contains("+"))
    }

    @Test("HTTP controller host formatter strips schemes and brackets bare IPv6")
    func testHTTPHostFormatting() {
        #expect(MihomoClient.formatHTTPHost("http://127.0.0.1/") == "127.0.0.1")
        #expect(MihomoClient.formatHTTPHost("https://localhost/api") == "localhost")
        #expect(MihomoClient.formatHTTPHost("::1") == "[::1]")
        #expect(MihomoClient.formatHTTPHost("[::1]") == "[::1]")
    }

    @Test("RulesResponse assigns sequential indices and distinct integer IDs when index is omitted")
    func testRulesSequentialIndices() throws {
        let json = """
        {
          "rules": [
            {"type": "DomainSuffix", "payload": "google.com", "proxy": "Proxy"},
            {"type": "DomainSuffix", "payload": "google.com", "proxy": "Proxy"},
            {"type": "Match", "payload": "", "proxy": "DIRECT"}
          ]
        }
        """
        let decoded = try JSONDecoder().decode(RulesResponse.self, from: Data(json.utf8))
        #expect(decoded.rules.count == 3)
        #expect(decoded.rules.map(\.id) == [0, 1, 2])
        #expect(decoded.rules.map(\.index) == [0, 1, 2])
    }

    @Test("ProfileManager safely quotes special YAML names so Yams standalone loader never fails")
    func testProfileSpecialYAMLNamesRoundTrip() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vergeglass-yamlquote-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir.appendingPathComponent("profiles"), withIntermediateDirectories: true)

        try """
        current: R1
        items:
        - uid: R1
          type: remote
          name: Demo
          file: R1.yaml
          url: https://example.com/sub
          updated: 1700000001
          option:
            update_interval: 60
            allow_auto_update: true
        """.write(to: tmpDir.appendingPathComponent("profiles.yaml"), atomically: true, encoding: .utf8)
        try "proxies:\n  - name: HK-01\n    type: ss\nrules:\n  - MATCH,DIRECT\n"
            .write(to: tmpDir.appendingPathComponent("profiles/R1.yaml"), atomically: true, encoding: .utf8)

        let manager = ProfileManager(baseDirectory: tmpDir)
        let trickyName = "[主力] 香港 \"高速\" *备用 #1:"
        _ = try await manager.editProfile(
            uid: "R1",
            name: trickyName,
            url: "https://example.com/sub?token=1#frag",
            updateIntervalMinutes: 60,
            allowAutoUpdate: true,
            useProxyForUpdate: false
        )

        let reloaded = await manager.loadProfiles()
        #expect(reloaded.profiles.first?.name == trickyName)
        #expect(reloaded.profiles.first?.url == "https://example.com/sub?token=1#frag")

        // Ensure strict Yams parser in standaloneProfile reads profiles.yaml cleanly
        let standaloneData = try await manager.standaloneProfile(uid: "R1", current: nil)
        #expect(!standaloneData.isEmpty)
    }

    @Test("Byte formatters produce clean human-readable output")
    func testByteFormatters() {
        #expect(ByteFormat.speed(0) == "0 B/s")
        #expect(ByteFormat.speed(1536) == "1.5 KB/s")
        #expect(ByteFormat.speed(2 * 1024 * 1024) == "2.00 MB/s")
        #expect(ByteFormat.bytes(1024 * 1024 * 1024) == "1.00 GB")
    }

    @Test("Subscription-Userinfo header parser extracts usage and expiration")
    func testSubscriptionUserInfoParsing() {
        let header = "upload=1073741824; download=2147483648; total=10737418240; expire=1900000000"
        let info = SubscriptionUserInfo.parse(header: header)
        #expect(info != nil)
        #expect(info?.upload == 1_073_741_824)
        #expect(info?.download == 2_147_483_648)
        #expect(info?.used == 3_221_225_472)
        #expect(info?.total == 10_737_418_240)
        #expect(abs((info?.usageFraction ?? 0) - 0.3) < 0.001)
    }

    @Test("YAMLConfigMerger validates Clash YAML and preserves anchors and runtime settings")
    func testYAMLConfigMerger() throws {
        // Reject HTML
        #expect(throws: YAMLConfigError.self) {
            try YAMLConfigMerger.validateClashYAML("<!DOCTYPE html><html><body>Cloudflare</body></html>")
        }

        let profileYAML = """
        port: 9999
        x-common: &common
          udp: true
        proxies:
          - name: "🇭🇰 HK-01"
            type: vless
            <<: *common
          - name: "🇯🇵 JP-01"
            type: trojan
            <<: *common
        proxy-groups:
          - name: Proxy
            type: select
            proxies:
              - 🇭🇰 HK-01
              - 🇯🇵 JP-01
        rules:
          - MATCH,Proxy
        """

        try YAMLConfigMerger.validateClashYAML(profileYAML)
        #expect(YAMLConfigMerger.countProxies(in: profileYAML) == 2)

        let baseYAML = """
        dns:
          enable: true
          enhanced-mode: fake-ip
        profile:
          store-selected: true
        """
        let liveCfg = CoreConfig(
            port: 0,
            socksPort: 0,
            mixedPort: 7897,
            allowLan: false,
            mode: "rule",
            logLevel: "info",
            ipv6: false,
            sniffing: true,
            tcpConcurrent: true,
            tun: TunConfig(enable: true, device: "utun5", stack: "Mips", autoRoute: true, autoDetectInterface: true, mtu: 1500)
        )

        let merged = YAMLConfigMerger.merge(
            profileYAML: profileYAML,
            runtimeBaseYAML: baseYAML,
            liveConfig: liveCfg,
            socketPath: "/var/run/clash-verge-service/users/502/verge-mihomo.sock"
        )

        #expect(merged.contains("mixed-port: 7897"))
        #expect(merged.contains("enable: true"))
        #expect(merged.contains("external-controller-unix: /var/run/clash-verge-service/users/502/verge-mihomo.sock"))
        #expect(merged.contains("x-common: &common"))
        #expect(merged.contains("🇭🇰 HK-01"))
        #expect(!merged.contains("port: 9999"))
        #expect(merged.contains("enhanced-mode: fake-ip"))
    }

    @Test("ProfileManager preserves non-profile Clash Verge enhancement items across edits")
    func testProfileManagerBlockPreservation() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vergeglass-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir.appendingPathComponent("profiles"), withIntermediateDirectories: true)

        let sampleProfilesYAML = """
        # Profiles Config for Clash Verge

        current: R12345678901
        items:
        - uid: Merge
          type: merge
          name: null
          file: Merge.yaml
          updated: 1700000000
        - uid: R12345678901
          type: remote
          name: Test Airport
          file: R12345678901.yaml
          url: https://example.com/sub
          selected:
          - name: GLOBAL
            now: HK-01
          extra:
            upload: 100
            download: 200
            total: 1000
            expire: 1900000000
          updated: 1700000001
          option:
            update_interval: 1440
            allow_auto_update: true
            merge: Merge
        """
        try sampleProfilesYAML.write(
            to: tmpDir.appendingPathComponent("profiles.yaml"),
            atomically: true,
            encoding: .utf8
        )
        try "proxies:\n  - name: HK-01\n    type: ss\n".write(
            to: tmpDir.appendingPathComponent("profiles/R12345678901.yaml"),
            atomically: true,
            encoding: .utf8
        )

        let manager = ProfileManager(baseDirectory: tmpDir)
        let snap1 = await manager.loadProfiles()
        #expect(snap1.currentUID == "R12345678901")
        #expect(snap1.profiles.count == 1)
        #expect(snap1.profiles[0].nodeCount == 1)
        #expect(snap1.profiles[0].userInfo?.total == 1000)

        let edited = try await manager.editProfile(
            uid: "R12345678901",
            name: "Renamed Airport",
            url: "https://example.com/sub2",
            updateIntervalMinutes: 360,
            allowAutoUpdate: false,
            useProxyForUpdate: true
        )
        #expect(edited.name == "Renamed Airport")

        let savedRaw = try String(contentsOf: tmpDir.appendingPathComponent("profiles.yaml"), encoding: .utf8)
        #expect(savedRaw.contains("- uid: Merge"))
        #expect(savedRaw.contains("type: merge"))
        #expect(savedRaw.contains("selected:"))
        #expect(savedRaw.contains("merge: Merge"))
        #expect(savedRaw.contains("with_proxy: true"))
    }

    @Test("SystemProxyController reads live macOS SystemConfiguration without error")
    func testSystemProxyReader() {
        let controller = SystemProxyController()
        let status = controller.readStatus()
        #expect(status.host == nil || !(status.host?.isEmpty ?? true))
    }

    @Test("Live Clash Verge profiles and Mihomo Unix socket respond when running")
    func testLiveSocketAndProfilesIfPresent() async throws {
        let sockPath = CoreEndpoint.defaultClashVergeSocketPath
        guard FileManager.default.fileExists(atPath: sockPath) else {
            return
        }

        let client = MihomoClient(endpoint: .unixSocket(path: sockPath))
        let version = try await client.fetchVersion()
        #expect(!version.version.isEmpty)

        let config = try await client.fetchConfig()
        #expect(config.mode != nil)

        let proxies = try await client.fetchProxies()
        #expect(!proxies.isEmpty)

        let rules = try await client.fetchRules()
        #expect(!rules.isEmpty)

        var receivedSample: TrafficPayload?
        for try await sample in client.trafficStream() {
            receivedSample = sample
            break
        }
        #expect(receivedSample != nil)

        let manager = ProfileManager()
        let snap = await manager.loadProfiles()
        #expect(!snap.profiles.isEmpty)
    }
}
