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
    @ReducedMotion private var reduceMotion
    @ViewState private var switching: String?

    private var activeGroup: ProxyItem? {
        if let name = selectedGroupName, let match = store.orderedGroups.first(where: { $0.name == name }) {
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
            VStack(alignment: .leading, spacing: 14) {
                PageHeader {
                    WorkspaceTitle(title: "代理节点", detail: "\(store.orderedGroups.count) 个策略组  ·  当前组 \(group?.all?.count ?? 0) 个节点")
                } controls: {
                    WorkspaceSearch(query: $searchText, prompt: "搜索节点")
                    Picker("节点排序", selection: $sortOrder) {
                        ForEach(ProxySortOrder.allCases) { option in Text(option.rawValue).tag(option) }
                    }
                    .labelsHidden()
                    .frame(width: 128)
                    .help("节点排序")
                    Toggle("隐藏超时", isOn: $onlyHealthy)
                        .toggleStyle(.checkbox)
                        .font(.callout)
                }
                if let group {
                    if store.orderedGroups.count > 1 { groupPicker(group.name) }
                    activeRoute(group: group)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 14)

            if let group {
                if nodes.isEmpty {
                    ContentUnavailableView {
                        Label("没有匹配的节点", systemImage: "magnifyingglass")
                    } actions: {
                        Button("清除筛选") { searchText = ""; onlyHealthy = false }
                    }
                } else {
                    nodesGrid(group, nodes: nodes)
                        .id(group.name)
                        .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 5)))
                }
            } else {
                ContentUnavailableView {
                    Label("暂无可用策略组", systemImage: "network.slash")
                } actions: {
                    Button("前往订阅管理") { store.selectedDestination = .subscriptions }
                }
            }
        }
        .animation(reduceMotion ? nil : Motion.page, value: group?.name)
    }

    private func groupPicker(_ active: String) -> some View {
        HStack(spacing: 8) {
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.orderedGroups) { group in
                            let selected = active == group.name
                            Button { selectedGroupName = group.name } label: {
                                HStack(spacing: 6) {
                                    Text(group.name).lineLimit(1).fontWeight(selected ? .semibold : .medium)
                                    Text(verbatim: "\(group.all?.count ?? 0)").monospacedDigit().opacity(0.72)
                                }
                                .font(.callout)
                                .foregroundStyle(selected ? Color.primary : .secondary)
                                .padding(.horizontal, 12)
                                .frame(height: 31)
                                .background {
                                    if selected {
                                        Capsule().fill(Color.accentColor.opacity(0.15))
                                            .matchedGeometryEffect(id: "active-group", in: groupNS)
                                    }
                                }
                                .background(.primary.opacity(0.045), in: Capsule())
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
                        selectedGroupName = group.name
                    } label: {
                        if group.name == active { Label(group.name, systemImage: "checkmark") }
                        else { Text(group.name) }
                    }
                }
            } label: { Image(systemName: "line.3.horizontal.decrease") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 29)
            .help("所有策略组")
            .accessibilityLabel("选择策略组")
        }
    }

    private func activeRoute(group: ProxyItem) -> some View {
        let current = group.now ?? "自动分配"
        let leaf = store.resolveLeafNodeName(startingFrom: current)
        let pending = (group.all ?? []).reduce(0) { $0 + (store.testingProxies.contains($1) ? 1 : 0) }
        let busy = store.isTestingGroup && pending > 0
        return GlassCard(cornerRadius: 18, padding: 15, tint: .accentColor.opacity(0.055)) {
            HStack(spacing: 12) {
                WorkspaceSymbol(symbol: group.canManuallySelect ? "paperplane.fill" : "arrow.triangle.branch", size: 40)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(group.name).lineLimit(1)
                        Text("·")
                        Text(group.canManuallySelect ? "手动选择" : group.type).fixedSize()
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(verbatim: leaf == current ? current : "\(current) → \(leaf)")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(leaf)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : Motion.page, value: current)
                }
                Spacer(minLength: 4)
                HStack(spacing: 8) {
                    Button { Task { await store.testGroupDelays(group: group) } } label: {
                        HStack(spacing: 5) {
                            if busy { ProgressView().controlSize(.mini) }
                            else { Image(systemName: "bolt.fill") }
                            Text(busy ? "余 \(pending) 个" : "全部测速")
                                .monospacedDigit()
                        }
                        .frame(minWidth: 72)
                    }
                    .buttonStyle(.glass)
                    if group.canManuallySelect {
                        Button { Task { await store.autoSelectFastest(in: group) } } label: {
                            Label("自动优选", systemImage: "sparkles")
                        }
                        .buttonStyle(.glassProminent)
                        .help("测速后切换至延迟最低的可用节点")
                    }
                }
                .fixedSize()
                .disabled(store.isTestingGroup || switching != nil || !store.connectionState.isConnected)
            }
        }
    }

    private func nodesGrid(_ group: ProxyItem, nodes: [String]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 246), spacing: 12)], spacing: 12) {
                ForEach(nodes, id: \.self) { name in
                    NodeCard(
                        name: name, item: store.proxies[name], selected: group.now == name,
                        canSelect: group.canManuallySelect && switching == nil,
                        switching: switching == name, testing: store.testingProxies.contains(name),
                        delay: store.effectiveDelay(for: name),
                        choose: {
                            guard switching == nil, group.canManuallySelect, group.now != name else { return }
                            switching = name
                            Task {
                                defer { switching = nil }
                                await store.selectProxy(group: group.name, proxy: name)
                            }
                        },
                        measure: { Task { await store.testDelay(for: name) } }
                    )
                }
            }
            .animation(reduceMotion || store.isTestingGroup ? nil : Motion.list, value: sortOrder)
            .padding(.horizontal, 22)
            .padding(.top, 2)
            .padding(.bottom, 22)
        }
        .scrollContentBackground(.hidden)
    }
}

private struct NodeCard: View {
    let name: String
    let item: ProxyItem?
    let selected: Bool
    let canSelect: Bool
    let switching: Bool
    let testing: Bool
    let delay: Int?
    let choose: () -> Void
    let measure: () -> Void
    @ReducedMotion private var reduceMotion

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Text(verbatim: name)
                        .font(.system(size: 13, weight: .semibold))
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ZStack {
                        if switching { ProgressView().controlSize(.small) }
                        else if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .transition(.opacity.combined(with: .scale(scale: 0.78)))
                        } else if canSelect {
                            Circle().strokeBorder(.secondary.opacity(0.34), lineWidth: 1.2)
                        }
                    }
                    .frame(width: 16, height: 16)
                    .animation(reduceMotion ? nil : Motion.bouncy, value: selected)
                }
                .frame(height: 36, alignment: .top)
                HStack(spacing: 6) {
                    if let type = item?.type {
                        ProtocolTag(text: type.uppercased(), color: item?.isGroup == true ? .indigo : .blue)
                    }
                    if item?.udp == true { ProtocolTag(text: "UDP", color: .teal) }
                    Spacer(minLength: 0)
                }
                .padding(.trailing, item?.isBuiltInPolicy == true ? 0 : 87)
                .frame(height: 23)
            }
            .padding(14)
            .contentShape(.rect)
        }
        .buttonStyle(TactileCardButtonStyle())
        .disabled(!canSelect || selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(name)
        .overlay(alignment: .bottomTrailing) {
            if item?.isBuiltInPolicy != true {
                Button(action: measure) {
                    NodeDelayBadge(delay: delay, testing: testing)
                        .padding(.vertical, 5)
                        .contentShape(.rect)
                }
                .buttonStyle(TactileCardButtonStyle())
                .disabled(testing)
                .accessibilityLabel("测试 \(name) 的延迟")
                .help("仅测试此节点的延迟")
                .padding(.trailing, 13)
                .padding(.bottom, 9)
            }
        }
        .modifier(WorkspaceTile(selected: selected))
    }
}
