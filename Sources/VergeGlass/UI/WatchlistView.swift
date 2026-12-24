import SwiftUI

struct WatchlistView: View {
    let store: AppStore
    @ViewState private var expanded: String?
    @ViewState private var search = ""
    @ReducedMotion private var reduceMotion

    private var monitor: NodeMonitor { store.nodeMonitor }
    private var state: String {
        if !monitor.enabled { return "自动监控已暂停" }
        if !store.connectionState.isConnected { return "等待内核重连" }
        if monitor.checking { return "正在检测" }
        return "每 1 分钟检测"
    }

    var body: some View {
        let names = monitor.followed.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 13) {
                PageHeader {
                    WorkspaceTitle(title: "关注监控", detail: "\(monitor.followed.count) 个节点  ·  \(state)")
                } controls: {
                    if monitor.followed.count > 6 || !search.isEmpty {
                        WorkspaceSearch(query: $search, prompt: "搜索关注节点", width: 156, focusTrigger: store.searchFocusTrigger)
                    }
                    Button { monitor.enabled.toggle() } label: {
                        Label(monitor.enabled ? "暂停监控" : "恢复监控",
                              systemImage: monitor.enabled ? "pause.fill" : "play.fill")
                    }.buttonStyle(.bordered)
                    Button { Task { await store.testFollowedNodes() } } label: {
                        Label("立即测速", systemImage: "bolt.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!store.connectionState.isConnected || store.isTestingGroup || monitor.checking ||
                              !monitor.followed.contains { store.proxies[$0]?.canMonitor == true })
                }
                if let error = monitor.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                }
                if !monitor.followed.isEmpty {
                    HStack {
                        Text("最近 60 次 · 左旧右新").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        QualityLegend()
                    }
                }
            }
            .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 14)
            if monitor.followed.isEmpty {
                ContentUnavailableView {
                    Label("还没有关注节点", systemImage: "star")
                } description: {
                    Text("在「代理节点」中点击星标，后台将每分钟检查一次，记录保留 24 小时。")
                } actions: {
                    Button("选择关注节点") { store.selectedDestination = .proxies }
                        .buttonStyle(.borderedProminent)
                }
            } else if names.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 11) {
                            ForEach(names, id: \.self) { name in
                                VStack(spacing: 7) {
                                    WatchRow(store: store, name: name, expanded: expanded == name) {
                                        expanded = expanded == name ? nil : name
                                    }
                                    if expanded == name {
                                        NodeHistoryDetail(store: store, name: name) { expanded = nil }
                                            .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : -5)))
                                    }
                                }
                                .id(name)
                            }
                        }
                        .padding(.horizontal, 22).padding(.bottom, 20)
                        .animation(reduceMotion ? nil : Motion.morph, value: expanded)
                    }
                    .onChange(of: expanded) { _, next in
                        if let next {
                            withAnimation(reduceMotion ? nil : Motion.morph) { scroll.scrollTo(next, anchor: .top) }
                        }
                    }
                }
            }
        }
        .onChange(of: monitor.scope) { _, _ in search = ""; expanded = nil }
        .onChange(of: monitor.followed) { _, watched in
            if let expanded, !watched.contains(expanded) { self.expanded = nil }
        }
    }
}

private struct WatchRow: View {
    let store: AppStore
    let name: String
    let expanded: Bool
    let toggle: () -> Void
    @ReducedMotion private var reduceMotion

    var body: some View {
        let monitor = store.nodeMonitor
        let present = store.proxies[name]?.canMonitor == true
        let testing = store.testingProxies.contains(name)
        let items = monitor.recent(name, limit: 60)
        let summary = NodeSummary(items)
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                FollowButton(monitor: monitor, name: name)
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        Text(verbatim: name).font(.system(size: 13, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle)
                        if present, let type = store.proxies[name]?.type {
                            ProtocolTag(text: type.uppercased())
                        }
                        Spacer(minLength: 0)
                        if let last = items.last {
                            Text(last.time, format: .dateTime.hour().minute().second())
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        if let rate = summary.availability {
                            Text(String(format: "%.1f%%", rate))
                                .font(.callout.monospacedDigit().weight(.medium))
                                .frame(width: 58, alignment: .trailing)
                                .help("最近 \(summary.count) 次测速的成功率")
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("查看 \(name) 的历史")
                if present {
                    Button { Task { await store.testDelay(for: name) } } label: {
                        NodeDelayBadge(delay: items.last.map { $0.delay ?? -1 }, testing: testing)
                    }
                    .buttonStyle(TactileCardButtonStyle())
                    .disabled(!store.connectionState.isConnected || testing)
                    .help("立即测一次")
                    .frame(minWidth: 86, alignment: .trailing)
                } else {
                    Text(store.connectionState.isConnected ? "节点已移除" : "离线")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button(action: toggle) {
                    Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 180 : 0))
                        .frame(width: 23, height: 22).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel(expanded ? "收起历史" : "查看历史")
            }
            Button(action: toggle) {
                NodeDots(samples: items, columns: 60)
                    .frame(height: 18).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("每个彩点代表一次测速，点击展开历史")
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .modifier(WorkspaceTile(selected: expanded))
        .animation(reduceMotion ? nil : Motion.snappy, value: expanded)
    }
}
