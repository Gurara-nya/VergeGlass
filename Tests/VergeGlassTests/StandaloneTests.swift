import Foundation
import Testing
@testable import VergeGlass

@Suite("Standalone runtime and isolation")
struct StandaloneTests {
    private func temporary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vg-\(UUID().uuidString.prefix(8))")
        try StandalonePaths.createPrivate(root)
        return root
    }

    @Test("Untrusted runtime options cannot replace the control channel or start another listener")
    func sanitize() throws {
        let source = try RuntimeConfig.json([
            "mixed-port": 1234, "port": 5678, "external-controller": "0.0.0.0:9090",
            "external-controller-unix": "/tmp/wrong", "secret": "legacy",
            "listeners": [["name": "test"]], "tun": ["enable": true, "device": "utun3"],
            "dns": ["listen": "0.0.0.0:1053"]
        ])
        let rendered = try RuntimeConfig.render(source, port: 17897, socket: "/tmp/demo.sock", tun: false)
        let cfg = try RuntimeConfig.object(rendered)
        #expect(cfg["listeners"] == nil && cfg["port"] == nil && cfg["secret"] == nil)
        #expect(cfg["external-controller"] == nil)
        #expect(cfg["mixed-port"] as? Int == 17897)
        #expect(cfg["external-controller-unix"] as? String == "/tmp/demo.sock")
        let tun = try #require(cfg["tun"] as? RuntimeConfig.Object)
        #expect(tun["enable"] as? Bool == false)
        #expect(tun["device"] == nil)
        #expect((cfg["dns"] as? RuntimeConfig.Object)?["listen"] == nil)
        let privileged = try RuntimeConfig.object(RuntimeConfig.render(source, port: 17897, socket: HelperPaths.socket, tun: true))
        let vpn = try #require(privileged["tun"] as? RuntimeConfig.Object)
        #expect(vpn["stack"] as? String == "mips")
        #expect(vpn["auto-route"] as? Bool == true)
        #expect(vpn["auto-detect-interface"] as? Bool == true)
        #expect(vpn["mtu"] as? Int == 1500)
        #expect(vpn["dns-mode"] as? String == "native")
        #expect(vpn["enable"] as? Bool == true)
    }

    @Test("Migration keeps copies, enhancement files and a recoverable previous library")
    func importLibrary() async throws {
        let fm = FileManager.default
        let root = try temporary()
        defer { try? fm.removeItem(at: root) }
        let from = root.appendingPathComponent("source")
        let to = root.appendingPathComponent("independent")
        try StandalonePaths.createPrivate(from.appendingPathComponent("profiles"))
        try StandalonePaths.createPrivate(to)
        try Data("original".utf8).write(to: to.appendingPathComponent("marker"))
        let index = """
        current: remote
        items:
        - uid: remote
          type: remote
          name: Demo
          url: https://example.com/profile
          file: example.yaml
          selected:
          - name: Selector
            now: Fast
        - uid: Foo
          type: script
          file: Foo.js
        """
        try Data(index.utf8).write(to: from.appendingPathComponent("profiles.yaml"))
        try Data("rules:\n- MATCH,DIRECT\n".utf8).write(to: from.appendingPathComponent("profiles/example.yaml"))
        try Data("untrusted".utf8).write(to: from.appendingPathComponent("profiles/Foo.js"))
        let migrator = VergeMigration(source: from, destination: to)
        let prepared = try await migrator.prepare()
        #expect(prepared.count == 1)
        let swapped = try await migrator.commit(prepared)
        let backup = try #require(swapped)
        #expect(fm.fileExists(atPath: backup.appendingPathComponent("marker").path))
        #expect(fm.fileExists(atPath: to.appendingPathComponent("profiles/Foo.js").path))
        let manager = ProfileManager(baseDirectory: to)
        let selected = await manager.selections()
        #expect(selected["Selector"] == "Fast")
        try await manager.deleteProfile(uid: "remote")
        #expect(try String(contentsOf: from.appendingPathComponent("profiles.yaml"), encoding: .utf8) == index)
        #expect(fm.fileExists(atPath: from.appendingPathComponent("profiles/example.yaml").path))
        try fm.createSymbolicLink(at: from.appendingPathComponent("profiles/link.yaml"),
                                  withDestinationURL: root.appendingPathComponent("marker"))
        await #expect(throws: (any Error).self) { _ = try await migrator.prepare() }
    }

    @Test("Opt-in local source snapshot and unprivileged Mihomo launch")
    func isolatedCopyAndLaunch() async throws {
        guard let core = ProcessInfo.processInfo.environment["VG_TEST_CORE"] else { return }
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let to = root.appendingPathComponent("d")
        let engine = EmbeddedRuntime(binary: URL(fileURLWithPath: core), home: root.appendingPathComponent("r"))
        let migrator = VergeMigration(destination: to)
        let prepared = try await migrator.prepare()
        let count = prepared.count
        print("Copied \(count) subscription profiles into an isolated temporary directory")
        try await engine.validate(prepared.sourceConfig, library: prepared.staging)
        _ = try await migrator.commit(prepared)
        let manager = ProfileManager(baseDirectory: to)
        let config = try await manager.standaloneSource()
        let library = await manager.loadProfiles()
        var normalizedProfiles = 0
        for profile in library.profiles {
            let candidate = try await manager.standaloneProfile(uid: profile.uid, current: config)
            let rendered = try RuntimeConfig.render(candidate, port: 17897, socket: HelperPaths.socket, tun: true)
            try ManagedProcess.validate(executable: URL(fileURLWithPath: core), home: to, config: rendered)
            normalizedProfiles += 1
        }
        print("Validated \(normalizedProfiles) individual profiles in parser-only mode")
        let original = try RuntimeConfig.object(config)
        #expect(original["external-controller"] == nil)
        #expect(original["secret"] == nil)
        // Render the TUN configuration and run only the core's configuration parser.
        let candidate = try RuntimeConfig.render(config, port: 17897, socket: HelperPaths.socket, tun: true)
        try ManagedProcess.validate(executable: URL(fileURLWithPath: core), home: to, config: candidate)
        print("Parsed TUN config in -t mode, without starting a tunnel")
        let session = try await engine.launch(source: config, library: to, tun: false, selections: [:])
        do {
            let version = try await session.client.fetchVersion()
            let rules = try await session.client.fetchRules()
            let proxies = try await session.client.fetchProxies()
            let cfg = try await session.client.fetchConfig()
            #expect(version.version == "v1.19.35")
            #expect(cfg.tun?.enable == false)
            #expect(!rules.isEmpty && !proxies.isEmpty)
            print("Independent core \(version.version), port \(cfg.activePort ?? 0), \(rules.count) rules, \(proxies.count) proxy entries")
        } catch { await engine.stop(); throw error }
        await engine.stop()
        #expect(!(await engine.running(tun: false)))
    }
}
