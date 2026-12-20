import SwiftUI

struct MainWindowView: View {
    @Bindable var store: AppStore
    @ViewState private var refreshSpinCount = 0
    @ReducedMotion private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            NavigationSplitView {
                sidebar
                    .navigationSplitViewColumnWidth(min: 182, ideal: 208, max: 246)
            } detail: {
                ZStack {
                    detailContent
                        .id(store.selectedDestination)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(y: reduceMotion ? 0 : 5)),
                            removal: .opacity
                        ))
                }
                .animation(reduceMotion ? nil : Motion.page, value: store.selectedDestination)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationSplitViewStyle(.balanced)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        withAnimation(Motion.bouncy) {
                            store.showFloatingHUD.toggle()
                        }
                    } label: {
                        Image(systemName: store.showFloatingHUD ? "pip.fill" : "pip")
                            .symbolEffect(.bounce, value: store.showFloatingHUD)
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
                Button {
                    withAnimation(Motion.snappy) {
                        store.toastMessage = nil
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(Color.accentColor)
                            .symbolEffect(.bounce, value: toast)
                        Text(toast)
                            .font(.subheadline.weight(.medium))
                            .contentTransition(.interpolate)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular.tint(.accentColor.opacity(0.18)).interactive(), in: Capsule())
                    .glassEffectTransition(.materialize)
                    .shadow(color: .black.opacity(0.14), radius: 16, y: 6)
                }
                .buttonStyle(TactileCardButtonStyle())
                .padding(.bottom, 18)
                .transition(
                    .asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .scale(scale: 0.88)).combined(with: .opacity),
                        removal: .move(edge: .bottom).combined(with: .scale(scale: 0.92)).combined(with: .opacity)
                    )
                )
            }
        }
        .background { AmbientGlassBackdrop() }
        .background { WindowVisibilityReader(store: store) }
        .onDisappear { store.setMainWindowVisible(false) }
        .animation(Motion.snappy, value: store.toastMessage)
        .respectMotionPreference()
        .frame(minWidth: 920, minHeight: 630)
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
                    ForEach([SidebarDestination.overview, .proxies, .subscriptions, .apps, .connections]) { item in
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
            .scrollContentBackground(.hidden)

            SidebarLiveFooter(store: store)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        }
    }

    // MARK: - Detail Switcher

    @ViewBuilder
    private var detailContent: some View {
        if case .disconnected(let reason) = store.connectionState, store.selectedDestination != .settings, store.selectedDestination != .subscriptions {
            disconnectedOverlay(reason: reason)
        } else {
            switch store.selectedDestination {
            case .overview:
                OverviewView(store: store)
            case .proxies:
                ProxiesView(store: store)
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
        VStack(spacing: 18) {
            GlassCard(cornerRadius: 26, padding: 28) {
                VStack(spacing: 14) {
                    Image(systemName: "bolt.horizontal.icloud")
                        .font(.system(size: 40))
                        .foregroundStyle(.orange)
                        .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)

                    Text(store.standalone ? "内置内核暂不可用" : "等待连接外部内核")
                        .font(.title2.weight(.bold))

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
                        .buttonStyle(.glassProminent)

                        Button {
                            withAnimation(Motion.morph) {
                                store.selectedDestination = .settings
                            }
                        } label: {
                            Label("检查后端设置", systemImage: "slider.horizontal.3")
                        }
                        .buttonStyle(.glass)
                    }
                    .padding(.top, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            guard let window else { return }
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
    }
}

private struct SidebarRowView: View {
    let item: SidebarDestination
    let store: AppStore

    var body: some View {
        let isSelected = store.selectedDestination == item
        HStack {
            Label {
                Text(item.title)
            } icon: {
                Image(systemName: item.symbolName)
                    .symbolEffect(.bounce, options: .speed(1.35), value: isSelected)
            }
            Spacer()
            if item == .connections && !store.liveConnections.isEmpty {
                Text(verbatim: "\(store.liveConnections.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.primary.opacity(0.08), in: Capsule())
            } else if item == .subscriptions && !store.profiles.isEmpty {
                Text(verbatim: "\(store.profiles.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            } else if item == .apps && !store.appTrafficSummaries.isEmpty {
                Text(verbatim: "\(store.appTrafficSummaries.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct SidebarLiveFooter: View {
    let store: AppStore

    var body: some View {
        Button {
            withAnimation(Motion.morph) {
                store.selectedDestination = .overview
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    LivePulseDot(
                        state: store.connectionState,
                        activityLevel: store.trafficActivityLevel,
                        size: 6
                    )
                    Text(verbatim: store.coreVersion?.version ?? "连接中…")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(store.currentMode.localizedTitle)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .contentTransition(.interpolate)
                }

                MiniTrafficSparkline(samples: store.trafficHistory)
                    .frame(height: 30)

                HStack {
                    Label(ByteFormat.compactSpeed(store.currentDownSpeed), systemImage: "arrow.down")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.cyan)
                    Spacer()
                    Label(ByteFormat.compactSpeed(store.currentUpSpeed), systemImage: "arrow.up")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.indigo)
                }
            }
            .padding(11)
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(TactileCardButtonStyle())
        .tactileGlassHover(hoverScale: 1.018)
    }
}
