import SwiftUI

private enum EndpointMode: String, CaseIterable, Identifiable {
    case autoSocket = "自动检测 Clash Verge Socket"
    case customSocket = "自定义 Unix Socket"
    case httpController = "HTTP External Controller"
    var id: String { rawValue }
}

struct SettingsView: View {
    @Bindable var store: AppStore

    @ViewState private var endpointMode: EndpointMode = .autoSocket
    @ViewState private var customSocketPath: String = CoreEndpoint.defaultClashVergeSocketPath
    @ViewState private var httpHost: String = "127.0.0.1"
    @ViewState private var httpPort: String = "9097"
    @ViewState private var httpSecret: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("设置与偏好")
                    .font(.system(size: 26, weight: .bold, design: .rounded))

                menuBarAndHUDCard
                backendConnectionCard
                coreOptionsCard
                aboutCard
            }
            .padding(22)
        }
        .scrollContentBackground(.hidden)
        .onAppear(perform: syncFieldsFromStore)
    }

    // MARK: - Menu Bar & Floating HUD

    private var menuBarAndHUDCard: some View {
        GlassCard(cornerRadius: 22, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                Label("菜单栏网速与悬浮胶囊", systemImage: "menubar.rectangle")
                    .font(.headline)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("菜单栏显示样式")
                            .font(.subheadline.weight(.medium))
                        Text("可只显示图标，也可完全隐藏菜单栏项目。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("菜单栏显示样式", selection: $store.menuBarStyle) {
                        ForEach(MenuBarStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: 205)
                }

                Divider().opacity(0.3)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("桌面悬浮网速胶囊")
                            .font(.subheadline.weight(.medium))
                        Text("点击节点名切换或测速，拖动网速区至屏幕边缘可自动隐藏。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("桌面悬浮网速胶囊", isOn: $store.showFloatingHUD)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
        }
    }

    // MARK: - Backend Connection

    private var backendConnectionCard: some View {
        GlassCard(cornerRadius: 22, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Clash Verge / Mihomo 后端连接", systemImage: "cable.connector.horizontal")
                        .font(.headline)
                    Spacer()
                    ConnectionStatusBadge(state: store.connectionState)
                }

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
                            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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

                HStack {
                    Button {
                        applyEndpoint()
                    } label: {
                        Label("应用并重新连接", systemImage: "arrow.trianglehead.2.clockwise")
                    }
                    .buttonStyle(.glassProminent)

                    Button {
                        Task { await store.refreshAll() }
                    } label: {
                        Label("立即刷新数据", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }

    // MARK: - Core Options

    private var coreOptionsCard: some View {
        GlassCard(cornerRadius: 22, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                Label("内核与测速配置", systemImage: "cpu")
                    .font(.headline)

                HStack(spacing: 12) {
                    Text("测速 URL")
                        .font(.subheadline)
                        .frame(width: 90, alignment: .leading)
                    TextField("https://www.gstatic.com/generate_204", text: $store.delayTestURL)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 12) {
                    Text("超时时间")
                        .font(.subheadline)
                        .frame(width: 90, alignment: .leading)
                    Stepper("\(store.delayTimeoutMs) ms", value: $store.delayTimeoutMs, in: 1000...15000, step: 500)
                        .monospacedDigit()
                }

                Divider().opacity(0.3)

                HStack(spacing: 24) {
                    Toggle("局域网共享 (Allow LAN)", isOn: Binding(
                        get: { store.coreConfig?.allowLan ?? false },
                        set: { val in Task { await store.toggleAllowLan(val) } }
                    ))
                    .toggleStyle(.switch)

                    Toggle("IPv6 支持", isOn: Binding(
                        get: { store.coreConfig?.ipv6 ?? false },
                        set: { val in Task { await store.toggleIPv6(val) } }
                    ))
                    .toggleStyle(.switch)
                }

                HStack(spacing: 24) {
                    Toggle("始终显示 GLOBAL 策略组", isOn: $store.showGlobalGroup)
                        .toggleStyle(.checkbox)
                    Toggle("显示隐藏策略组", isOn: $store.showHiddenGroups)
                        .toggleStyle(.checkbox)
                }

                Divider().opacity(0.3)

                HStack(spacing: 10) {
                    Button {
                        Task { await store.flushFakeIP() }
                    } label: {
                        Label("清理 FakeIP 缓存", systemImage: "sparkles.rectangle.stack")
                    }
                    .buttonStyle(.glass)

                    Button(role: .destructive) {
                        Task { await store.closeAllConnections() }
                    } label: {
                        Label("断开全部活跃连接", systemImage: "xmark.octagon")
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }

    private var aboutCard: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return GlassCard(cornerRadius: 22, padding: 18) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text("VergeGlass \(version ?? "")").font(.headline)
                    Text("使用正在运行的 Mihomo 内核。关闭主窗口后，网速监控仍可在后台运行。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    // MARK: - Helpers

    private func syncFieldsFromStore() {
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
        switch endpointMode {
        case .autoSocket:
            store.endpoint = .autoDetected
            store.showToast("已切换至自动检测 Clash Verge Socket")
        case .customSocket:
            let trimmed = customSocketPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            store.endpoint = .unixSocket(path: trimmed)
            store.showToast("正在连接自定义 Socket…")
        case .httpController:
            let portNum = Int(httpPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 9097
            let secretVal = httpSecret.isEmpty ? nil : httpSecret
            store.endpoint = .http(host: httpHost.trimmingCharacters(in: .whitespacesAndNewlines), port: portNum, secret: secretVal)
            store.showToast("正在连接 HTTP Controller…")
        }
    }
}
