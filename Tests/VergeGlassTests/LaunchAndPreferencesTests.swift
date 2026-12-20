import Foundation
import Testing
@testable import VergeGlass

@Suite("Startup and preferences")
struct LaunchAndPreferencesTests {
    @Test("Only login uses the quiet window policy by default")
    func launching() {
        #expect(!QuietLaunch.login.hidesWindow(arguments: ["VergeGlass"]))
        #expect(QuietLaunch.login.hidesWindow(arguments: ["VergeGlass", "--login-item"]))
        #expect(!QuietLaunch.never.hidesWindow(arguments: ["VergeGlass", "--login-item"]))
        #expect(QuietLaunch.always.hidesWindow(arguments: ["VergeGlass"]))
        #expect(!QuietLaunch.always.hidesWindow(arguments: ["VergeGlass", "--show-main"]))
        #expect(!QuietLaunch.always.hidesWindow(arguments: ["VergeGlass", "--finish-update"]))
    }

    @Test("A launch consumes a single snapshot of the preferences")
    @MainActor
    func preferences() throws {
        let name = "dev.vergeglass.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = StartupPreferences(defaults: defaults, arguments: ["app", "--login-item"])
        #expect(first.silent && first.restoreTun && !first.autoUpdates)
        first.quiet = .never
        first.rememberPage = true
        first.reduceMotion = true
        first.restoreTun = false
        first.autoUpdates = true
        #expect(first.silent)
        let next = StartupPreferences(defaults: defaults, arguments: ["app", "--login-item"])
        #expect(!next.silent && next.rememberPage && next.reduceMotion && !next.restoreTun && next.autoUpdates)
    }

    @Test("Editing a short refresh period preserves selector names and enhancement references")
    func editAndPreserve() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("profiles.yaml")
        try """
        current: demo
        items:
        - uid: demo
          name: Demo
          type: remote
          file: demo.yaml
          url: https://example.org/sub
          selected:
          - name: Auto
            now: New York
          option:
            update_interval: 30
            merge: LocalMerge
            script: LocalScript
        """.write(to: file, atomically: true, encoding: .utf8)
        let manager = ProfileManager(baseDirectory: dir)
        let updated = try await manager.editProfile(uid: "demo", name: "Test", url: nil,
            updateIntervalMinutes: 30, allowAutoUpdate: false, useProxyForUpdate: true)
        #expect(updated.updateIntervalMinutes == 30)
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(saved.contains("- name: Auto\n    now: New York"))
        #expect(saved.contains("merge: LocalMerge") && saved.contains("script: LocalScript"))
        #expect(saved.contains("update_interval: 30") && saved.contains("allow_auto_update: false"))
    }
}
