import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = AppStore()
    private var menuBarController: MenuBarController?
    private var floatingHUDController: FloatingHUDController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let prefs = store.startup
        NSApp.setActivationPolicy(.regular)
        prefs.refresh()
        if CommandLine.arguments.contains("--register-login") {
            prefs.quiet = .login
            Task { await prefs.setLogin(true) }
        }
        if prefs.rememberPage, let last = UserDefaults.standard.string(forKey: "vergeglass.lastPage"),
           let destination = SidebarDestination(rawValue: last) {
            store.selectedDestination = destination
        }
        if prefs.silent { store.setMainWindowVisible(false) }

        store.onOpenMainWindow = { [weak self] in
            self?.bringMainWindowToFront()
        }

        menuBarController = MenuBarController(store: store)
        floatingHUDController = FloatingHUDController(store: store)

        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake(_:)),
            name: NSWorkspace.didWakeNotification, object: nil)
        store.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        store.startup.refresh()
    }

    @objc private func didWake(_ notification: Notification) {
        store.wakeFromSleep()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep menu bar speed monitor and floating HUD running even when main window is closed
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        bringMainWindowToFront()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await store.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stopAllTasks()
    }

    func bringMainWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        if let mainWin = NSApp.windows.first(where: { win in
            guard !(win is NSPanel), win.canBecomeMain, win.contentView != nil else { return false }
            let isMainID = win.identifier?.rawValue.hasPrefix("main") ?? true
            return isMainID && (win.isVisible || win.isMiniaturized)
        }) {
            if mainWin.isMiniaturized { mainWin.deminiaturize(nil) }
            mainWin.makeKeyAndOrderFront(nil)
            store.setMainWindowVisible(true)
        } else {
            store.startup.windowRequest &+= 1
        }
    }
}

@main
struct VergeGlassApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("VergeGlass", id: "main") {
            MainWindowView(store: appDelegate.store)
        }
        .defaultLaunchBehavior(appDelegate.store.startup.silent ? .suppressed : .presented)
        .restorationBehavior(.disabled)
        .onChange(of: appDelegate.store.startup.windowRequest) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开主窗口") { appDelegate.bringMainWindowToFront() }
                    .keyboardShortcut("0", modifiers: .command)
            }
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    appDelegate.store.selectedDestination = .settings
                    appDelegate.bringMainWindowToFront()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("导航") {
                Button("概览") {
                    appDelegate.store.selectedDestination = .overview
                    appDelegate.bringMainWindowToFront()
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("代理节点") {
                    appDelegate.store.selectedDestination = .proxies
                    appDelegate.bringMainWindowToFront()
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("订阅管理") {
                    appDelegate.store.selectedDestination = .subscriptions
                    appDelegate.bringMainWindowToFront()
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("应用流量") {
                    appDelegate.store.selectedDestination = .apps
                    appDelegate.bringMainWindowToFront()
                }
                .keyboardShortcut("4", modifiers: .command)

                Button("实时连接") {
                    appDelegate.store.selectedDestination = .connections
                    appDelegate.bringMainWindowToFront()
                }
                .keyboardShortcut("5", modifiers: .command)

                Button("分流规则") {
                    appDelegate.store.selectedDestination = .rules
                    appDelegate.bringMainWindowToFront()
                }
                .keyboardShortcut("6", modifiers: .command)

                Button("内核日志") {
                    appDelegate.store.selectedDestination = .logs
                    appDelegate.bringMainWindowToFront()
                }
                .keyboardShortcut("7", modifiers: .command)

                Button("关注监控") {
                    appDelegate.store.selectedDestination = .watchlist
                    appDelegate.bringMainWindowToFront()
                }
                .keyboardShortcut("8", modifiers: .command)

                Divider()

                Button("搜索当前页…") {
                    appDelegate.bringMainWindowToFront()
                    appDelegate.store.focusCurrentSearch()
                }
                .keyboardShortcut("f", modifiers: .command)
            }
            CommandMenu("代理控制") {
                Button(appDelegate.store.isProxyConnected ? "断开代理接管" : "开启代理接管") {
                    Task { await appDelegate.store.setMasterProxyEnabled(!appDelegate.store.isProxyConnected) }
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])

                Button(appDelegate.store.isTunEnabled ? "关闭 TUN 模式" : "开启 TUN 模式") {
                    Task { await appDelegate.store.setTunEnabled(!appDelegate.store.isTunEnabled) }
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])

                Button(appDelegate.store.isSystemProxyEnabled ? "关闭系统代理" : "开启系统代理") {
                    Task { await appDelegate.store.setSystemProxyEnabled(!appDelegate.store.isSystemProxyEnabled) }
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Divider()

                Button("规则模式") {
                    Task { await appDelegate.store.setMode(.rule) }
                }
                .keyboardShortcut("1", modifiers: [.command, .shift])

                Button("全局模式") {
                    Task { await appDelegate.store.setMode(.global) }
                }
                .keyboardShortcut("2", modifiers: [.command, .shift])

                Button("直连模式") {
                    Task { await appDelegate.store.setMode(.direct) }
                }
                .keyboardShortcut("3", modifiers: [.command, .shift])

                Divider()

                Button("切换悬浮网速胶囊") {
                    appDelegate.store.showFloatingHUD.toggle()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Button("刷新核心数据") {
                    Task { await appDelegate.store.refreshAll() }
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}
