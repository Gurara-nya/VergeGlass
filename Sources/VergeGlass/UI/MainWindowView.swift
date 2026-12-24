import SwiftUI

struct MainWindowView: View {
    @Bindable var store: AppStore
    @ViewState private var refreshSpinCount = 0
    @ReducedMotion private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .bottom) {
            NavigationSplitView {
                sidebar
                    .navigationSplitViewColumnWidth(min: 182, ideal: 204, max: 240)
            } detail: {
                ZStack {
                    AmbientGlassBackdrop()
                    detailContent
                        .id(store.selectedDestination)
                        .transition(.opacity)
                }
                .animation(reduceMotion ? nil : Motion.page, value: store.selectedDestination)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationSplitViewStyle(.balanced)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        withAnimation(Motion.snappy) {
                            store.showFloatingHUD.toggle()
                        }
                    } label: {
                        Image(systemName: store.showFloatingHUD ? "pip.fill" : "pip")
                    }
                    .help(store.showFloatingHUD ? "隐藏悬浮网速胶囊 (⌘⇧H)" : "显示悬浮网速胶囊 (⌘⇧H)")

                    Button {
                        refreshSpinCount += 1
                        Task { await store.refreshAll() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .symbolEffect(.rotate, value: refreshSpinCount)
                    }
                    .help("刷新核心状态 (⌘R)")
                    .keyboardShortcut("r", modifiers: .command)
                }
            }

            if let toast = store.toastMessage {
                ToastBanner(message: toast, dark: scheme == .dark) {
                    withAnimation(Motion.snappy) {
                        store.toastMessage = nil
                    }
                }
                .padding(.bottom, 16)
                .transition(
                    .asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .opacity
                    )
                )
            }
        }
        .background { WindowVisibilityReader(store: store) }
        .onDisappear { store.setMainWindowVisible(false) }
        .animation(Motion.snappy, value: store.toastMessage)
        .respectMotionPreference()
        .frame(minWidth: 920, minHeight: 620)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: Binding<SidebarDestination?>(
                get: { store.selectedDestination },
                set: { val in
                    if let val {
                        store.selectedDestination = val
                    }
                }
            )) {
                Section("监控与控制") {
                    ForEach([SidebarDestination.overview, .proxies, .watchlist, .subscriptions, .apps, .connections]) { item in
                        SidebarRowView(item: item, store: store)
                            .tag(item)
                    }
                }

                Section("诊断与系统") {
                    ForEach([SidebarDestination.rules, .logs, .settings]) { item in
                        SidebarRowView(item: item, store: store)
                            .tag(item)
                    }
                }
            }
            .listStyle(.sidebar)

            SidebarLiveFooter(store: store)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
                .padding(.top, 4)
        }
    }

    // MARK: - Detail Switcher

    @ViewBuilder
    private var detailContent: some View {
        if case .disconnected(let reason) = store.connectionState,
           store.selectedDestination != .settings,
           store.selectedDestination != .subscriptions,
           store.selectedDestination != .watchlist {
            disconnectedOverlay(reason: reason)
        } else {
            switch store.selectedDestination {
            case .overview:
                OverviewView(store: store)
            case .proxies:
                ProxiesView(store: store)
            case .watchlist:
                WatchlistView(store: store)
            case .subscriptions:
                SubscriptionsView(store: store)
            case .apps:
                AppTrafficView(store: store)
            case .connections:
                ConnectionsView(store: store)
            case .rules:
                RulesView(store: store)
            case .logs:
                LogsView(store: store)
            case .settings:
                SettingsView(store: store)
            }
        }
    }

    private func disconnectedOverlay(reason: String) -> some View {
        VStack(spacing: 16) {
            GlassCard(cornerRadius: 18, padding: 28) {
                VStack(spacing: 12) {
                    Image(systemName: "bolt.horizontal.circle")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundStyle(.orange)

                    Text(store.standalone ? "内置内核暂不可用" : "等待连接外部内核")
                        .font(.title3.weight(.semibold))

                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)

                    HStack(spacing: 10) {
                        Button {
                            store.restartBackend()
                        } label: {
                            Label("立即重连", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            store.selectedDestination = .settings
                        } label: {
                            Label("检查后端设置", systemImage: "slider.horizontal.3")
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ToastBanner: View {
    let message: String
    let dark: Bool
    let onDismiss: () -> Void

    private var isWarning: Bool {
        message.contains("失败") || message.contains("错误") || message.contains("未") || message.contains("无法")
    }

    var body: some View {
        Button(action: onDismiss) {
            HStack(spacing: 8) {
                Image(systemName: isWarning ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(isWarning ? Color.orange : Color.accentColor)
                Text(message)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                dark ? Color(red: 0.17, green: 0.18, blue: 0.20) : Color.white,
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(
                    dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                    lineWidth: 1
                )
            }
            .shadow(color: .black.opacity(dark ? 0.35 : 0.12), radius: 10, y: 4)
        }
        .buttonStyle(TactileCardButtonStyle())
    }
}

// MARK: - Isolated High-Frequency Observation Subviews

/// NSApp.isActive also goes false when another window has focus. Track the actual window instead.
private struct WindowVisibilityReader: NSViewRepresentable {
    let store: AppStore

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.store = store
        return view
    }

    func updateNSView(_ nsView: Observer, context: Context) {}

    final class Observer: NSView {
        weak var store: AppStore?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else {
                store?.setMainWindowVisible(false)
                return
            }
            NotificationCenter.default.addObserver(
                self, selector: #selector(visibilityChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: window
            )
            visibilityChanged()
        }

        @objc private func visibilityChanged() {
            guard let window else { return }
            store?.setMainWindowVisible(window.occlusionState.contains(.visible))
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}

private struct SidebarRowView: View {
    let item: SidebarDestination
    let store: AppStore

    var body: some View {
        HStack {
            Label(item.title, systemImage: item.symbolName)
            Spacer()
            if item == .connections && !store.liveConnections.isEmpty {
                badge("\(store.liveConnections.count)")
            } else if item == .watchlist && !store.nodeMonitor.followed.isEmpty {
                badge("\(store.nodeMonitor.followed.count)")
            } else if item == .subscriptions && !store.profiles.isEmpty {
                badge("\(store.profiles.count)")
            } else if item == .apps && !store.appTrafficSummaries.isEmpty {
                badge("\(store.appTrafficSummaries.count)")
            }
        }
    }

    private func badge(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption2.weight(.medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(.primary.opacity(0.07), in: Capsule())
    }
}

private struct SidebarLiveFooter: View {
    let store: AppStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Button {
            store.selectedDestination = .overview
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    LivePulseDot(
                        state: store.connectionState,
                        activityLevel: store.trafficActivityLevel,
                        size: 5.5
                    )
                    Text(verbatim: store.coreVersion?.version ?? "连接中…")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text(store.currentMode.localizedTitle)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }

                MiniTrafficSparkline(samples: store.trafficHistory, showGlowingTip: false)
                    .frame(height: 24)

                HStack {
                    Text(verbatim: "↓ \(ByteFormat.compactSpeed(store.currentDownSpeed))")
                        .foregroundStyle(AppPalette.download)
                    Spacer()
                    Text(verbatim: "↑ \(ByteFormat.compactSpeed(store.currentUpSpeed))")
                        .foregroundStyle(AppPalette.upload)
                }
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            }
            .padding(10)
            .background(dark ? Color.white.opacity(0.045) : Color.black.opacity(0.035), in: shape)
            .overlay {
                shape.strokeBorder(dark ? Color.white.opacity(0.07) : Color.black.opacity(0.06), lineWidth: 0.8)
            }
            .contentShape(shape)
        }
        .buttonStyle(TactileCardButtonStyle())
    }
}
