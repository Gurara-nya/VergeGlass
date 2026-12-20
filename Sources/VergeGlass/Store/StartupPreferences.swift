import AppKit
import Observation
import ServiceManagement

enum QuietLaunch: String, CaseIterable, Identifiable {
    case login, always, never

    var id: String { rawValue }
    var title: String {
        switch self {
        case .login: "仅登录时静默"
        case .always: "始终静默"
        case .never: "显示主窗口"
        }
    }

    func hidesWindow(arguments: [String]) -> Bool {
        guard !arguments.contains("--show-main"), !arguments.contains("--finish-update") else { return false }
        return self == .always || (self == .login && arguments.contains("--login-item"))
    }
}

@MainActor
@Observable
final class StartupPreferences {
    private static let login = SMAppService.loginItem(identifier: "dev.vergeglass.app.login")
    private let defaults: UserDefaults

    private(set) var status: SMAppService.Status = .notRegistered
    private(set) var changing = false
    private(set) var error: String?
    let silent: Bool
    var windowRequest = 0

    var quiet: QuietLaunch {
        didSet { defaults.set(quiet.rawValue, forKey: "vergeglass.launch.quiet") }
    }

    var restoreTun: Bool {
        didSet { defaults.set(restoreTun, forKey: "vergeglass.launch.restoreTun") }
    }

    var autoUpdates: Bool {
        didSet { defaults.set(autoUpdates, forKey: "vergeglass.profiles.autoUpdates") }
    }

    var rememberPage: Bool {
        didSet { defaults.set(rememberPage, forKey: "vergeglass.launch.rememberPage") }
    }

    var reduceMotion: Bool {
        didSet { defaults.set(reduceMotion, forKey: "vergeglass.reduceMotion") }
    }

    init(defaults: UserDefaults = .standard, arguments: [String] = CommandLine.arguments) {
        self.defaults = defaults
        let preference = QuietLaunch(rawValue: defaults.string(forKey: "vergeglass.launch.quiet") ?? "") ?? .login
        quiet = preference
        silent = preference.hidesWindow(arguments: arguments)
        restoreTun = defaults.object(forKey: "vergeglass.launch.restoreTun") as? Bool ?? true
        autoUpdates = defaults.bool(forKey: "vergeglass.profiles.autoUpdates")
        rememberPage = defaults.bool(forKey: "vergeglass.launch.rememberPage")
        reduceMotion = defaults.bool(forKey: "vergeglass.reduceMotion")
    }

    var wantsLogin: Bool { status == .enabled || status == .requiresApproval }

    func refresh() {
        status = Self.login.status
        // Mirror the OS result for diagnostics. Never infer authorization from this key.
        let key = "vergeglass.loginItem.status"
        if defaults.object(forKey: key) as? Int != status.rawValue { defaults.set(status.rawValue, forKey: key) }
        if status == .enabled { error = nil }
    }

    func setLogin(_ enabled: Bool) async {
        guard !changing else { return }
        changing = true
        error = nil
        defer { refresh(); changing = false }
        do {
            if enabled {
                if Self.login.status != .enabled && Self.login.status != .requiresApproval {
                    try Self.login.register()
                }
            } else if wantsLogin {
                try await Self.login.unregister()
            }
        } catch {
            self.error = "登录项未能更新。请确认应用在「应用程序」中，并检查系统的登录项设置。"
        }
    }

    func openLoginSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
