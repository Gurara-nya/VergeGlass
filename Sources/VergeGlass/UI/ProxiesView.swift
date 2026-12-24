import AppKit
import SwiftUI

private enum ProxySortOrder: String, CaseIterable, Identifiable {
    case original = "默认顺序"
    case latency = "延迟从低到高"
    case name = "名称排序"
    var id: String { rawValue }
}

struct ProxiesView: View {
    @Bindable var store: AppStore

    @ViewState private var searchText: String = ""
    @ViewState private var sortOrder: ProxySortOrder = .original
    @ViewState private var onlyHealthy: Bool = false
    @ViewState private var scrollToActiveTrigger: Int = 0
    @Namespace private var groupNS
    @ReducedMotion private var reduceMotion
    @ViewState private var switching: String?
    @ViewState private var expanded: String?
    @Environment(\.colorScheme) private var scheme

    private var activeGroup: ProxyItem? {
        if let name = store.selectedProxyGroupName,
           let match = store.orderedGroups.first(where: { $0.name == name }) {
            return match
        }
        return store.primaryGroup ?? store.orderedGroups.first
    }

    private func filteredNodes(for group: ProxyItem) -> [String] {
        var seen = Set<String>()
        let raw = (group.all ?? []).filter { seen.insert($0).inserted }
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
        let group = activeGroup
        let nodes = group.map(filteredNodes) ?? []
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                PageHeader {
                    WorkspaceTitle(
                        title: "代理节点",
                        detail: "\(store.orderedGroups.count) 个策略组  ·  当前组 \(group?.all?.count ?? 0) 个节点"
                    )
                } controls: {
                    WorkspaceSearch(
                        query: $searchText,
                        prompt: "搜索节点",
                        focusTrigger: store.searchFocusTrigger
                    )
                    Picker("节点排序", selection: $sortOrder) {
                        ForEach(ProxySortOrder.allCases) { option in Text(option.rawValue).tag(option) }
                    }
                    .labelsHidden()
                    .frame(width: 126)
                    .help("节点排序")
                    Toggle("隐藏超时", isOn: $onlyHealthy)
                        .toggleStyle(.checkbox)
                        .font(.callout)
                }
                if let error = store.nodeMonitor.lastError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.caption)
                }
                if let group {
                    if store.orderedGroups.count > 1 { groupPicker(group.name) }
                    activeRoute(group: group, visibleNodes: nodes)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)

            if let group {
                if nodes.isEmpty {
                    ContentUnavailableView {
                        Label("没有匹配的节点", systemImage: "magnifyingglass")
                    } actions: {
                        Button("清除筛选") { searchText = ""; onlyHealthy = false }
                            .buttonStyle(.bordered)
                    }
                } else {
                    nodesGrid(group, nodes: nodes)
                        .id(group.name)
                }
            } else {
                ContentUnavailableView {
                    Label("暂无可用策略组", systemImage: "network.slash")
                } actions: {
                    Button("前往订阅管理") { store.selectedDestination = .subscriptions }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .onChange(of: group?.name) { _, _ in expanded = nil }
        .onChange(of: store.nodeMonitor.scope) { _, _ in expanded = nil }
    }

    private func groupPicker(_ active: String) -> some View {
        let dark = scheme == .dark
        return HStack(spacing: 8) {
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.orderedGroups) { group in
                            let selected = active == group.name
                            Button {
                                store.selectedProxyGroupName = group.name
                            } label: {
                                HStack(spacing: 5) {
                                    Text(group.name).lineLimit(1).fontWeight(selected ? .semibold : .medium)
                                    Text(verbatim: "\(group.all?.count ?? 0)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .font(.callout)
                                .foregroundStyle(selected ? Color.primary : .secondary)
                                .padding(.horizontal, 11)
                                .frame(height: 29)
                                .background {
                                    if selected {
                                        Capsule()
                                            .fill(dark ? Color.accentColor.opacity(0.22) : Color.accentColor.opacity(0.12))
                                            .overlay {
                                                Capsule().strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                                            }
                                            .matchedGeometryEffect(id: "active-group", in: groupNS)
                                    } else {
                                        Capsule()
                                            .fill(dark ? Color.white.opacity(0.045) : Color.white)
                                            .overlay {
                                                Capsule().strokeBorder(
                                                    dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07),
                                                    lineWidth: 0.8
                                                )
                                            }
                                    }
                                }
                                .contentShape(.capsule)
                            }
                            .buttonStyle(TactileCardButtonStyle())
                            .id(group.name)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 1)
                }
                .onChange(of: active, initial: true) { before, after in
                    withAnimation(reduceMotion || before == after ? nil : Motion.snappy) {
                        scroll.scrollTo(after, anchor: .center)
                    }
                }
            }
            Menu {
                ForEach(store.orderedGroups) { group in
                    Button {
                        store.selectedProxyGroupName = group.name
                    } label: {
                        if group.name == active { Label(group.name, systemImage: "checkmark") }
                        else { Text(group.name) }
                    }
                }
            } label: { Image(systemName: "line.3.horizontal.decrease") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 28)
            .help("所有策略组")
            .accessibilityLabel("选择策略组")
        }
    }

    private func activeRoute(group: ProxyItem, visibleNodes: [String]) -> some View {
        let current = group.now ?? "自动分配"
        let leaf = store.resolveLeafNodeName(startingFrom: current)
        let pending = (group.all ?? []).reduce(0) { $0 + (store.testingProxies.contains($1) ? 1 : 0) }
        let busy = store.isTestingGroup && pending > 0
        return GlassCard(cornerRadius: 14, padding: 13) {
            HStack(spacing: 12) {
                WorkspaceSymbol(symbol: group.canManuallySelect ? "paperplane.fill" : "arrow.triangle.branch", size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(group.name).lineLimit(1)
                        Text("·")
                        Text(group.canManuallySelect ? "手动选择" : group.type).fixedSize()
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(verbatim: leaf == current ? current : "\(current) → \(leaf)")
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(leaf)
                }
                Spacer(minLength: 4)
                HStack(spacing: 8) {
                    if let activeNode = group.now, (group.all?.count ?? 0) > 8 {
                        Button {
                            if !visibleNodes.contains(activeNode) {
                                searchText = ""
                                onlyHealthy = false
                            }
                            scrollToActiveTrigger &+= 1
                        } label: {
                            Image(systemName: "scope")
                        }
                        .buttonStyle(.bordered)
                        .help("定位到当前选中节点")
                    }

                    Button { Task { await store.testGroupDelays(group: group) } } label: {
                        HStack(spacing: 5) {
                            if busy { ProgressView().controlSize(.mini) }
                            else { Image(systemName: "bolt.fill") }
                            Text(busy ? "余 \(pending) 个" : "全部测速")
                                .monospacedDigit()
                        }
                        .frame(minWidth: 72)
                    }
                    .buttonStyle(.bordered)
                    if group.canManuallySelect {
                        Button { Task { await store.autoSelectFastest(in: group) } } label: {
                            Label("自动优选", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.borderedProminent)
                        .help("测速后切换至延迟最低的可用节点")
                        .disabled(pending > 0)
                    }
                }
                .fixedSize()
                .disabled(store.isTestingGroup || switching != nil || !store.connectionState.isConnected)
            }
        }
    }

    private func nodesGrid(_ group: ProxyItem, nodes: [String]) -> some View {
        GeometryReader { geometry in
            let columns = max(1, Int((geometry.size.width - 44 + 10) / 252))
            let rowCount = (nodes.count + columns - 1) / columns
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(0..<rowCount, id: \.self) { index in
                            let row = nodes[(index * columns)..<min(nodes.count, (index + 1) * columns)]
                            VStack(spacing: 9) {
                                HStack(alignment: .top, spacing: 10) {
                                    ForEach(row, id: \.self) { name in
                                        nodeCard(name, group: group).frame(maxWidth: .infinity)
                                    }
                                    ForEach(0..<(columns - row.count), id: \.self) { _ in
                                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                                    }
                                }
                                if let expanded, row.contains(expanded) {
                                    NodeHistoryDetail(store: store, name: expanded) { self.expanded = nil }
                                        .id(expanded)
                                        .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : -6)))
                                }
                            }
                            .id(index)
                        }
                    }
                    .animation(reduceMotion || store.isTestingGroup ? nil : Motion.list, value: sortOrder)
                    .animation(reduceMotion ? nil : Motion.morph, value: expanded)
                    .padding(.horizontal, 22)
                    .padding(.top, 2)
                    .padding(.bottom, 22)
                }
                .onChange(of: expanded) { _, name in
                    guard let name, let index = nodes.firstIndex(of: name) else { return }
                    withAnimation(reduceMotion ? nil : Motion.morph) {
                        scroll.scrollTo(index / columns, anchor: .top)
                    }
                }
                .onChange(of: scrollToActiveTrigger) { _, _ in
                    guard let target = group.now, let index = nodes.firstIndex(of: target) else { return }
                    withAnimation(reduceMotion ? nil : Motion.snappy) {
                        scroll.scrollTo(index / columns, anchor: .center)
                    }
                }
            }
        }
    }

    private func nodeCard(_ name: String, group: ProxyItem) -> some View {
        let item = store.proxies[name]
        let canJumpGroup = item?.isGroup == true && store.orderedGroups.contains(where: { $0.name == name })
        return NodeCard(
            monitor: store.nodeMonitor, name: name, item: item,
            selected: group.now == name, expanded: expanded == name,
            canSelect: group.canManuallySelect && switching == nil, switching: switching == name,
            testing: store.testingProxies.contains(name), delay: store.effectiveDelay(for: name),
            expand: { expanded = expanded == name ? nil : name },
            choose: {
                guard switching == nil, group.canManuallySelect, group.now != name else { return }
                switching = name
                Task {
                    defer { switching = nil }
                    await store.selectProxy(group: group.name, proxy: name)
                }
            },
            measure: { Task { await store.testDelay(for: name) } },
            jumpToGroup: canJumpGroup ? { store.selectedProxyGroupName = name } : nil
        )
    }
}

private struct NodeCard: View {
    let monitor: NodeMonitor
    let name: String
    let item: ProxyItem?
    let selected: Bool
    let expanded: Bool
    let canSelect: Bool
    let switching: Bool
    let testing: Bool
    let delay: Int?
    let expand: () -> Void
    let choose: () -> Void
    let measure: () -> Void
    let jumpToGroup: (() -> Void)?
    @ReducedMotion private var reduceMotion

    private var eligible: Bool { item?.canMonitor == true }

    var body: some View {
        ZStack {
            Button {
                if eligible { expand() }
                else if let jumpToGroup { jumpToGroup() }
                else if canSelect && !selected { choose() }
            } label: {
                VStack(alignment: .leading, spacing: 9) {
                    Text(verbatim: name)
                        .font(.system(size: 13, weight: .semibold))
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34, alignment: .topLeading)
                        .padding(.trailing, eligible ? 76 : 50)

                    HStack(spacing: 5) {
                        if let type = item?.type {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 5) {
                                    ProtocolTag(text: type.uppercased(), color: item?.isGroup == true ? .indigo : .secondary)
                                    if item?.udp == true { ProtocolTag(text: "UDP", color: .secondary) }
                                }
                                ProtocolTag(text: type.uppercased(), color: item?.isGroup == true ? .indigo : .secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.trailing, item?.isBuiltInPolicy == true ? 0 : 86)
                    .frame(height: 21)

                    HStack(spacing: 7) {
                        if eligible {
                            NodeDots(samples: monitor.recent(name, limit: 24), columns: 24)
                            Image(systemName: "chevron.down")
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(expanded ? Color.accentColor : .secondary)
                        } else if let next = item?.now {
                            Label(next, systemImage: "arrow.turn.down.right").lineLimit(1)
                        } else {
                            Text(item?.isGroup == true ? "策略组" : "内置策略")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(height: 14)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(eligible ? "\(name) · 点击展开测速记录" : name)
            .accessibilityLabel(eligible ? "\(name)，\(expanded ? "收起" : "展开")测速历史" : name)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 4) {
                    if eligible { FollowButton(monitor: monitor, name: name) }
                    if switching {
                        ProgressView().controlSize(.mini).frame(width: 42, height: 23)
                    } else if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 24, height: 23)
                            .accessibilityLabel("已选用")
                    } else if canSelect {
                        Button("选用", action: choose)
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                            .help("切换到 \(name)")
                    }
                }
            }
            .overlay(alignment: .trailing) {
                if item?.isBuiltInPolicy != true {
                    Button(action: measure) {
                        NodeDelayBadge(delay: delay, testing: testing)
                            .padding(.vertical, 4)
                            .contentShape(.rect)
                    }
                    .buttonStyle(TactileCardButtonStyle())
                    .disabled(testing)
                    .accessibilityLabel("测试 \(name) 的延迟")
                    .help("仅测试此节点的延迟")
                    .offset(y: 10)
                }
            }
        }
        .padding(13)
        .modifier(WorkspaceTile(selected: selected))
        .overlay {
            if expanded {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(.secondary.opacity(0.3), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .contextMenu {
            if eligible {
                Button(monitor.followed.contains(name) ? "取消关注" : "关注并自动测速", systemImage: "star") {
                    Task { await monitor.toggle(name) }
                }
                Button(expanded ? "收起历史" : "查看历史", systemImage: "chart.bar", action: expand)
            }
            if canSelect && !selected {
                Button("选择此节点", systemImage: "checkmark.circle", action: choose)
            }
            if let jumpToGroup {
                Button("进入此策略组", systemImage: "arrow.right.circle", action: jumpToGroup)
            }
            if item?.isBuiltInPolicy != true {
                Button("测试节点延迟", systemImage: "bolt", action: measure).disabled(testing)
            }
            Divider()
            Button("复制节点名称", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(name, forType: .string)
            }
        }
    }
}
