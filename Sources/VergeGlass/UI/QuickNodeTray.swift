import SwiftUI

struct QuickNodeTray: View {
    static let rowStride: CGFloat = 48
    static let headerAndInsets: CGFloat = 58
    static let motion = Animation.spring(response: 0.36, dampingFraction: 0.90)

    static func transition(opensUp: Bool) -> AnyTransition {
        .opacity.combined(with: .offset(y: opensUp ? 16 : -16))
    }

    let store: AppStore
    let onClose: () -> Void
    var onCountChange: (() -> Void)? = nil

    @ViewState private var selecting: String?
    @ViewState private var failed: String?
    @Namespace private var highlight

    var body: some View {
        let selection = store.quickNodeSelection
        let nodes = selection?.nodes ?? []
        VStack(spacing: 0) {
            NodeTrayHeader(store: store, nodes: nodes)
                .padding(.horizontal, 5)
                .frame(height: Self.headerAndInsets - 12)

            if let selection, store.connectionState.isConnected {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(nodes, id: \.self) { name in
                            let current = selection.group.now == name
                            Button {
                                select(name, in: selection.group)
                            } label: {
                                QuickNodeCard(
                                    name: name, item: store.proxies[name], selected: current,
                                    selecting: selecting == name, failed: failed == name,
                                    testing: store.testingProxies.contains(name),
                                    delay: store.effectiveDelay(for: name), highlight: highlight
                                )
                            }
                            .buttonStyle(TactileCardButtonStyle())
                            .disabled(selecting != nil)
                            .help(name)
                            .accessibilityAddTraits(current ? .isSelected : [])
                        }
                    }
                    .animation(Motion.snappy, value: selection.group.now)
                    .padding(.vertical, 2)
                }
                .scrollBounceBehavior(.basedOnSize)
                .id(selection.group.name)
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
        .onChange(of: nodes.count) { _, _ in onCountChange?() }
        .onDisappear { selecting = nil }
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
                try? await Task.sleep(for: .milliseconds(190))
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let busy = store.isTestingGroup
        let pending = busy ? nodes.reduce(0) { $0 + (store.testingProxies.contains($1) ? 1 : 0) } : 0
        let done = nodes.count - pending
        HStack(spacing: 7) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .foregroundStyle(Color.accentColor)
                .font(.system(size: 14, weight: .semibold))
            Text("切换节点")
                .font(.system(size: 13, weight: .semibold))
            Text(verbatim: "\(nodes.count)")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(.primary.opacity(0.07), in: Capsule())
            Spacer()
            Button {
                Task { await store.testQuickNodeDelays() }
            } label: {
                HStack(spacing: 5) {
                    if busy {
                        ProgressView(value: Double(done), total: Double(max(1, nodes.count)))
                            .progressViewStyle(.circular)
                            .controlSize(.mini)
                            .frame(width: 14, height: 14)
                    } else {
                        Image(systemName: "bolt.fill")
                    }
                    Text(busy ? "测速中 \(done)/\(nodes.count)" : "一键测速")
                        .monospacedDigit()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 11)
                .frame(height: 27)
                .background(Color.accentColor.opacity(0.15), in: Capsule())
                .contentShape(.capsule)
            }
            .buttonStyle(TactileCardButtonStyle())
            .disabled(busy || nodes.isEmpty || !store.connectionState.isConnected)
            .animation(reduceMotion ? nil : Motion.snappy, value: busy)
            .help("测量全部节点延迟，保持当前顺序和选择")
        }
        .overlay(alignment: .top) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.primary.opacity(0.10))
                    if busy {
                        Capsule()
                            .fill(LinearGradient(colors: [.cyan, .blue], startPoint: .leading, endPoint: .trailing))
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
    let name: String
    let item: ProxyItem?
    let selected: Bool
    let selecting: Bool
    let failed: Bool
    let testing: Bool
    let delay: Int?
    let highlight: Namespace.ID

    @ViewState private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(selected ? Color.accentColor : Color.primary.opacity(0.07))
                if selecting && !selected {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: selected ? "checkmark" : "globe")
                        .font(.system(size: 12, weight: selected ? .bold : .medium))
                        .foregroundStyle(selected ? Color.white : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .truncationMode(.middle)
                HStack(spacing: 5) {
                    if failed {
                        Text("切换失败，点击重试").foregroundStyle(.orange)
                    } else {
                        if selected {
                            Text("已选中").foregroundStyle(Color.accentColor)
                        }
                        if let type = item?.type { Text(verbatim: type.uppercased()) }
                        if item?.udp == true { Text("· UDP") }
                    }
                }
                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            NodeDelayBadge(delay: delay, testing: testing)
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .frame(height: QuickNodeTray.rowStride - 5)
        .background {
            if selected {
                shape.fill(Color.accentColor.opacity(0.16))
                    .overlay { shape.strokeBorder(Color.accentColor.opacity(0.38), lineWidth: 1) }
                    .matchedGeometryEffect(id: "current", in: highlight)
            }
        }
        .background(.primary.opacity(hovering ? 0.095 : 0.045), in: shape)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : Motion.hover, value: hovering)
    }
}

private struct NodeDelayBadge: View {
    let delay: Int?
    let testing: Bool

    var body: some View {
        let status = NodeLatency(delay: delay, testing: testing)
        HStack(spacing: 6) {
            LatencyBars(status: status)
            Text(verbatim: status.text)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(status.tint)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(status.tint.opacity(0.10), in: Capsule())
        .animation(Motion.page, value: status.text)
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
            tint = bars == 4 ? .green : (bars == 3 ? .orange : .red)
            text = "\(delay) ms"
        } else {
            (bars, tint, text) = (0, timedOut ? .red : .secondary, timedOut ? "超时" : "未测速")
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
                    .fill(index < status.bars ? status.tint : Color.primary.opacity(compact ? 0.16 : 0.23))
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
