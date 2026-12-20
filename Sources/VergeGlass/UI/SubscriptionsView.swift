import AppKit
import SwiftUI

struct SubscriptionsView: View {
    @Bindable var store: AppStore

    @ViewState private var searchText = ""
    @ViewState private var showingImportSheet = false
    @ViewState private var editingProfile: SubscriptionProfile?
    @ViewState private var deletingProfile: SubscriptionProfile?

    private var filteredProfiles: [SubscriptionProfile] {
        guard !searchText.isEmpty else { return store.profiles }
        return store.profiles.filter { profile in
            profile.name.localizedCaseInsensitiveContains(searchText)
                || (profile.url?.localizedCaseInsensitiveContains(searchText) ?? false)
                || profile.uid.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        let profiles = filteredProfiles
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 12)

            if store.profiles.isEmpty {
                emptyState
            } else if profiles.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        if let active = store.activeProfile, searchText.isEmpty {
                            activeHeroCard(active)
                        }

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 286), spacing: 14)],
                            spacing: 14
                        ) {
                            ForEach(profiles) { profile in
                                SubscriptionGlassCard(
                                    profile: profile,
                                    isActive: profile.uid == store.currentProfileUID,
                                    isUpdating: store.updatingProfileUIDs.contains(profile.uid),
                                    isActivating: store.activatingProfileUID == profile.uid,
                                    onActivate: {
                                        Task { await store.activateProfile(uid: profile.uid) }
                                    },
                                    onUpdate: {
                                        Task { await store.updateProfile(uid: profile.uid) }
                                    },
                                    onEdit: {
                                        editingProfile = profile
                                    },
                                    onCopyURL: {
                                        if let url = profile.url {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(url, forType: .string)
                                            store.showToast("已复制订阅链接")
                                        }
                                    },
                                    onRevealFile: {
                                        store.revealProfileInFinder(profile)
                                    },
                                    onDelete: {
                                        deletingProfile = profile
                                    }
                                )
                            }
                        }
                        .animation(Motion.morph, value: profiles.map(\.uid))
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 24)
                }
                .scrollContentBackground(.hidden)
            }
        }
        .sheet(isPresented: $showingImportSheet) {
            ImportSubscriptionSheet(store: store)
        }
        .sheet(item: $editingProfile) { profile in
            EditSubscriptionSheet(store: store, profile: profile)
        }
        .alert(
            "删除订阅「\(deletingProfile?.name ?? "")」？",
            isPresented: Binding(
                get: { deletingProfile != nil },
                set: { if !$0 { deletingProfile = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                deletingProfile = nil
            }
            Button("删除", role: .destructive) {
                if let target = deletingProfile {
                    Task { await store.deleteProfile(uid: target.uid) }
                }
                deletingProfile = nil
            }
        } message: {
            Text("该操作会同步从 Clash Verge 的 profiles.yaml 与本地目录移除此订阅文件，且不可撤销。")
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        PageHeader {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("订阅管理")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                    ProtocolTag(text: "\(store.profiles.count) 个配置", color: .blue)
                }
                Text("与 Clash Verge 共享订阅和当前配置")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } controls: {
            TextField("搜索订阅名称 / 域名…", text: $searchText)
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(width: 190)
                .glassEffect(.regular, in: Capsule())

            Button {
                Task { await store.updateAllRemoteProfiles() }
            } label: {
                Label {
                    Text(store.isUpdatingAllProfiles ? "更新中…" : "全部更新")
                } icon: {
                    Image(systemName: "arrow.trianglehead.2.clockwise")
                        .symbolEffect(.rotate, options: .repeating, isActive: store.isUpdatingAllProfiles)
                }
            }
            .buttonStyle(.glass)
            .disabled(store.isUpdatingAllProfiles || store.profiles.isEmpty)

            Button {
                showingImportSheet = true
            } label: {
                Label("导入订阅", systemImage: "plus")
            }
            .buttonStyle(.glassProminent)
        }
    }

    // MARK: - Active Hero Banner

    private func activeHeroCard(_ profile: SubscriptionProfile) -> some View {
        let isBusy = store.updatingProfileUIDs.contains(profile.uid) || store.activatingProfileUID == profile.uid
        return GlassCard(cornerRadius: 24, padding: 20, tint: .accentColor.opacity(0.10)) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.accentColor.opacity(0.18))
                            .frame(width: 44, height: 44)
                        Image(systemName: "checkmark.seal.fill")
                            .font(.title2)
                            .foregroundStyle(Color.accentColor)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(profile.name)
                                .font(.title3.weight(.bold))
                                .lineLimit(1)
                                .help(profile.name)
                            ProtocolTag(text: "当前运行", color: .green)
                            if let count = profile.nodeCount, count > 0 {
                                ProtocolTag(text: "\(count) 节点", color: .cyan)
                            }
                        }
                        Text("上次更新：\(Self.formatUpdatedTime(profile.updatedAt)) · \(profile.type.displayTitle)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if profile.type == .remote {
                        Button {
                            Task { await store.updateProfile(uid: profile.uid) }
                        } label: {
                            Label {
                                Text(isBusy ? "更新并重载中…" : "更新并热重载")
                            } icon: {
                                Image(systemName: "arrow.clockwise")
                                    .symbolEffect(.rotate, options: .repeating, isActive: isBusy)
                            }
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(isBusy)
                    }
                }

                if let info = profile.userInfo, info.total > 0 {
                    QuotaProgressBar(userInfo: info)
                }
            }
        }
        .overlay {
            LiquidShimmerOverlay(isActive: isBusy, cornerRadius: 24)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            ContentUnavailableView(
                "尚未导入订阅配置",
                systemImage: "tray",
                description: Text("点击右上角「导入订阅」粘贴 Clash 订阅地址即可使用。")
            )
            Button {
                showingImportSheet = true
            } label: {
                Label("导入第一个订阅", systemImage: "plus")
            }
            .buttonStyle(.glassProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter
    }()

    static func formatUpdatedTime(_ date: Date?) -> String {
        guard let date else { return "未知" }
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Subscription Glass Card

private struct SubscriptionGlassCard: View {
    let profile: SubscriptionProfile
    let isActive: Bool
    let isUpdating: Bool
    let isActivating: Bool
    let onActivate: () -> Void
    let onUpdate: () -> Void
    let onEdit: () -> Void
    let onCopyURL: () -> Void
    let onRevealFile: () -> Void
    let onDelete: () -> Void

    @ViewState private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isBusy: Bool { isUpdating || isActivating }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(profile.name)
                            .font(.headline)
                            .lineLimit(1)

                        if isActive {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                                .symbolEffect(.bounce, value: isActive)
                        }
                    }

                    HStack(spacing: 6) {
                        ProtocolTag(text: profile.type.displayTitle, color: profile.type == .remote ? .blue : .orange)
                        if let count = profile.nodeCount, count > 0 {
                            ProtocolTag(text: "\(count) 节点", color: .teal)
                        }
                        if profile.useProxyForUpdate {
                            ProtocolTag(text: "代理更新", color: .purple)
                        }
                    }
                }

                Spacer()

                Menu {
                    if profile.type == .remote {
                        Button("立即更新订阅", systemImage: "arrow.clockwise", action: onUpdate)
                        Button("复制订阅链接", systemImage: "doc.on.doc", action: onCopyURL)
                    }
                    Button("编辑配置信息", systemImage: "pencil", action: onEdit)
                    Button("在 Finder 中显示 YAML", systemImage: "folder", action: onRevealFile)
                    Divider()
                    Button("删除订阅", systemImage: "trash", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 26, height: 26)
            }

            if let info = profile.userInfo, info.total > 0 {
                QuotaProgressBar(userInfo: info)
            } else {
                Text(profile.url.flatMap { URL(string: $0)?.host } ?? profile.file)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.vertical, 6)
            }

            HStack(spacing: 8) {
                Text("更新：\(SubscriptionsView.formatUpdatedTime(profile.updatedAt))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Spacer()

                if profile.type == .remote {
                    Button(action: onUpdate) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .symbolEffect(.rotate, options: .repeating, isActive: isUpdating)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(isBusy)
                    .help("更新此订阅")
                }

                Button(action: onActivate) {
                    if isActivating {
                        Label("加载中…", systemImage: "hourglass")
                            .font(.caption.weight(.semibold))
                    } else if isActive {
                        Label("已启用", systemImage: "checkmark")
                            .font(.caption.weight(.semibold))
                    } else {
                        Text("启用")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .disabled(isBusy)
            }
        }
        .padding(16)
        .frame(minHeight: 146, alignment: .topLeading)
        .glassEffect(
            isActive
                ? .regular.tint(.accentColor.opacity(0.22)).interactive()
                : (isHovering ? .regular.tint(.primary.opacity(0.05)).interactive() : .regular.interactive()),
            in: shape
        )
        .overlay {
            LiquidShimmerOverlay(isActive: isBusy, cornerRadius: 20)
        }
        .overlay {
            shape.strokeBorder(
                Color.accentColor.opacity(isActive ? 0.58 : (isHovering ? 0.18 : 0)),
                lineWidth: isActive ? 1.3 : 0.8
            )
        }
        .scaleEffect(isHovering && !reduceMotion ? 1.006 : 1.0)
        .shadow(
            color: isActive ? Color.accentColor.opacity(0.15) : .black.opacity(isHovering ? 0.10 : 0.03),
            radius: isHovering || isActive ? 14 : 5,
            y: isHovering ? 5 : 2
        )
        .animation(Motion.hover, value: isHovering)
        .animation(Motion.bouncy, value: isActive)
        .onHover { isHovering = $0 }
    }
}

// MARK: - Subscription Traffic Quota Progress Bar

private struct QuotaProgressBar: View {
    let userInfo: SubscriptionUserInfo

    private var barColors: [Color] {
        if userInfo.usageFraction > 0.88 {
            return [.orange, .red]
        } else if userInfo.usageFraction > 0.65 {
            return [.cyan, .orange]
        }
        return [.cyan, .blue, .indigo]
    }

    private var expiryLabel: String {
        guard let days = userInfo.daysUntilExpire else { return "长期有效" }
        if days < 0 { return "已过期" }
        if days == 0 { return "今日到期" }
        return "剩余 \(days) 天"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: "已用 \(ByteFormat.bytes(userInfo.used)) / \(ByteFormat.bytes(userInfo.total))")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(.primary.opacity(0.88))
                Spacer()
                Text(verbatim: expiryLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle((userInfo.daysUntilExpire ?? 99) <= 7 ? .orange : .secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.primary.opacity(0.08))
                    Capsule()
                        .fill(LinearGradient(colors: barColors, startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(6, geo.size.width * userInfo.usageFraction))
                        .animation(.smooth(duration: 0.5), value: userInfo.usageFraction)
                }
            }
            .frame(height: 5)
        }
    }
}

// MARK: - Import Remote Subscription Sheet

private struct ImportSubscriptionSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @ViewState private var name = ""
    @ViewState private var urlString = ""
    @ViewState private var updateIntervalHours = 24
    @ViewState private var useProxy = false
    @ViewState private var activateImmediately = true
    @ViewState private var isImporting = false
    @ViewState private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("导入远程订阅", systemImage: "link.badge.plus")
                    .font(.title3.weight(.bold))
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("订阅链接 (Clash / Mihomo YAML)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        if let str = NSPasteboard.general.string(forType: .string) {
                            urlString = str.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } label: {
                        Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                            .font(.caption2)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)
                }

                TextField("https://example.com/api/v1/client/subscribe?token=...", text: $urlString)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("配置名称（留空则自动从订阅头提取）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("例如：主力机场 / 日本专线", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 16) {
                Picker("更新周期", selection: $updateIntervalHours) {
                    Text("1 小时").tag(1)
                    Text("6 小时").tag(6)
                    Text("12 小时").tag(12)
                    Text("24 小时").tag(24)
                    Text("7 天").tag(168)
                }
                .pickerStyle(.menu)
                .frame(width: 170)

                Spacer()

                Toggle("优先走代理拉取", isOn: $useProxy)
                    .toggleStyle(.checkbox)
            }

            Toggle("导入成功后立即启用并热重载内核", isOn: $activateImmediately)
                .toggleStyle(.switch)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack {
                Spacer()
                Button {
                    Task { await performImport() }
                } label: {
                    if isImporting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("拉取并校验中…")
                        }
                    } else {
                        Label("拉取并导入", systemImage: "arrow.down.circle.fill")
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(isImporting || urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 480)
    }

    private func performImport() async {
        isImporting = true
        errorMessage = nil
        defer { isImporting = false }

        do {
            _ = try await store.importRemoteProfile(
                name: name.isEmpty ? nil : name,
                url: urlString,
                updateIntervalMinutes: updateIntervalHours * 60,
                useProxy: useProxy,
                activateImmediately: activateImmediately
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Edit Subscription Sheet

private struct EditSubscriptionSheet: View {
    @Bindable var store: AppStore
    let profile: SubscriptionProfile
    @Environment(\.dismiss) private var dismiss

    @ViewState private var name: String = ""
    @ViewState private var urlString: String = ""
    @ViewState private var updateIntervalHours: Int = 24
    @ViewState private var allowAutoUpdate: Bool = true
    @ViewState private var useProxyForUpdate: Bool = false
    @ViewState private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("编辑订阅设置", systemImage: "pencil.circle.fill")
                    .font(.title3.weight(.bold))
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("名称")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("订阅名称", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            if profile.type == .remote {
                VStack(alignment: .leading, spacing: 6) {
                    Text("订阅链接")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextField("https://...", text: $urlString)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 16) {
                    Picker("更新周期", selection: $updateIntervalHours) {
                        Text("1 小时").tag(1)
                        Text("6 小时").tag(6)
                        Text("12 小时").tag(12)
                        Text("24 小时").tag(24)
                        Text("7 天").tag(168)
                    }
                    .pickerStyle(.menu)
                    .frame(width: 170)

                    Spacer()

                    Toggle("允许自动更新", isOn: $allowAutoUpdate)
                        .toggleStyle(.checkbox)
                }

                Toggle("更新时优先使用本机代理端口拉取", isOn: $useProxyForUpdate)
                    .toggleStyle(.switch)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("保存修改") {
                    Task {
                        do {
                            try await store.editProfile(
                                uid: profile.uid,
                                name: name,
                                url: profile.type == .remote ? urlString : nil,
                                updateIntervalMinutes: updateIntervalHours * 60,
                                allowAutoUpdate: allowAutoUpdate,
                                useProxyForUpdate: useProxyForUpdate
                            )
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.glassProminent)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onAppear {
            name = profile.name
            urlString = profile.url ?? ""
            updateIntervalHours = max(1, profile.updateIntervalMinutes / 60)
            allowAutoUpdate = profile.allowAutoUpdate
            useProxyForUpdate = profile.useProxyForUpdate
        }
    }
}
