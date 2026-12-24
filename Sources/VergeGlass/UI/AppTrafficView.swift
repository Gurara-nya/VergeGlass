import AppKit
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
            app.processName.localizedCaseInsensitiveContains(searchText)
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
                    searchText.isEmpty ? "暂无应用流量记录" : "未找到匹配的应用",
                    systemImage: "square.grid.2x2",
                    description: Text(searchText.isEmpty ? "当本机应用发起代理或直连请求时，这里会实时按 macOS 进程聚合统计。" : "请尝试调整搜索关键词。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(apps) { app in
                            AppTrafficRowCard(
                                app: app,
                                shareRatio: Double(app.totalBytes) / Double(maxBytes),
                                isExpanded: expandedAppIDs.contains(app.id),
                                onToggleExpand: {
                                    withAnimation(Motion.snappy) {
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
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private var headerBar: some View {
        PageHeader {
            WorkspaceTitle(
                title: "应用流量",
                detail: "\(store.appTrafficSummaries.count) 个活跃进程  ·  \(store.liveConnections.count) 条连接  ·  ↓ \(ByteFormat.speed(store.currentDownSpeed)) / ↑ \(ByteFormat.speed(store.currentUpSpeed))"
            )
        } controls: {
            WorkspaceSearch(
                query: $searchText,
                prompt: "搜索进程 / 域名 / 出口",
                width: 212,
                focusTrigger: store.searchFocusTrigger
            )

            Picker("排序", selection: $sortMode) {
                ForEach(AppTrafficSort.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 108)
            .help("排序方式")

            Button {
                store.isConnectionsPaused.toggle()
            } label: {
                Label(
                    store.isConnectionsPaused ? "继续" : "暂停",
                    systemImage: store.isConnectionsPaused ? "play.fill" : "pause.fill"
                )
            }
            .buttonStyle(.bordered)
            .help(store.isConnectionsPaused ? "恢复实时刷新" : "暂停列表刷新以便排查连接")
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

    var body: some View {
        let clampedShare = min(max(shareRatio, 0.015), 1.0)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(nsImage: AppIconCache.shared.icon(for: app.processPath, processName: app.processName))
                    .resizable()
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(app.processName)
                            .help(app.processPath ?? app.processName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)

                        ProtocolTag(text: "\(app.connectionCount) 连接", color: .secondary).fixedSize()

                        ForEach(app.primaryProxies, id: \.self) { proxy in
                            ProtocolTag(text: proxy, color: proxy == "DIRECT" ? .green : .accentColor)
                                .frame(maxWidth: 130, alignment: .leading)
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

                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 10) {
                        Text("↓ \(ByteFormat.speed(app.downSpeed))")
                            .foregroundStyle(app.downSpeed > 0 ? AppPalette.download : .secondary)
                        Text("↑ \(ByteFormat.speed(app.upSpeed))")
                            .foregroundStyle(app.upSpeed > 0 ? AppPalette.upload : .secondary)
                    }
                    .font(.callout.weight(.semibold).monospacedDigit())

                    Text("累计 ↓ \(ByteFormat.bytes(app.downloadTotal))  ↑ \(ByteFormat.bytes(app.uploadTotal))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: true, vertical: false)

                HStack(spacing: 6) {
                    Button(role: .destructive, action: onKillAppConnections) {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("断开该应用的全部连接")

                    Button(action: onToggleExpand) {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel(isExpanded ? "收起连接" : "展开连接")
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggleExpand)

            Capsule()
                .fill(.primary.opacity(0.06))
                .frame(height: 4)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(app.totalSpeed > 0 ? AppPalette.download : AppPalette.download.opacity(0.45))
                        .scaleEffect(x: clampedShare, y: 1, anchor: .leading)
                }
                .clipShape(Capsule())

            if isExpanded {
                VStack(spacing: 5) {
                    Divider().opacity(0.35).padding(.bottom, 2)

                    ForEach(app.connections.prefix(25)) { row in
                        HStack(spacing: 10) {
                            Text(row.connection.displayHost)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)

                            if let port = row.connection.metadata.destinationPort, !port.isEmpty {
                                Text(":\(port)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }

                            Spacer()

                            ProtocolTag(text: row.connection.rule, color: .secondary)
                            ProtocolTag(
                                text: row.connection.exitProxy,
                                color: row.connection.exitProxy == "DIRECT" ? .green : .accentColor
                            )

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
                            .help("断开此连接")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
            }
        }
        .padding(14)
        .modifier(WorkspaceTile(selected: false, radius: 13))
        .contextMenu {
            Button(isExpanded ? "收起连接明细" : "展开连接明细", systemImage: "list.bullet", action: onToggleExpand)
            if let path = app.processPath, !path.isEmpty {
                Button("在 Finder 中显示应用", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
                Button("复制进程路径", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(path, forType: .string)
                }
            }
            Divider()
            Button("断开该应用全部连接", systemImage: "xmark.circle", role: .destructive, action: onKillAppConnections)
        }
    }
}
