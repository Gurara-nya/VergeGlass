import AppKit

// The login item only delivers the launch reason. It never starts a core, changes
// preferences or activates an instance that was already opened by the user.
let app = Bundle.main.bundleURL
    .deletingLastPathComponent() // LoginItems
    .deletingLastPathComponent() // Library
    .deletingLastPathComponent() // Contents
    .deletingLastPathComponent() // VergeGlass.app
guard Bundle(url: app)?.bundleIdentifier == "dev.vergeglass.app" else { exit(0) }
if NSRunningApplication.runningApplications(withBundleIdentifier: "dev.vergeglass.app").isEmpty {
    let launch = NSWorkspace.OpenConfiguration()
    launch.activates = false
    launch.arguments = ["--login-item"]
    NSWorkspace.shared.openApplication(at: app, configuration: launch) { _, _ in exit(0) }
    RunLoop.main.run(until: Date().addingTimeInterval(20))
}
