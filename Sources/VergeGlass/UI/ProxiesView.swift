import SwiftUI

private enum ProxySortOrder: String, CaseIterable, Identifiable {
    case original = "默认顺序"
    case latency = "延迟从低到高"
    case name = "名称排序"
    var id: String { rawValue }
}

struct ProxiesView: View {
    @Bindable var store: AppStore

    @ViewState private var selectedGroupName: String?
    @ViewState private var searchText: String = ""
    @ViewState private var sortOrder: ProxySortOrder = .original
    @ViewState private var onlyHealthy: Bool = false
    @Namespace private var groupNS

    private var activeGroup: ProxyItem? {
        if let name = selectedGroupName, let match = store.orderedGroups.first(where: { $0.name == name }) {
            return match
        }
        return store.primaryGroup ?? store.orderedGroups.first
    }

    private func filteredNodes(for group: ProxyItem) -> [String] {
        let raw = group.all ?? []
        let filtered = !onlyHealthy && searchText.isEmpty ? raw : raw.filter { name in
            if !searchText.isEmpty && !name.localizedCaseInsensitiveContains(searchText) {
                return false
            }
            if onlyHealthy {
                if let delay = store.effectiveDelay(for: name), delay < 0 {
                    return false
                }
            }
            return true
        }

        switch sortOrder {
        case .original:
            return filtered
        case .name:
            return filtered.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        case .latency:
            return filtered.map { name in
                let rank = store.effectiveDelay(for: name).map { $0 > 0 ? $0 : Int.max } ?? (Int.max - 1)
                return (name: name, rank: rank)
            }.sorted {
                if $0.rank != $1.rank { return $0.rank < $1.rank }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }.map(\.name)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topControlHeader
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 12)

            if let group = activeGroup {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        groupActionStrip(group: group)
                        nodesGrid(group: group)
                    }
                    .id(group.name)
                    .transition(
                        .asymmetric(
                            insertion: .opacity.combined(with: .offset(y: 8)),
                            removal: .opacity
                        )
                    )
                    .padding(.horizontal, 22)
                    .padding(.bottom, 24)
                }
                .animation(Motion.morph, value: group.name)
                .scrollContentBackground(.hidden)
            } else {
                ContentUnavailableView(
                    "暂无可用策略组",
                    systemImage: "network.slash",
                    description: Text("请确认 Clash Verge 已加载订阅配置。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Group Selector & Filters

    private var topControlHeader: some View {
        let selectedName = activeGroup?.name
        return VStack(alignment: .leading, spacing: 12) {
            PageHeader {
                Text("代理节点")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
            } controls: {
                TextField("筛选节点…", text: $searchText)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(width: 180)
                    .glassEffect(.regular, in: Capsule())

                Picker("排序", selection: $sortOrder) {
                    ForEach(ProxySortOrder.allCases) { order in
                        Text(order.rawValue).tag(order)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 130)
                .help("排序方式")

                Toggle("隐藏超时", isOn: $onlyHealthy)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }

            if !store.orderedGroups.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(store.orderedGroups) { group in
                                let isSelected = selectedName == group.name
                                Button {
                                    withAnimation(Motion.bouncy) {
                                        selectedGroupName = group.name
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 5) {
                                            Text(group.name)
                                                .font(.subheadline.weight(.semibold))
                                            ProtocolTag(text: group.type, color: isSelected ? .accentColor : .secondary)
                                        }
                                        if let now = group.now {
                                            Text(now)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .contentTransition(.interpolate)
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background {
                                        if isSelected {
                                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                .fill(Color.accentColor.opacity(0.18))
                                                .matchedGeometryEffect(id: "active-group-tab", in: groupNS)
                                        }
                                    }
                                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .buttonStyle(TactileCardButtonStyle())
                                .glassEffect(
                                    isSelected
                                        ? .regular.tint(.accentColor.opacity(0.22)).interactive()
                                        : .regular.interactive(),
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                                )
                                .glassEffectID(group.name, in: groupNS)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .animation(Motion.bouncy, value: selectedName)
            }
        }
    }

    // MARK: - Group Action Strip

    private func groupActionStrip(group: ProxyItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(group.name)
                        .lineLimit(1)
                        .font(.headline)
                    Text("· 共 \(group.all?.count ?? 0) 个节点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let now = group.now {
                    let leaf = store.resolveLeafNodeName(startingFrom: now)
                    Text(leaf == now ? "当前选中：\(now)" : "当前链路：\(now) → \(leaf)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(leaf)
                        .contentTransition(.interpolate)
                }
            }

            Spacer()

            Button {
                Task { await store.testGroupDelays(group: group) }
            } label: {
                Label {
                    Text(store.isTestingGroup ? "测速中…" : "全部测速")
                        .contentTransition(.interpolate)
                } icon: {
                    Image(systemName: "bolt.fill")
                        .symbolEffect(.pulse, options: .repeating, isActive: store.isTestingGroup)
                }
            }
            .buttonStyle(.glass)
            .disabled(store.isTestingGroup)

            if group.canManuallySelect {
                Button {
                    Task { await store.autoSelectFastest(in: group) }
                } label: {
                    Label {
                        Text("自动优选最快")
                    } icon: {
                        Image(systemName: "sparkles")
                            .symbolEffect(.bounce, value: store.isTestingGroup)
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(store.isTestingGroup)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            LiquidShimmerOverlay(isActive: store.isTestingGroup, cornerRadius: 18)
        }
    }

    // MARK: - Node Cards Grid

    private func nodesGrid(group: ProxyItem) -> some View {
        let nodes = filteredNodes(for: group)
        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 218), spacing: 12)],
            spacing: 12
        ) {
            ForEach(nodes, id: \.self) { nodeName in
                let item = store.proxies[nodeName]
                let isSelected = group.now == nodeName
                let delay = store.effectiveDelay(for: nodeName)
                let isTesting = store.testingProxies.contains(nodeName)

                NodeGlassCard(
                    name: nodeName,
                    item: item,
                    isSelected: isSelected,
                    canSelect: group.canManuallySelect,
                    delay: delay,
                    isTesting: isTesting,
                    onSelect: {
                        guard group.canManuallySelect else { return }
                        Task { await store.selectProxy(group: group.name, proxy: nodeName) }
                    },
                    onTestDelay: {
                        Task { await store.testDelay(for: nodeName) }
                    }
                )
            }
        }
        .animation(store.isTestingGroup ? nil : Motion.list, value: nodes)
        .frame(minHeight: nodes.isEmpty ? 180 : nil)
        .overlay {
            if nodes.isEmpty { ContentUnavailableView("没有匹配的节点", systemImage: "magnifyingglass") }
        }
        .animation(Motion.bouncy, value: group.now)
    }
}

private struct NodeGlassCard: View {
    let name: String
    let item: ProxyItem?
    let isSelected: Bool
    let canSelect: Bool
    let delay: Int?
    let isTesting: Bool
    let onSelect: () -> Void
    let onTestDelay: () -> Void

    @ViewState private var isHovering = false
    @ViewState private var isPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Text(name)
                    .font(.subheadline.weight(isSelected ? .bold : .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 4)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .font(.body)
                        .symbolEffect(.bounce, value: isSelected)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                if let type = item?.type {
                    ProtocolTag(text: type, color: protocolColor(type))
                }
                if item?.udp == true {
                    ProtocolTag(text: "UDP", color: .teal)
                }
                Spacer()
                if item?.isBuiltInPolicy != true {
                    DelayBadge(delay: delay, isTesting: isTesting, onTap: onTestDelay)
                }
            }
        }
        .padding(14)
        .frame(minHeight: 88, alignment: .topLeading)
        .contentShape(shape)
        .onTapGesture {
            guard canSelect else { return }
            withAnimation(Motion.snappy) { isPressed = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) {
                withAnimation(Motion.bouncy) { isPressed = false }
            }
            onSelect()
        }
        .glassEffect(
            isSelected
                ? .regular.tint(.accentColor.opacity(0.28)).interactive()
                : (isHovering ? .regular.tint(.primary.opacity(0.06)).interactive() : .regular.interactive()),
            in: shape
        )
        .overlay {
            shape
                .strokeBorder(
                    Color.accentColor.opacity(isSelected ? 0.58 : (isHovering ? 0.18 : 0.0)),
                    lineWidth: isSelected ? 1.3 : 0.8
                )
        }
        .scaleEffect(reduceMotion ? 1 : (isPressed ? 0.982 : (isHovering ? 1.008 : 1)))
        .shadow(
            color: isSelected
                ? Color.accentColor.opacity(0.18)
                : .black.opacity(isHovering ? 0.11 : 0.03),
            radius: isHovering || isSelected ? 14 : 5,
            y: isHovering ? 5 : 2
        )
        .animation(Motion.hover, value: isHovering)
        .animation(Motion.bouncy, value: isSelected)
        .animation(Motion.snappy, value: isPressed)
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private func protocolColor(_ type: String) -> Color {
        switch type.lowercased() {
        case "vless", "vmess": return .blue
        case "trojan": return .purple
        case "shadowsocks", "ss": return .cyan
        case "hysteria2", "tuic", "anytls": return .mint
        case "socks5", "http": return .orange
        case "direct": return .green
        case "reject", "rejectdrop": return .red
        default: return .secondary
        }
    }
}
