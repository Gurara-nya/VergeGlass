import ServiceManagement
import SwiftUI

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "通用"
    case runtime = "内核与网络"
    case profiles = "节点与订阅"
    case about = "关于与维护"
    var id: Self { self }
}

private enum EndpointMode: String, CaseIterable, Identifiable {
    case autoSocket = "自动检测"
    case customSocket = "Unix Socket"
    case httpController = "HTTP 控制器"
    var id: Self { self }
}

struct SettingsView: View {
    @Bindable var store: AppStore
    @ViewState private var section: SettingsSection = .general
    @ViewState private var selection: BackendMode = .standalone
    @ViewState private var endpointMode: EndpointMode = .autoSocket
    @ViewState private var customSocketPath: String = CoreEndpoint.defaultClashVergeSocketPath
    @ViewState private var httpHost = "127.0.0.1"
    @ViewState private var httpPort = "9097"
    @ViewState private var httpSecret = ""
    @ViewState private var confirmExternal = false
    @ViewState private var confirmDisconnect = false
    @ViewState private var draftURL = ""
    @ReducedMotion private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    WorkspaceTitle(title: "设置", detail: "VergeGlass \(version)  ·  \(store.backendMode.title)")
                    Spacer()
                    ConnectionStatusBadge(state: store.connectionState)
                }
                Picker("设置分类", selection: $section) {
                    ForEach(SettingsSection.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.large)
            }
            .padding(.top, 18)
            .padding(.bottom, 14)
            .padding(.horizontal, 22)

            ZStack(alignment: .top) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch section {
                        case .general:
                            StartupSettings(preferences: store.startup)
                            appearance
                            shortcutsCard
                        case .runtime:
                            runtimeCard
                            networkCard
                        case .profiles:
                            nodePreferences
                            subscriptionPreferences
                        case .about:
                            about
                            maintenance
                        }
                    }
                    .frame(maxWidth: 860)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 22)
                    .padding(.top, 1)
                    .padding(.bottom, 22)
                }
                .id(section)
                .transition(.opacity)
            }
            .animation(reduceMotion ? nil : Motion.page, value: section)
        }
        .onAppear {
            syncFieldsFromStore()
            draftURL = store.delayTestURL
            if store.operationError != nil || !store.connectionState.isConnected { section = .runtime }
        }
        .onChange(of: store.backendMode) { _, _ in syncFieldsFromStore() }
        .alert("切换至外部内核？", isPresented: $confirmExternal) {
            Button("取消", role: .cancel) {}
            Button("停止内置 TUN 并连接", action: applyEndpoint)
        } message: {
            Text("切换期间网络会短暂中断，请确认外部内核已启动。")
        }
        .alert("断开所有活跃连接？", isPresented: $confirmDisconnect) {
            Button("取消", role: .cancel) {}
            Button("断开全部", role: .destructive) { Task { await store.closeAllConnections() } }
        } message: {
            Text("正在进行的下载、通话和其他连接可能中断。")
        }
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
    }

    private var appearance: some View {
        @Bindable var preferences = store.startup
        return PreferenceSection(title: "显示与交互", symbol: "menubar.rectangle", tint: .indigo) {
            PreferenceRow(title: "菜单栏样式", detail: "隐藏后仍可从 Dock 或「应用程序」打开主窗口。") {
                Picker("菜单栏样式", selection: $store.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases) { style in Text(style.title).tag(style) }
                }
                .labelsHidden()
                .frame(width: 197)
            }
            PreferenceDivider()
            PreferenceRow(title: "桌面悬浮胶囊", detail: "拖至屏幕边缘自动收起，悬停展开控制与节点切换。") {
                HStack(spacing: 10) {
                    Text("⇧⌘H").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    Toggle("桌面悬浮胶囊", isOn: $store.showFloatingHUD).labelsHidden().toggleStyle(.switch)
                }
            }
            PreferenceDivider()
            PreferenceRow(title: "减少动画", detail: "系统开启「减弱动态效果」时，应用也会自动跟随。") {
                Toggle("减少动画", isOn: $preferences.reduceMotion).labelsHidden().toggleStyle(.switch)
            }
        }
    }

    private var shortcutsCard: some View {
        PreferenceSection(title: "常用快捷键", symbol: "command", tint: .secondary) {
            VStack(spacing: 8) {
                shortcutRow("快速切换页面（概览 ～ 日志）", keys: "⌘1 ～ ⌘7")
                shortcutRow("查看关注节点监控", keys: "⌘8")
                shortcutRow("定位并聚焦当前页搜索框", keys: "⌘F")
                shortcutRow("开启 / 暂停代理接管", keys: "⇧⌘K")
                shortcutRow("切换 TUN / 系统代理", keys: "⇧⌘T / ⇧⌘S")
                shortcutRow("切换规则 / 全局 / 直连模式", keys: "⇧⌘1 / 2 / 3")
            }
        }
    }

    private func shortcutRow(_ label: String, keys: String) -> some View {
        HStack {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Text(keys)
                .font(.caption.weight(.semibold).monospaced())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }

    private var runtimeCard: some View {
        PreferenceSection(title: "运行模式", symbol: "cpu") {
            Picker("运行模式", selection: $selection) {
                ForEach(BackendMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.bottom, 15)
            Group {
                if selection == .standalone {
                    if store.standalone {
                        StandaloneSettings(store: store)
                    } else {
                        PreferenceRow(title: "内置 Mihomo", detail: "使用独立资料库，保留外部客户端的配置。") {
                            Button("使用独立内核") { Task { await store.changeBackend(.standalone) } }
                                .buttonStyle(.borderedProminent).disabled(!store.canChangeBackend)
                        }
                    }
                } else { compatibilityControls }
            }
            .animation(reduceMotion ? nil : Motion.page, value: selection)
        }
    }

    private var compatibilityControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("切换后将停止内置内核与 TUN，订阅管理将直接读写 Clash Verge 的资料库。")
                .font(.callout)
                .foregroundStyle(.secondary)
            Picker("连接方式", selection: $endpointMode) {
                ForEach(EndpointMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            switch endpointMode {
            case .autoSocket:
                VStack(alignment: .leading, spacing: 4) {
                    Text("默认 Unix Socket 路径")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(CoreEndpoint.defaultClashVergeSocketPath)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

            case .customSocket:
                TextField("Unix Socket 绝对路径", text: $customSocketPath)
                    .textFieldStyle(.roundedBorder)

            case .httpController:
                HStack(spacing: 10) {
                    TextField("Host (如 127.0.0.1)", text: $httpHost)
                        .textFieldStyle(.roundedBorder)
                    TextField("Port", text: $httpPort)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                    SecureField("Secret（可选）", text: $httpSecret)
                        .textFieldStyle(.roundedBorder)
                }
            }

            Button("应用并连接外部内核") {
                if store.isTunEnabled { confirmExternal = true } else { applyEndpoint() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!store.canChangeBackend)
        }
    }

    private var networkCard: some View {
        @Bindable var preferences = store.startup
        return PreferenceSection(title: "网络", symbol: "network", tint: .teal) {
            if store.standalone {
                PreferenceRow(title: "启动时恢复上次的 TUN", detail: "仅在上次已开启、服务已授权且没有其他接管冲突时恢复。") {
                    Toggle("恢复上次的 TUN", isOn: $preferences.restoreTun).labelsHidden().toggleStyle(.switch)
                }
                PreferenceDivider()
            }
            PreferenceRow(title: "局域网共享", detail: "开启后，同一网络中的设备可以连接本机代理端口。") {
                Toggle("局域网共享", isOn: Binding(get: { store.coreConfig?.allowLan == true },
                    set: { value in Task { await store.toggleAllowLan(value) } }))
                    .labelsHidden().toggleStyle(.switch).disabled(!store.connectionState.isConnected)
            }
            PreferenceDivider()
            PreferenceRow(title: "IPv6", detail: "仅在代理节点支持 IPv6 出站时开启；关闭可避免浏览器 DoH 走 IPv6 导致连接失败。") {
                Toggle("IPv6", isOn: Binding(get: { store.coreConfig?.ipv6 == true },
                    set: { value in Task { await store.toggleIPv6(value) } }))
                    .labelsHidden().toggleStyle(.switch).disabled(!store.connectionState.isConnected)
            }
            PreferenceDivider()
            PreferenceRow(title: "终端代理命令", detail: "复制当前混合端口的 http_proxy / https_proxy / all_proxy 环境变量。") {
                Button("复制命令") { store.copyProxyEnvCommand() }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var nodePreferences: some View {
        @Bindable var monitor = store.nodeMonitor
        return PreferenceSection(title: "延迟测试", symbol: "bolt.fill", tint: .orange) {
            PreferenceRow(title: "自动监控关注的节点", detail: "每分钟通过节点请求下方地址，保留最近 24 小时的结果。关闭主窗口后仍会继续。") {
                Toggle("自动监控", isOn: $monitor.enabled).labelsHidden().toggleStyle(.switch)
            }
            PreferenceDivider()
            HStack(spacing: 10) {
                Text("测速地址").font(.body.weight(.medium))
                TextField("https://…", text: $draftURL).textFieldStyle(.roundedBorder).onSubmit(applyDelayURL)
                Button("应用", action: applyDelayURL)
                    .buttonStyle(.borderedProminent)
                    .disabled(draftURL == store.delayTestURL)
                Button("恢复默认") {
                    draftURL = "https://www.gstatic.com/generate_204"
                    applyDelayURL()
                }
                .buttonStyle(.bordered)
            }
            PreferenceDivider()
            PreferenceRow(title: "超时时间", detail: "节点页、菜单栏与悬浮胶囊共用。") {
                Stepper(value: $store.delayTimeoutMs, in: 1000...15000, step: 500) {
                    Text(String(format: "%.1f 秒", Double(store.delayTimeoutMs) / 1000)).monospacedDigit()
                }
            }
        }
    }

    private func applyDelayURL() {
        let trimmed = draftURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme), url.host?.isEmpty == false else {
            store.showToast("请输入有效的 HTTP 或 HTTPS 地址")
            return
        }
        draftURL = trimmed
        store.delayTestURL = trimmed
        store.showToast("已保存测速地址")
    }

    private var subscriptionPreferences: some View {
        @Bindable var preferences = store.startup
        return PreferenceSection(title: "策略组与订阅", symbol: "tray.full.fill", tint: .teal) {
            PreferenceRow(title: "始终显示 GLOBAL 策略组") {
                Toggle("始终显示 GLOBAL 策略组", isOn: $store.showGlobalGroup).labelsHidden().toggleStyle(.switch)
            }
            PreferenceDivider()
            PreferenceRow(title: "显示隐藏策略组") {
                Toggle("显示隐藏策略组", isOn: $store.showHiddenGroups).labelsHidden().toggleStyle(.switch)
            }
            PreferenceDivider()
            PreferenceRow(title: "自动更新订阅", detail: store.standalone
                          ? "仅更新允许自动更新的订阅。当前配置更新后会重载内核。"
                          : "兼容模式下，订阅更新由外部客户端管理。") {
                Toggle("自动更新订阅", isOn: $preferences.autoUpdates)
                    .labelsHidden().toggleStyle(.switch).disabled(!store.standalone)
            }
        }
    }

    private var about: some View {
        GlassCard(cornerRadius: 14, padding: 20) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 4) {
                    Text("VergeGlass \(version)").font(.title3.weight(.bold))
                    Text("内置 Mihomo v1.19.35   ·   Apple Silicon")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Link("GitHub", destination: URL(string: "https://github.com/Gurara-nya/VergeGlass")!)
                Button("许可证") {
                    if let root = Bundle.main.resourceURL {
                        NSWorkspace.shared.open(root.appendingPathComponent("Licenses"))
                    }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var maintenance: some View {
        PreferenceSection(title: "内核维护", symbol: "wrench.and.screwdriver", tint: .indigo) {
            PreferenceRow(title: "清理 FakeIP 缓存", detail: "清除内核保存的域名与虚拟地址映射。") {
                Button("清理缓存") { Task { await store.flushFakeIP() } }
                    .buttonStyle(.bordered)
                    .disabled(!store.connectionState.isConnected)
            }
            PreferenceDivider()
            PreferenceRow(title: "断开全部连接", detail: "会影响当前正在传输数据的应用。") {
                Button("全部断开", role: .destructive) { confirmDisconnect = true }
                    .buttonStyle(.bordered)
                    .disabled(!store.connectionState.isConnected)
            }
        }
    }

    private func syncFieldsFromStore() {
        selection = store.backendMode
        switch store.endpoint {
        case .unixSocket(let path):
            if path == CoreEndpoint.defaultClashVergeSocketPath {
                endpointMode = .autoSocket
            } else {
                endpointMode = .customSocket
            }
            customSocketPath = path
        case .http(let host, let port, let secret):
            endpointMode = .httpController
            httpHost = host
            httpPort = "\(port)"
            httpSecret = secret ?? ""
        }
    }

    private func applyEndpoint() {
        let endpoint: CoreEndpoint
        switch endpointMode {
        case .autoSocket: endpoint = .autoDetected
        case .customSocket:
            let path = customSocketPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard path.hasPrefix("/") else { store.showToast("请输入绝对路径"); return }
            endpoint = .unixSocket(path: path)
        case .httpController:
            let cleanHost = MihomoClient.formatHTTPHost(httpHost)
            guard let port = Int(httpPort.trimmingCharacters(in: .whitespaces)),
                  (1...65535).contains(port), !cleanHost.isEmpty else {
                store.showToast("请检查主机地址和端口号")
                return
            }
            httpHost = cleanHost
            endpoint = .http(host: cleanHost, port: port, secret: httpSecret.isEmpty ? nil : httpSecret)
        }
        Task { await store.changeBackend(.compatible, external: endpoint) }
    }
}

private struct StartupSettings: View {
    @Bindable var preferences: StartupPreferences
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        PreferenceSection(title: "启动与窗口", symbol: "power", tint: .blue) {
            PreferenceRow(title: "登录时启动", detail: "登录 macOS 后自动运行 VergeGlass。") {
                Toggle("登录时启动", isOn: Binding(
                    get: { preferences.wantsLogin },
                    set: { enabled in Task { await preferences.setLogin(enabled) } }
                )).labelsHidden().toggleStyle(.switch).disabled(preferences.changing)
            }
            if preferences.status == .requiresApproval || preferences.error != nil {
                HStack {
                    Text(preferences.error ?? "需要在系统设置中允许此登录项。")
                        .font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button("打开登录项", action: preferences.openLoginSettings)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(.top, 8)
            }
            PreferenceDivider()
            PreferenceRow(title: "启动时的窗口", detail: "静默时不弹出主窗口，菜单栏和已开启的胶囊仍可使用。") {
                Picker("启动时的窗口", selection: $preferences.quiet) {
                    ForEach(QuietLaunch.allCases) { launch in Text(launch.title).tag(launch) }
                }.labelsHidden().frame(width: 170)
            }
            PreferenceDivider()
            PreferenceRow(title: "记住上次页面", detail: "再次启动时回到上次浏览的页面，否则打开概览。") {
                Toggle("记住上次页面", isOn: $preferences.rememberPage).labelsHidden().toggleStyle(.switch)
            }
        }
        .onAppear { preferences.refresh() }
        .onChange(of: scenePhase) { _, state in if state == .active { preferences.refresh() } }
    }
}
