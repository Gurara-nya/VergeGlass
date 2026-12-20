import AppKit
import Observation
import SwiftUI

// MARK: - Click-through NSHostingView for Status Bar Button

private final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

// MARK: - Floating Liquid Glass Menu Bar Panel

private final class GlassMenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Observable
private final class PopoverPresentationState {
    var isPresented = false
    var panelSize = CGSize(width: 408, height: 560)
}

// MARK: - Menu Bar Controller

@MainActor
final class MenuBarController: NSObject {
    private let store: AppStore
    private let statusItem: NSStatusItem
    private let presentation = PopoverPresentationState()
    private var hostingView: PassThroughHostingView<MenuBarStatusItemView>?
    private var panel: GlassMenuPanel?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var hideWorkItem: DispatchWorkItem?

    init(store: AppStore) {
        self.store = store
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        setupStatusButton()
        updateStatusItemLayout()

        store.onMenuBarAppearanceChange = { [weak self] in
            self?.updateStatusItemLayout()
        }
    }

    private func setupStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.title = ""
        button.image = nil

        let view = PassThroughHostingView(rootView: MenuBarStatusItemView(store: store))
        view.sizingOptions = []
        view.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            view.topAnchor.constraint(equalTo: button.topAnchor),
            view.bottomAnchor.constraint(equalTo: button.bottomAnchor)
        ])
        self.hostingView = view
    }

    func updateStatusItemLayout() {
        let style = store.menuBarStyle
        if style == .hidden {
            closePopover()
            statusItem.isVisible = false
            return
        }
        // Reserve a stable width so changes of speed or unit never move adjacent items.
        statusItem.length = style.statusWidth
        if !statusItem.isVisible { statusItem.isVisible = true }
        statusItem.button?.setAccessibilityLabel(style.showsSpeed ? "VergeGlass 网速监控" : "VergeGlass")
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }
        if event.type == .rightMouseUp {
            closePopover()
            showContextMenu(anchor: sender)
        } else {
            togglePopover()
        }
    }

    func togglePopover() {
        if panel?.isVisible == true && hideWorkItem == nil {
            closePopover()
        } else {
            openPopover()
        }
    }

    private func openPopover() {
        guard let button = statusItem.button, let buttonWindow = button.window else { return }
        hideWorkItem?.cancel()
        hideWorkItem = nil

        let buttonRect = buttonWindow.frame
        let screenFrame = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let top = min(buttonRect.minY - 2, screenFrame.maxY)
        // Limit the viewport, not the data. The complete selector stays scrollable.
        let rows = min(7, max(2, store.quickNodeSelection?.nodes.count ?? 0))
        let idealHeight = 368 + QuickNodeTray.headerAndInsets + CGFloat(rows) * QuickNodeTray.rowStride
        let panelSize = NSSize(width: 408, height: min(idealHeight, top - screenFrame.minY - 6))
        presentation.panelSize = panelSize
        let panel: GlassMenuPanel
        if let existing = self.panel {
            panel = existing
        } else {
            let p = GlassMenuPanel(
                contentRect: NSRect(origin: .zero, size: panelSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = true
            p.hidesOnDeactivate = false
            p.isRestorable = false
            p.isExcludedFromWindowsMenu = true
            p.level = .statusBar
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = false // SwiftUI glass layer renders crisp spring-scaled shadow
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.isMovable = false

            let content = MenuBarPopoverView(
                store: store,
                presentation: presentation,
                onDismiss: { [weak self] in self?.closePopover() }
            )
            let host = NSHostingView(rootView: content.respectMotionPreference())
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: panelSize)
            p.contentView = host
            self.panel = p
            panel = p
        }

        var x = buttonRect.midX - panelSize.width / 2
        x = max(screenFrame.minX + 8, min(x, screenFrame.maxX - panelSize.width - 8))
        let y = top - panelSize.height

        store.setMenuPanelVisible(true)
        presentation.isPresented = false
        panel.setFrame(NSRect(x: x, y: y, width: panelSize.width, height: panelSize.height), display: true)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.async { [weak self] in
            guard let self, self.hideWorkItem == nil else { return }
            withAnimation(QuickNodeTray.motion) { self.presentation.isPresented = true }
        }

        installDismissMonitors()
    }

    func closePopover() {
        removeDismissMonitors()
        store.setMenuPanelVisible(false)
        guard presentation.isPresented || (panel?.isVisible == true) else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            presentation.isPresented = false
        }

        hideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.presentation.isPresented else { return }
            self.panel?.orderOut(nil)
            self.panel = nil
            self.hideWorkItem = nil
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.19, execute: work)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closePopover()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            if event.type != .keyDown {
                if event.window !== self?.panel && event.window !== self?.statusItem.button?.window {
                    self?.closePopover()
                }
                return event
            }
            if event.keyCode == 53 { // Escape
                Task { @MainActor in self?.closePopover() }
                return nil
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let m = globalClickMonitor {
            NSEvent.removeMonitor(m)
            globalClickMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
    }

    private func showContextMenu(anchor: NSStatusBarButton) {
        let menu = NSMenu()

        let masterItem = NSMenuItem(
            title: store.isProxyConnected ? "已连接代理（点击断开）" : "已暂停代理（点击开启）",
            action: #selector(toggleMasterFromMenu),
            keyEquivalent: ""
        )
        masterItem.target = self
        masterItem.state = store.isProxyConnected ? .on : .off
        menu.addItem(masterItem)

        let tunItem = NSMenuItem(
            title: "TUN 模式",
            action: #selector(toggleTunFromMenu),
            keyEquivalent: ""
        )
        tunItem.target = self
        tunItem.state = store.isTunEnabled ? .on : .off
        menu.addItem(tunItem)

        let sysItem = NSMenuItem(
            title: "系统代理模式",
            action: #selector(toggleSysProxyFromMenu),
            keyEquivalent: ""
        )
        sysItem.target = self
        sysItem.state = store.isSystemProxyEnabled ? .on : .off
        menu.addItem(sysItem)

        menu.addItem(.separator())

        for mode in ProxyMode.allCases {
            let item = NSMenuItem(
                title: "\(mode.localizedTitle)模式 (\(mode.englishTitle))",
                action: #selector(selectModeFromMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            item.state = store.currentMode == mode ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let monitorItem = NSMenuItem(
            title: store.showsMenuBarSpeed ? "隐藏网速监控" : "显示网速监控",
            action: #selector(toggleMonitoringFromMenu),
            keyEquivalent: ""
        )
        monitorItem.target = self
        menu.addItem(monitorItem)

        let hudItem = NSMenuItem(
            title: store.showFloatingHUD ? "隐藏悬浮网速胶囊" : "显示悬浮网速胶囊",
            action: #selector(toggleHUDFromMenu),
            keyEquivalent: ""
        )
        hudItem.target = self
        menu.addItem(hudItem)

        let openItem = NSMenuItem(
            title: "打开 VergeGlass 主窗口",
            action: #selector(openMainWindowFromMenu),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 VergeGlass",
            action: #selector(quitFromMenu),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        anchor.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func toggleMasterFromMenu() {
        Task { await store.setMasterProxyEnabled(!store.isProxyConnected) }
    }

    @objc private func toggleTunFromMenu() {
        Task { await store.setTunEnabled(!store.isTunEnabled) }
    }

    @objc private func toggleSysProxyFromMenu() {
        Task { await store.setSystemProxyEnabled(!store.isSystemProxyEnabled) }
    }

    @objc private func selectModeFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = ProxyMode(rawValue: raw) else { return }
        Task { await store.setMode(mode) }
    }

    @objc private func toggleMonitoringFromMenu() {
        store.showsMenuBarSpeed.toggle()
    }

    @objc private func toggleHUDFromMenu() {
        store.showFloatingHUD.toggle()
    }

    @objc private func openMainWindowFromMenu() {
        store.onOpenMainWindow?()
    }

    @objc private func quitFromMenu() {
        NSApp.terminate(nil)
    }
}

// MARK: - Menu Bar Live Status View (Renders inside macOS Menu Bar)

extension MenuBarStyle {
    var statusWidth: CGFloat {
        switch self {
        case .dualLine: 60
        case .sparklineAndSpeed: 82
        case .singleLine: 88
        case .iconOnly: 22
        case .hidden: 0
        }
    }
}

struct MenuBarStatusItemView: View {
    let store: AppStore

    private var statusColor: Color {
        switch store.connectionState {
        case .connected:
            return store.isProxyConnected ? .green : .yellow
        case .connecting:
            return .orange
        case .disconnected:
            return .red
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            switch store.menuBarStyle {
            case .hidden:
                EmptyView()
            case .iconOnly:
                Image(systemName: store.connectionState.isConnected ? "network" : "network.slash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)

            case .singleLine:
                Circle()
                    .fill(statusColor)
                    .frame(width: 4, height: 4)
                Text(verbatim: "↓\(ByteFormat.miniSpeed(store.currentDownSpeed)) ↑\(ByteFormat.miniSpeed(store.currentUpSpeed))")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.83)

            case .dualLine:
                Circle()
                    .fill(statusColor)
                    .frame(width: 4, height: 4)
                dualStackSpeeds

            case .sparklineAndSpeed:
                MiniTrafficSparkline(
                    samples: store.trafficHistory,
                    downColor: .primary,
                    upColor: .secondary,
                    showUpload: false,
                    showGlowingTip: false
                )
                .frame(width: 24, height: 15)
                dualStackSpeeds
            }
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var dualStackSpeeds: some View {
        VStack(alignment: .trailing, spacing: -1.5) {
            Text(verbatim: "↑ \(ByteFormat.compactSpeed(store.currentUpSpeed))")
                .font(.system(size: 9.2, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary.opacity(0.82))
            Text(verbatim: "↓ \(ByteFormat.compactSpeed(store.currentDownSpeed))")
                .font(.system(size: 9.2, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.84)
    }
}

// MARK: - Liquid Glass Menu Bar Control Center Popover

private struct MenuBarPopoverView: View {
    @Bindable var store: AppStore
    let presentation: PopoverPresentationState
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
        let size = presentation.panelSize
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                // Top bar
                HStack {
                    HStack(spacing: 7) {
                        Image(systemName: "network")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.accentColor)
                            .symbolEffect(.bounce, value: presentation.isPresented)
                        Text("VergeGlass")
                            .font(.headline)
                    }

                    Spacer()

                    Toggle("显示网速", isOn: $store.showsMenuBarSpeed)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption)
                        .accessibilityLabel("显示网速")
                        .help("控制菜单栏网速监控，关闭后只保留图标")

                    ConnectionStatusBadge(
                        state: store.connectionState,
                        activityLevel: store.trafficActivityLevel,
                        compact: true
                    )
                }

                // Master Switch + TUN + System Proxy Quick Toggle Strip
                ProxyControlDeck(store: store, compact: true)

                // Sliding Liquid Glass Mode Switcher
                ModeSwitcherBar(currentMode: store.currentMode, compact: true) { mode in
                    Task { await store.setMode(mode) }
                }

                // Live speed card + Fluid Catmull-Rom Sparkline
                VStack(spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("下行")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(ByteFormat.speed(store.currentDownSpeed))
                                .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.cyan)
                        }

                        Spacer()

                        VStack(alignment: .trailing, spacing: 2) {
                            Text("上行")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(ByteFormat.speed(store.currentUpSpeed))
                                .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.indigo)
                        }
                    }

                    MiniTrafficSparkline(samples: store.trafficHistory)
                        .frame(height: 46)

                    HStack {
                        Text("总 ↓ \(ByteFormat.bytes(store.sessionDownTotal))")
                        Spacer()
                        Text("\(store.liveConnections.count) 连接")
                        Spacer()
                        Text("总 ↑ \(ByteFormat.bytes(store.sessionUpTotal))")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                if presentation.isPresented {
                    QuickNodeTray(store: store, onClose: onDismiss)
                        .padding(.horizontal, -10)
                        .transition(QuickNodeTray.transition(opensUp: false))
                }

                // Bottom quick action bar
                HStack(spacing: 8) {
                    Button {
                        onDismiss()
                        store.onOpenMainWindow?()
                    } label: {
                        Label("打开主界面", systemImage: "macwindow")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.regular)

                    Button {
                        withAnimation(Motion.bouncy) {
                            store.showFloatingHUD.toggle()
                        }
                    } label: {
                        Image(systemName: store.showFloatingHUD ? "pip.fill" : "pip")
                            .symbolEffect(.bounce, value: store.showFloatingHUD)
                    }
                    .buttonStyle(.glass)
                    .help("切换桌面悬浮网速胶囊")

                    Button {
                        NSApp.terminate(nil)
                    } label: {
                        Image(systemName: "power")
                    }
                    .buttonStyle(.glass)
                    .help("退出 VergeGlass")
                }
            }
            .padding(14)
            .frame(width: size.width - 20, height: presentation.isPresented ? size.height - 20 : min(340, size.height - 20), alignment: .top)
            .clipShape(shape)
            .glassEffect(.regular, in: shape)
            .shadow(color: .black.opacity(0.22), radius: 22, y: 10)
            .scaleEffect(presentation.isPresented || reduceMotion ? 1.0 : 0.98, anchor: .top)
            .offset(y: presentation.isPresented || reduceMotion ? 0 : -6)
            .opacity(presentation.isPresented ? 1.0 : 0.0)

            Spacer(minLength: 0)
        }
        .padding(.top, 8)
        .padding(.horizontal, 10)
        .frame(width: size.width, height: size.height, alignment: .top)
    }
}
