import AppKit
import SwiftUI

private enum ConnectionSort: String, CaseIterable, Identifiable {
    case speed = "实时网速"
    case traffic = "累计流量"
    case newest = "最新建立"
    var id: String { rawValue }
}

struct ConnectionsView: View {
    @Bindable var store: AppStore

    @ViewState private var searchText = ""
    @ViewState private var sortMode: ConnectionSort = .speed
    @ViewState private var activeSpeedOnly = false
    @ViewState private var confirmCloseAll = false

    private var isFiltered: Bool {
        !searchText.isEmpty || activeSpeedOnly
    }

    private var filtered: [LiveConnectionRow] {
        let items = !isFiltered ? store.liveConnections : store.liveConnections.filter { row in
            if activeSpeedOnly && row.totalSpeed == 0 {
                return false
            }
            guard !searchText.isEmpty else { return true }
            let conn = row.connection
            return conn.displayHost.localizedCaseInsensitiveContains(searchText)
                || conn.displayProcess.localizedCaseInsensitiveContains(searchText)
                || conn.rule.localizedCaseInsensitiveContains(searchText)
                || conn.chains.contains(where: { $0.localizedCaseInsensitiveContains(searchText) })
        }

        switch sortMode {
        case .speed:
            return items
        case .traffic:
            return items.sorted {
                ($0.connection.download + $0.connection.upload) > ($1.connection.download + $1.connection.upload)
            }
        case .newest:
            return items.sorted {
                ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast)
            }
        }
    }

    var body: some View {
        let rows = filtered
        VStack(spacing: 0) {
            PageHeader {
                WorkspaceTitle(
                    title: "实时连接",
                    detail: "\(rows.count) / \(store.liveConnections.count) 条连接  ·  累计 ↓ \(ByteFormat.bytes(store.sessionDownTotal))  ↑ \(ByteFormat.bytes(store.sessionUpTotal))"
                )
            } controls: {
                WorkspaceSearch(
                    query: $searchText,
                    prompt: "搜索域名 / 进程 / 节点 / 规则",
                    width: 224,
                    focusTrigger: store.searchFocusTrigger
                )

                Picker("排序", selection: $sortMode) {
                    ForEach(ConnectionSort.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 108)
                .help("排序方式")

                Toggle("仅活跃", isOn: $activeSpeedOnly)
                    .toggleStyle(.checkbox)
                    .font(.callout)

                Button {
                    store.isConnectionsPaused.toggle()
                } label: {
                    Image(systemName: store.isConnectionsPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(.bordered)
                .help(store.isConnectionsPaused ? "恢复列表刷新" : "暂停列表刷新")

                Button(role: .destructive) {
                    if isFiltered {
                        let ids = rows.map(\.id)
                        Task { await store.closeConnections(ids: ids) }
                    } else {
                        confirmCloseAll = true
                    }
                } label: {
                    Text(isFiltered ? "断开匹配 (\(rows.count))" : "全部断开")
                }
                .buttonStyle(.bordered)
                .disabled(rows.isEmpty)
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)

            if rows.isEmpty {
                ContentUnavailableView(
                    isFiltered ? "无匹配连接" : "暂无活跃连接",
                    systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                    description: Text(isFiltered ? "当前没有符合筛选条件的活跃连接。" : "本机发起网络连接后会在此实时展示。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(rows) { row in
                            ConnectionRowView(row: row) {
                                Task { await store.closeConnection(id: row.id) }
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 24)
                }
            }
        }
        .alert("断开所有活跃连接？", isPresented: $confirmCloseAll) {
            Button("取消", role: .cancel) {}
            Button("全部断开", role: .destructive) {
                Task { await store.closeAllConnections() }
            }
        } message: {
            Text("当前正在进行的下载、流媒体或长连接将会中断。")
        }
    }
}

private struct ConnectionRowView: View {
    let row: LiveConnectionRow
    let onClose: () -> Void

    var body: some View {
        let conn = row.connection
        let isActiveFlow = row.totalSpeed > 0
        let ruleSummary = conn.rule + (conn.rulePayload.map { $0.isEmpty ? "" : "(\($0))" } ?? "")

        HStack(spacing: 11) {
            Image(nsImage: AppIconCache.shared.icon(for: conn.metadata.processPath, processName: conn.displayProcess))
                .resizable()
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if isActiveFlow {
                        Circle()
                            .fill(AppPalette.download)
                            .frame(width: 5.5, height: 5.5)
                    }

                    Text(conn.displayHost)
                        .help(conn.displayHost)
                        .truncationMode(.middle)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)

                    if let port = conn.metadata.destinationPort, !port.isEmpty {
                        Text(":\(port)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if let net = conn.metadata.network?.uppercased() {
                        ProtocolTag(text: net, color: .secondary)
                    }
                }

                HStack(spacing: 6) {
                    Text(conn.displayProcess)
                        .help(conn.metadata.processPath ?? conn.displayProcess)
                        .lineLimit(1)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(ruleSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(ByteFormat.relativeDuration(since: row.startedAt))
                        .fixedSize()
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 2) {
                if let group = conn.chains.last, conn.chains.count > 1 {
                    Text(group)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                ProtocolTag(
                    text: conn.primaryChain,
                    color: conn.primaryChain == "DIRECT" ? .green : .accentColor
                )
            }
            .frame(maxWidth: 185, alignment: .trailing)
            .help(conn.chains.reversed().joined(separator: " → "))

            VStack(alignment: .trailing, spacing: 2) {
                if isActiveFlow {
                    Text("↓ \(ByteFormat.speed(row.downSpeed))  ↑ \(ByteFormat.speed(row.upSpeed))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(AppPalette.download)
                }
                Text("↓ \(ByteFormat.bytes(conn.download))  ↑ \(ByteFormat.bytes(conn.upload))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .frame(width: 148, alignment: .trailing)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("断开此连接")
        }
        .lineLimit(1)
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .modifier(WorkspaceTile(selected: false, radius: 11))
        .contextMenu {
            Button("复制目标地址", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                let hostPort = conn.metadata.destinationPort.map { "\(conn.displayHost):\($0)" } ?? conn.displayHost
                NSPasteboard.general.setString(hostPort, forType: .string)
            }
            Button("复制进程信息", systemImage: "terminal") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(conn.metadata.processPath ?? conn.displayProcess, forType: .string)
            }
            Button("复制命中规则", systemImage: "list.bullet.rectangle") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(ruleSummary) → \(conn.chains.reversed().joined(separator: " → "))", forType: .string)
            }
            Divider()
            Button("断开此连接", systemImage: "xmark.circle", role: .destructive, action: onClose)
        }
    }
}
