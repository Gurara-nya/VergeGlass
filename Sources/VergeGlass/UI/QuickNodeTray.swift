import SwiftUI

struct QuickNodeTray: View {
    static let rowStride: CGFloat = 46
    static let headerAndInsets: CGFloat = 56
    static let searchBarHeight: CGFloat = 34
    static let motion = Animation.spring(response: 0.30, dampingFraction: 0.92)

    static func transition(opensUp: Bool) -> AnyTransition {
        .opacity.combined(with: .offset(y: opensUp ? 12 : -12))
    }

    let store: AppStore
    var allowsSearch: Bool = false
    let onClose: () -> Void
    var onCountChange: (() -> Void)? = nil

    @ViewState private var selecting: String?
    @ViewState private var failed: String?
    @ViewState private var sortByDelay: Bool = false
    @ViewState private var filterText: String = ""
    @Namespace private var highlight

    private func processedNodes(_ raw: [String]) -> [String] {
        let filtered = filterText.isEmpty ? raw : raw.filter { $0.localizedCaseInsensitiveContains(filterText) }
        guard sortByDelay else { return filtered }
        return filtered.map { name in
            let rank = store.effectiveDelay(for: name).map { $0 > 0 ? $0 : Int.max } ?? (Int.max - 1)
            return (name: name, rank: rank)
        }.sorted {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }.map(\.name)
    }

    var body: some View {
        let selection = store.quickNodeSelection
        let allNodes = selection?.nodes ?? []
        let nodes = processedNodes(allNodes)
        VStack(spacing: 0) {
            NodeTrayHeader(
                store: store,
                nodes: allNodes,
                sortByDelay: $sortByDelay
            )
            .padding(.horizontal, 5)
            .frame(height: Self.headerAndInsets - 12)

            if allowsSearch && allNodes.count > 8 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField("筛选节点…", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.caption)
                    if !filterText.isEmpty {
                        Button {
                            filterText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
            }

            if let selection, store.connectionState.isConnected {
                if nodes.isEmpty {
                    Text("没有匹配的节点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { scroll in
                        ScrollView {
                            LazyVStack(spacing: 4) {
                                ForEach(nodes, id: \.self) { name in
                                    let current = selection.group.now == name
                                    QuickNodeCard(
                                        monitor: store.nodeMonitor,
                                        name: name,
                                        item: store.proxies[name],
                                        selected: current,
                                        selecting: selecting == name,
                                        failed: failed == name,
                                        testing: store.testingProxies.contains(name),
                                        delay: store.effectiveDelay(for: name),
                                        highlight: highlight,
                                        onSelect: { select(name, in: selection.group) },
                                        onTestSingle: { Task { await store.testDelay(for: name) } }
                                    )
                                    .disabled(selecting != nil)
                                    .id(name)
                                }
                            }
                            .animation(Motion.snappy, value: selection.group.now)
                            .padding(.vertical, 2)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .id(selection.group.name)
                        .onAppear {
                            if let active = selection.group.now {
                                DispatchQueue.main.async {
                                    scroll.scrollTo(active, anchor: .center)
                                }
                            }
                        }
                    }
                }
            } else {
                Label(store.connectionState.isConnected ? "没有可手动切换的节点" : "内核未连接",
                      systemImage: "network.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 11)
        .padding(.bottom, 12)
        .onChange(of: allNodes.count) { _, _ in onCountChange?() }
        .onDisappear {
            selecting = nil
            filterText = ""
        }
    }

    private func select(_ name: String, in group: ProxyItem) {
        guard selecting == nil, let active = store.quickNodeSelection,
              active.group.name == group.name, active.nodes.contains(name) else { return }
        guard active.group.now != name else {
            onClose()
            return
        }
        failed = nil
        selecting = name
        Task {
            await store.selectProxy(group: group.name, proxy: name)
            guard selecting == name else { return }
            if store.proxies[group.name]?.now == name {
                try? await Task.sleep(for: .milliseconds(160))
                if selecting == name { onClose() }
            } else {
                failed = name
            }
            selecting = nil
        }
    }
}

private struct NodeTrayHeader: View {
    let store: AppStore
    let nodes: [String]
    @Binding var sortByDelay: Bool
    @ReducedMotion private var reduceMotion

    var body: some View {
        let busy = store.isTestingGroup
        let pending = busy ? nodes.reduce(0) { $0 + (store.testingProxies.contains($1) ? 1 : 0) } : 0
        let done = nodes.count - pending
        HStack(spacing: 6) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .foregroundStyle(Color.accentColor)
                .font(.system(size: 13, weight: .semibold))
            Text(store.quickNodeSelection?.group.name ?? "切换节点")
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)
            Text(verbatim: "\(nodes.count)")
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(.primary.opacity(0.06), in: Capsule())
            Spacer()

            Button {
                sortByDelay.toggle()
            } label: {
                Image(systemName: sortByDelay ? "arrow.up.arrow.down.circle.fill" : "arrow.up.arrow.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(sortByDelay ? Color.accentColor : .secondary)
                    .frame(width: 25, height: 25)
                    .background(sortByDelay ? Color.accentColor.opacity(0.13) : .primary.opacity(0.055), in: Circle())
            }
            .buttonStyle(TactileCardButtonStyle())
            .help(sortByDelay ? "已按延迟排序（点击恢复默认顺序）" : "按延迟从低到高排序")

            Button {
                Task { await store.testQuickNodeDelays() }
            } label: {
                HStack(spacing: 4) {
                    if busy {
                        ProgressView(value: Double(done), total: Double(max(1, nodes.count)))
                            .progressViewStyle(.circular)
                            .controlSize(.mini)
                            .frame(width: 13, height: 13)
                    } else {
                        Image(systemName: "bolt.fill")
                    }
                    Text(busy ? "\(done)/\(nodes.count)" : "测速")
                        .monospacedDigit()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .frame(height: 25)
                .background(Color.accentColor.opacity(0.13), in: Capsule())
                .contentShape(.capsule)
            }
            .buttonStyle(TactileCardButtonStyle())
            .disabled(busy || nodes.isEmpty || !store.connectionState.isConnected)
            .animation(reduceMotion ? nil : Motion.snappy, value: busy)
            .help("测量全部节点延迟")
        }
        .overlay(alignment: .top) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.primary.opacity(0.08))
                    if busy {
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: geometry.size.width * CGFloat(done) / CGFloat(max(1, nodes.count)))
                            .animation(reduceMotion ? nil : Motion.list, value: done)
                    }
                }
            }
            .frame(height: busy ? 2 : 1)
        }
    }
}

private struct QuickNodeCard: View {
    let monitor: NodeMonitor
    let name: String
    let item: ProxyItem?
    let selected: Bool
    let selecting: Bool
    let failed: Bool
    let testing: Bool
    let delay: Int?
    let highlight: Namespace.ID
    let onSelect: () -> Void
    let onTestSingle: () -> Void

    @ViewState private var hovering = false
    @ReducedMotion private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 9) {
            Button(action: onSelect) {
                HStack(spacing: 9) {
                    ZStack {
                        Circle()
                            .fill(selected ? Color.accentColor : Color.primary.opacity(0.06))
                        if selecting && !selected {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: selected ? "checkmark" : "globe")
                                .font(.system(size: 11, weight: selected ? .bold : .medium))
                                .foregroundStyle(selected ? Color.white : .secondary)
                        }
                    }
                    .frame(width: 24, height: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: name)
                            .font(.system(size: 12, weight: selected ? .semibold : .medium))
                            .truncationMode(.middle)
                        HStack(spacing: 5) {
                            if failed {
                                Text("切换失败，点击重试").foregroundStyle(.orange)
                            } else {
                                let recent = monitor.recent(name, limit: 10)
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 5) {
                                        if selected { Text("当前").foregroundStyle(Color.accentColor) }
                                        if let type = item?.type { Text(verbatim: type.uppercased()) }
                                        if item?.udp == true { Text("· UDP") }
                                    }
                                    if let type = item?.type { Text(verbatim: type.uppercased()) }
                                    if let type = item?.type { Text(verbatim: type.uppercased()).minimumScaleFactor(0.8) }
                                }
                                if !recent.isEmpty {
                                    NodeDots(samples: recent, columns: 10).frame(width: 58).layoutPriority(1)
                                }
                            }
                        }
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(name)
            .accessibilityAddTraits(selected ? .isSelected : [])

            FollowButton(monitor: monitor, name: name)
            Button(action: onTestSingle) {
                NodeDelayBadge(delay: delay, testing: testing)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .disabled(testing)
            .help("单独测试此节点延迟")
        }
        .padding(.horizontal, 9)
        .frame(height: QuickNodeTray.rowStride - 5)
        .background {
            if selected {
                shape.fill(Color.accentColor.opacity(0.13))
                    .overlay { shape.strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1) }
                    .matchedGeometryEffect(id: "current", in: highlight)
            }
        }
        .background(.primary.opacity(hovering ? 0.075 : 0.035), in: shape)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : Motion.hover, value: hovering)
    }
}

struct NodeDelayBadge: View {
    let delay: Int?
    let testing: Bool

    var body: some View {
        let status = NodeLatency(delay: delay, testing: testing)
        HStack(spacing: 5) {
            LatencyBars(status: status)
            Text(verbatim: status.text)
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(status.tint)
        }
        .padding(.horizontal, 7)
        .frame(height: 21)
        .background(status.tint.opacity(0.10), in: Capsule())
    }
}

/// Both node pickers and the screen-edge handle use the last measured latency.
struct NodeLatency {
    let bars: Int
    let tint: Color
    let text: String
    let timedOut: Bool

    init(delay: Int?, testing: Bool) {
        timedOut = !testing && (delay.map { $0 <= 0 } ?? false)
        if testing {
            (bars, tint, text) = (0, .accentColor, "测速中")
        } else if let delay, delay > 0 {
            bars = delay < 120 ? 4 : (delay < 280 ? 3 : (delay < 500 ? 2 : 1))
            tint = NodeSample.Quality(delay: delay).tint
            text = "\(delay) ms"
        } else {
            (bars, tint, text) = (0, timedOut ? NodeSample.Quality.failed.tint : .secondary, timedOut ? "失败" : "未测速")
        }
    }
}

struct LatencyBars: View {
    let status: NodeLatency
    var vertical = false
    var compact = true

    var body: some View {
        let stack = vertical
            ? AnyLayout(VStackLayout(spacing: 2))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: compact ? 1.5 : 2))
        stack {
            ForEach(0..<4, id: \.self) { index in
                let length = CGFloat(4 + index * 2)
                let width: CGFloat = compact ? 2.5 : 3.5
                Capsule()
                    .fill(index < status.bars ? status.tint : Color.primary.opacity(compact ? 0.15 : 0.22))
                    .frame(width: vertical ? length : width, height: vertical ? width : length)
            }
        }
        .opacity(status.timedOut ? 0 : 1)
        .overlay {
            if status.timedOut {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.red)
            }
        }
        .accessibilityHidden(true)
    }
}
