import AppKit
import SwiftUI

struct SubscriptionsView: View {
    @Bindable var store: AppStore

    @ViewState private var searchText = ""
    @ViewState private var showingImportSheet = false
    @ViewState private var editingProfile: SubscriptionProfile?
    @ViewState private var deletingProfile: SubscriptionProfile?
    @ReducedMotion private var reduceMotion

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
        let active = profiles.first { $0.uid == store.currentProfileUID }
        let others = profiles.filter { $0.uid != active?.uid }
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 14)

            if store.profiles.isEmpty {
                ContentUnavailableView {
                    Label("还没有订阅", systemImage: "tray")
                } description: {
                    Text("导入 Clash 或 Mihomo 订阅，或从现有资料库迁移。")
                } actions: {
                    HStack {
                        if store.standalone && store.canMigrate { MigrateButton(store: store) }
                        Button("导入订阅") { showingImportSheet = true }.buttonStyle(.borderedProminent)
                    }
                }
            } else if profiles.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let active {
                            card(active)
                                .id(active.uid)
                        }
                        if !others.isEmpty {
                            HStack(spacing: 8) {
                                Text(searchText.isEmpty ? (active == nil ? "所有配置" : "其他配置") : "匹配的配置")
                                    .font(.callout.weight(.semibold))
                                Text(verbatim: "\(others.count)").font(.caption.monospacedDigit())
                                Divider().frame(height: 11)
                                Text(store.standalone && store.startup.autoUpdates ? "按订阅周期更新" :
                                     (store.standalone ? "手动更新" : "由外部客户端管理"))
                                    .font(.caption)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 2)
                            .padding(.top, 2)

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                                ForEach(others) { profile in
                                    card(profile)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 2)
                    .padding(.bottom, 22)
                    .animation(reduceMotion ? nil : Motion.list, value: store.currentProfileUID)
                }
            }
        }
        .sheet(isPresented: $showingImportSheet) {
            SubscriptionEditor(store: store, profile: nil)
        }
        .sheet(item: $editingProfile) { profile in
            SubscriptionEditor(store: store, profile: profile)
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
            Text(store.standalone ? "将删除独立资料库中的此订阅，Clash Verge 原件保持不变。" : "将从 Clash Verge 资料库移除此订阅及文件，且不可撤销。")
        }
    }

    private var headerBar: some View {
        PageHeader {
            WorkspaceTitle(
                title: "订阅管理",
                detail: "\(store.profiles.count) 个配置  ·  \(store.standalone ? "独立资料库" : "与 Clash Verge 共享")"
            )
        } controls: {
            WorkspaceSearch(
                query: $searchText,
                prompt: "搜索名称或域名",
                focusTrigger: store.searchFocusTrigger
            )
            Button {
                Task { await store.updateAllRemoteProfiles() }
            } label: {
                HStack(spacing: 5) {
                    if store.isUpdatingAllProfiles {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.trianglehead.2.clockwise")
                    }
                    Text(store.isUpdatingAllProfiles ? "更新中…" : "全部更新")
                }
            }
            .buttonStyle(.bordered)
            .disabled(!store.canChangeBackend || !store.profiles.contains { $0.type == .remote })
            Button { showingImportSheet = true } label: {
                Label("导入订阅", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!store.canChangeBackend)
        }
    }

    private func card(_ profile: SubscriptionProfile) -> some View {
        SubscriptionCard(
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
            },
            locked: !store.canChangeBackend
        )
    }

    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter
    }()

    static func updatedTime(_ date: Date?) -> String {
        guard let date else { return "暂无更新记录" }
        return formatter.localizedString(for: date, relativeTo: Date()) + "更新"
    }
}

private struct SubscriptionCard: View {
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
    let locked: Bool

    private var busy: Bool { isUpdating || isActivating }
    private var accent: Color { isActive ? .accentColor : (profile.type == .remote ? .blue : .secondary) }

    var body: some View {
        VStack(alignment: .leading, spacing: isActive ? 14 : 11) {
            HStack(spacing: 10) {
                WorkspaceSymbol(
                    symbol: isActive ? "checkmark.seal.fill" : (profile.type == .remote ? "cloud.fill" : "doc.text.fill"),
                    color: accent,
                    size: isActive ? 38 : 32
                )
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(verbatim: profile.name)
                            .font(.system(size: isActive ? 15.5 : 13.5, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(profile.name)
                        if isActive { ProtocolTag(text: "当前配置", color: .accentColor).fixedSize() }
                    }
                    HStack(spacing: 5) {
                        Text(profile.type.displayTitle)
                        if let count = profile.nodeCount, count > 0 {
                            Text("·  \(count) 个节点")
                        }
                        if profile.useProxyForUpdate {
                            Image(systemName: "network").help("通过代理更新")
                        }
                        if isActive {
                            Text("·  \(SubscriptionsView.updatedTime(profile.updatedAt))")
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
                if isActive && profile.type == .remote { refresh }
                moreActions
            }
            .frame(height: isActive ? 40 : 34)

            QuotaMeter(profile: profile)
                .frame(height: 34)

            if !isActive {
                HStack(spacing: 8) {
                    Text(SubscriptionsView.updatedTime(profile.updatedAt))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    if profile.type == .remote { refresh }
                    Button(action: onActivate) {
                        if isActivating {
                            ProgressView().controlSize(.mini).frame(width: 44)
                        } else {
                            Text("启用").frame(minWidth: 34)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(locked || busy)
                }
                .frame(height: 24)
            }
        }
        .padding(isActive ? 16 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(WorkspaceTile(selected: isActive, radius: isActive ? 15 : 13))
        .contextMenu {
            if !isActive {
                Button("启用此配置", systemImage: "checkmark.circle", action: onActivate)
                    .disabled(locked || busy)
            }
            if profile.type == .remote {
                Button("更新订阅", systemImage: "arrow.clockwise", action: onUpdate)
                    .disabled(locked || busy)
            }
            Button("编辑配置", systemImage: "pencil", action: onEdit)
                .disabled(locked)
            if profile.type == .remote, profile.url != nil {
                Button("复制订阅链接", systemImage: "doc.on.doc", action: onCopyURL)
            }
            Button("在 Finder 中显示", systemImage: "folder", action: onRevealFile)
            Divider()
            Button("删除配置", systemImage: "trash", role: .destructive, action: onDelete)
                .disabled(isActive || locked)
        }
    }

    private var refresh: some View {
        Button(action: onUpdate) {
            HStack(spacing: 5) {
                if isUpdating {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
                if isActive { Text(isUpdating ? "更新中…" : "更新并重载") }
            }
        }
        .controlSize(isActive ? .regular : .small)
        .buttonStyle(.bordered)
        .fixedSize()
        .disabled(busy || locked)
        .help(isActive ? "更新当前订阅并重载内核" : "更新此订阅")
        .accessibilityLabel("更新订阅")
    }

    private var moreActions: some View {
        Menu {
            Button("编辑配置", systemImage: "pencil", action: onEdit).disabled(locked)
            if profile.type == .remote {
                Button("复制订阅链接", systemImage: "doc.on.doc", action: onCopyURL)
                    .disabled(profile.url == nil)
            }
            Button("在 Finder 中显示", systemImage: "folder", action: onRevealFile)
            Divider()
            Button("删除配置", systemImage: "trash", role: .destructive, action: onDelete)
                .disabled(isActive || locked)
        } label: {
            Image(systemName: "ellipsis").font(.callout.weight(.semibold))
                .frame(width: 24, height: 24)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 26)
        .accessibilityLabel("更多操作")
    }
}

private struct QuotaMeter: View {
    let profile: SubscriptionProfile
    @ReducedMotion private var reduceMotion

    var body: some View {
        let info = profile.userInfo
        let fraction = info?.usageFraction ?? 0
        let hasQuota = (info?.total ?? 0) > 0
        let barColor: Color = fraction >= 0.9 ? .orange : .accentColor
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                if let info, hasQuota {
                    Text(verbatim: "\(ByteFormat.bytes(info.used)) / \(ByteFormat.bytes(info.total))")
                        .fontWeight(.medium).minimumScaleFactor(0.82)
                        .help("已用 \(Int(fraction * 100))% · 剩余 \(ByteFormat.bytes(info.remaining))")
                } else {
                    Label(profile.type == .local ? profile.file : "未提供流量配额",
                          systemImage: profile.type == .local ? "doc.text" : "chart.bar")
                        .truncationMode(.middle).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(expiryLabel)
                    .foregroundStyle((info?.daysUntilExpire ?? 99) <= 7 ? Color.orange : .secondary)
                    .fixedSize()
            }
            .font(.caption.monospacedDigit())
            .lineLimit(1)

            GeometryReader { geo in
                Capsule()
                    .fill(.primary.opacity(0.07))
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(barColor)
                            .frame(width: fraction > 0 ? max(3, geo.size.width * fraction) : 0)
                            .animation(reduceMotion ? nil : Motion.morph, value: fraction)
                    }
            }
            .frame(height: 4.5)
            .opacity(hasQuota ? 1 : 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var expiryLabel: String {
        guard let days = profile.userInfo?.daysUntilExpire else { return profile.type == .local ? "" : "到期未知" }
        if days < 0 || (profile.userInfo?.expire ?? .infinity) <= Date().timeIntervalSince1970 { return "已过期" }
        return days == 0 ? "今日到期" : "剩余 \(days) 天"
    }
}

// MARK: - Import and edit

private struct SubscriptionEditor: View {
    let store: AppStore
    let profile: SubscriptionProfile?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name = ""
    @ViewState private var urlString = ""
    @ViewState private var interval = 1440
    @ViewState private var automatic = true
    @ViewState private var useProxy = false
    @ViewState private var activate = true
    @ViewState private var revealURL = false
    @ViewState private var saving = false
    @ViewState private var message: String?

    private var isRemote: Bool { profile?.type != .local }
    private var intervals: [Int] { Array(Set([15, 30, 60, 360, 720, 1440, 10080, interval])).sorted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 11) {
                WorkspaceSymbol(symbol: profile == nil ? "square.and.arrow.down" : "pencil")
                Text(profile == nil ? "导入订阅" : "编辑配置").font(.title3.weight(.bold))
                Spacer()
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("配置名称").fontWeight(.medium)
                TextField(profile == nil ? "留空则自动识别" : "配置名称", text: $name)
                    .textFieldStyle(.roundedBorder)
            }
            if isRemote {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("订阅链接").fontWeight(.medium)
                        Spacer()
                        Button {
                            if let value = NSPasteboard.general.string(forType: .string) {
                                urlString = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        } label: { Label("粘贴", systemImage: "doc.on.clipboard") }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                    HStack {
                        Group {
                            if revealURL { TextField("https://…", text: $urlString) }
                            else { SecureField("https://…", text: $urlString) }
                        }.textFieldStyle(.roundedBorder)
                        Button { revealURL.toggle() } label: {
                            Image(systemName: revealURL ? "eye.slash" : "eye")
                                .frame(width: 21)
                        }
                        .buttonStyle(.plain)
                        .help(revealURL ? "隐藏链接" : "显示链接")
                    }
                }
                VStack(spacing: 12) {
                    HStack {
                        Text("更新周期")
                        Spacer()
                        Picker("更新周期", selection: $interval) {
                            ForEach(intervals, id: \.self) { minutes in
                                Text(Self.intervalTitle(minutes)).tag(minutes)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 140)
                    }
                    if profile != nil {
                        line("允许自动更新", isOn: $automatic)
                    } else {
                        line("导入后立即启用", isOn: $activate)
                    }
                    line("更新时优先使用本机代理", isOn: $useProxy)
                }
                .padding(14)
                .background(.primary.opacity(0.04), in: .rect(cornerRadius: 11))
                if store.standalone && !store.startup.autoUpdates && automatic {
                    Text("自动更新已全局关闭，可在「设置 → 节点与订阅」开启。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let message {
                Text(message)
                    .foregroundStyle(.red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if saving {
                    ProgressView().controlSize(.small)
                    Text(profile == nil ? "正在下载并校验…" : "正在保存…").font(.callout)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered)
                Button(profile == nil ? "导入订阅" : "保存修改") { Task { await save() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isRemote && urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 468)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .onAppear {
            guard let profile else { return }
            name = profile.name
            urlString = profile.url ?? ""
            interval = profile.updateIntervalMinutes
            automatic = profile.allowAutoUpdate
            useProxy = profile.useProxyForUpdate
        }
    }

    private func line(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    static func intervalTitle(_ minutes: Int) -> String {
        if minutes.isMultiple(of: 1440) { return "\(minutes / 1440) 天" }
        if minutes.isMultiple(of: 60) { return "\(minutes / 60) 小时" }
        return "\(minutes) 分钟"
    }

    private func save() async {
        guard !saving else { return }
        if isRemote {
            let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false else {
                message = "请填写有效的 HTTP 或 HTTPS 订阅链接。"
                return
            }
        }
        saving = true
        defer { saving = false }
        do {
            if let profile {
                try await store.editProfile(uid: profile.uid, name: name, url: isRemote ? urlString : nil,
                                            updateIntervalMinutes: interval, allowAutoUpdate: automatic,
                                            useProxyForUpdate: useProxy)
            } else {
                _ = try await store.importRemoteProfile(name: name.isEmpty ? nil : name, url: urlString,
                    updateIntervalMinutes: interval, useProxy: useProxy, activateImmediately: activate)
            }
            dismiss()
        } catch {
            let detail = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            message = detail.isEmpty
                ? (profile == nil ? "导入失败，请检查订阅格式、地址和网络连接。" : "保存失败，请检查配置和资料库。")
                : detail
        }
    }
}
