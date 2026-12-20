import SwiftUI

private enum AppTrafficSort: String, CaseIterable, Identifiable {
    case liveSpeed = "实时网速"
    case totalBytes = "累计流量"
    case connections = "连接数量"
    var id: String { rawValue }
}

struct AppTrafficView: View {
    @Bindable var store: AppStore

    @ViewState private var searchText = ""
    @ViewState private var sortMode: AppTrafficSort = .liveSpeed
    @ViewState private var expandedAppIDs: Set<String> = []

    private var filteredApps: [AppTrafficSummary] {
        let base = searchText.isEmpty ? store.appTrafficSummaries : store.appTrafficSummaries.filter { app in
            return app.processName.localizedCaseInsensitiveContains(searchText)
                || app.topHosts.contains(where: { $0.localizedCaseInsensitiveContains(searchText) })
                || app.primaryProxies.contains(where: { $0.localizedCaseInsensitiveContains(searchText) })
        }

        switch sortMode {
        case .liveSpeed:
            return base
        case .totalBytes:
            return base.sorted { $0.totalBytes > $1.totalBytes }
        case .connections:
            return base.sorted { $0.connectionCount > $1.connectionCount }
        }
    }

    var body: some View {
        let apps = filteredApps
        let maxBytes = apps.reduce(Int64(1)) { max($0, $1.totalBytes) }
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 12)

            if apps.isEmpty {
                ContentUnavailableView(
                    "暂无应用流量记录",
                    systemImage: "square.grid.2x2",
                    description: Text("当本机应用发起代理或直连请求时，这里会实时按 macOS 进程聚合统计。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(apps) { app in
                            AppTrafficRowCard(
                                app: app,
                                shareRatio: Double(app.totalBytes) / Double(maxBytes),
                                isExpanded: expandedAppIDs.contains(app.id),
                                onToggleExpand: {
                                    withAnimation(Motion.morph) {
                                        if expandedAppIDs.contains(app.id) {
                                            expandedAppIDs.remove(app.id)
                                        } else {
                                            expandedAppIDs.insert(app.id)
                                        }
                                    }
                                },
                                onKillAppConnections: {
                                    Task { await store.closeConnections(for: app) }
                                },
                                onKillConnection: { connID in
                                    Task { await store.closeConnection(id: connID) }
                                }
                            )
                            .transition(.opacity.combined(with: .scale(scale: 0.98)))
                        }
                    }
                    .animation(Motion.list, value: sortMode)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 24)
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private var headerBar: some View {
        PageHeader {
            VStack(alignment: .leading, spacing: 3) {
                Text("应用流量监控")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                AppTrafficSummaryLine(store: store)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } controls: {
            TextField("搜索进程 / 域名 / 出口…", text: $searchText)
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(width: 200)
                .glassEffect(.regular, in: Capsule())

            Picker("排序", selection: $sortMode) {
                ForEach(AppTrafficSort.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 112)
            .help("排序方式")
        }
    }
}

private struct AppTrafficSummaryLine: View {
    let store: AppStore

    var body: some View {
        HStack(spacing: 6) {
            Text("\(store.appTrafficSummaries.count) 个活跃进程")
            Text("·")
            Text("\(store.liveConnections.count) 条连接")
            Text("·")
            Text("↓ \(ByteFormat.speed(store.currentDownSpeed))")
                .foregroundStyle(.cyan)
            Text("/")
            Text("↑ \(ByteFormat.speed(store.currentUpSpeed))")
                .foregroundStyle(.indigo)
        }
    }
}

private struct AppTrafficRowCard: View {
    let app: AppTrafficSummary
    let shareRatio: Double
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onKillAppConnections: () -> Void
    let onKillConnection: (String) -> Void

    @ViewState private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(nsImage: AppIconCache.shared.icon(for: app.processPath, processName: app.processName))
                    .resizable()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.1), radius: 3, y: 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(app.processName)
                            .help(app.processName)
                            .font(.headline)
                            .lineLimit(1)

                        ProtocolTag(text: "\(app.connectionCount) 连接", color: .blue).fixedSize()

                        ForEach(app.primaryProxies, id: \.self) { proxy in
                            ProtocolTag(text: proxy, color: proxy == "DIRECT" ? .green : .purple)
                                .frame(maxWidth: 125, alignment: .leading)
                        }
                    }

                    if !app.topHosts.isEmpty {
                        Text(app.topHosts.joined(separator: "  ·  "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 10) {
                        Label(ByteFormat.speed(app.downSpeed), systemImage: "arrow.down")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(app.downSpeed > 0 ? .cyan : .secondary)

                        Label(ByteFormat.speed(app.upSpeed), systemImage: "arrow.up")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(app.upSpeed > 0 ? .indigo : .secondary)
                    }

                    Text("累计 ↓ \(ByteFormat.bytes(app.downloadTotal))  ↑ \(ByteFormat.bytes(app.uploadTotal))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: true, vertical: false)

                HStack(spacing: 6) {
                    Button(role: .destructive, action: onKillAppConnections) {
                        Image(systemName: "xmark.circle")
                            .font(.body)
                    }
                    .buttonStyle(.glass)
                    .help("断开该应用的全部连接")

                    Button(action: onToggleExpand) {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.bold))
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel(isExpanded ? "收起连接" : "展开连接")
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggleExpand)

            // Smooth animated proportional bandwidth bar
            GeometryReader { geo in
                let barWidth = max(6, geo.size.width * min(max(shareRatio, 0.02), 1.0))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.primary.opacity(0.08))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: app.totalSpeed > 0 ? [.cyan, .blue, .indigo] : [.cyan.opacity(0.65), .indigo.opacity(0.65)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: barWidth)
                        .shadow(color: app.totalSpeed > 0 ? .cyan.opacity(0.45) : .clear, radius: 4)
                        .animation(Motion.list, value: Int(shareRatio * 100))
                }
            }
            .frame(height: 4.5)

            if isExpanded {
                VStack(spacing: 6) {
                    Divider().opacity(0.3).padding(.bottom, 2)

                    ForEach(app.connections.prefix(20)) { row in
                        HStack(spacing: 10) {
                            Text(row.connection.displayHost)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)

                            if let port = row.connection.metadata.destinationPort, !port.isEmpty {
                                Text(":\(port)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }

                            Spacer()

                            ProtocolTag(text: row.connection.rule, color: .secondary)
                            ProtocolTag(text: row.connection.exitProxy, color: .accentColor)

                            Text("↓ \(ByteFormat.bytes(row.connection.download))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 72, alignment: .trailing)

                            Button {
                                onKillConnection(row.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(16)
        .background(.primary.opacity(isHovering ? 0.095 : 0.055), in: shape)
        .clipShape(shape)
        .animation(Motion.hover, value: isHovering)
        .animation(Motion.morph, value: isExpanded)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
