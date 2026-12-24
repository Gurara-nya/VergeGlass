import SwiftUI

struct MigrateButton: View {
    let store: AppStore
    @ViewState private var replacing = false

    var body: some View {
        Button {
            if store.profiles.isEmpty { migrate() } else { replacing = true }
        } label: {
            Label(store.migrationBusy ? "正在迁移…" : "从 Clash Verge 迁移", systemImage: "square.and.arrow.down")
        }
        .buttonStyle(.bordered)
        .disabled(!store.canChangeBackend || store.isTunEnabled || !store.canMigrate)
        .help(store.isTunEnabled ? "请先关闭内置 TUN" : "复制订阅和当前配置，原文件保持不变")
        .alert("重新迁移订阅和配置？", isPresented: $replacing) {
            Button("取消", role: .cancel) {}
            Button("备份并迁移", action: migrate)
        } message: {
            Text("将备份当前独立资料库，再用 Clash Verge 的资料替换它。原客户端的文件和网络设置保持不变。")
        }
    }

    private func migrate() { Task { await store.migrateFromClashVerge() } }
}

private struct HandoverButton: View {
    let store: AppStore
    @ViewState private var confirm = false

    var body: some View {
        Button("切换至内置 TUN") { confirm = true }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(!store.canChangeBackend || store.currentProfileUID == nil)
            .alert("将 TUN 切换到 VergeGlass？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("授权并切换") { Task { await store.handOverTun() } }
            } message: {
                Text("首次使用需授权后台服务。随后会退出 Clash Verge 并启动内置 TUN，网络可能短暂中断。原应用和订阅会保留。")
            }
    }
}

struct StandaloneBanner: View {
    let store: AppStore

    var body: some View {
        if store.migrationBusy || store.engineBusy || store.isTogglingTun {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(store.migrationBusy ? "正在复制订阅并验证配置…" : "正在切换内核服务…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.primary.opacity(0.04), in: .rect(cornerRadius: 11))
        } else if let error = store.operationError {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error).font(.callout).lineLimit(3)
                Spacer()
                Button("检查设置") { store.selectedDestination = .settings }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button {
                    store.dismissOperationError()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("关闭提示")
            }
            .padding(12)
            .background(.orange.opacity(0.08), in: .rect(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(.orange.opacity(0.24), lineWidth: 1)
            }
        } else if store.currentProfileUID == nil && store.connectionState.isConnected {
            HStack {
                Label("请选择一份配置以开始代理", systemImage: "tray.and.arrow.down").font(.callout)
                Spacer()
                if store.canMigrate { MigrateButton(store: store).controlSize(.small) }
                Button("订阅管理") { store.selectedDestination = .subscriptions }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 1)
            }
        } else if store.otherTunActive && !store.isTunEnabled {
            HStack(spacing: 10) {
                Image(systemName: "shield.lefthalf.filled").foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clash Verge 正在接管 TUN").font(.callout.weight(.semibold))
                    Text("内置内核独立运行，当前网络保持不变。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                HandoverButton(store: store)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(.teal.opacity(0.07), in: .rect(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(.teal.opacity(0.22), lineWidth: 1)
            }
        }
    }
}

struct StandaloneSettings: View {
    let store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("内置 Mihomo").font(.headline)
                    Text(store.coreConfig?.activePort.map { "本地混合端口 \(String($0)) · 仅本机控制" } ?? "正在准备内核")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("重启内核") { store.restartBackend() }
                    .buttonStyle(.bordered)
                    .disabled(!store.canChangeBackend)
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("独立资料库 · \(store.profiles.count) 个配置").font(.headline)
                    Text(store.migrationSummary ?? "迁移复制原始文件，后续编辑和删除仅影响独立副本。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    NSWorkspace.shared.open(StandalonePaths.root)
                } label: { Image(systemName: "folder") }
                .buttonStyle(.bordered)
                .help("打开独立资料库及迁移备份")
                if store.canMigrate { MigrateButton(store: store) }
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("TUN 后台服务").font(.headline)
                    Text(store.helperInstalled ? "当前版本已授权 · 退出时释放路由和 DNS" : "首次使用或应用更新后需管理员授权")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if store.helperInstalled {
                    Button("移除服务") { Task { await store.manageHelper(remove: true) } }
                        .buttonStyle(.bordered)
                        .disabled(store.isTunEnabled || !store.canChangeBackend)
                }
                Button(store.helperInstalled ? "修复服务" : "授权安装") { Task { await store.manageHelper() } }
                    .buttonStyle(.bordered)
                    .disabled(store.isTunEnabled || !store.canChangeBackend)
            }
            if store.otherTunActive && !store.isTunEnabled {
                HStack {
                    Label("Clash Verge 正在使用 TUN", systemImage: "shield.lefthalf.filled")
                        .font(.callout).foregroundStyle(.teal)
                    Spacer()
                    HandoverButton(store: store)
                }
            }
            if let error = store.operationError {
                HStack {
                    Text(error).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                    Spacer()
                    Button("清除") { store.dismissOperationError() }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task { await store.inspectNetwork() }
    }
}
