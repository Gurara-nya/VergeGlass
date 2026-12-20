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

    private var filtered: [LiveConnectionRow] {
        let items = !activeSpeedOnly && searchText.isEmpty ? store.liveConnections : store.liveConnections.filter { row in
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
                VStack(alignment: .leading, spacing: 3) {
                    Text("实时连接")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                    ConnectionSummary(store: store, count: rows.count)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } controls: {
                TextField("搜索域名 / 进程 / 节点 / 规则…", text: $searchText)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(width: 210)
                    .glassEffect(.regular, in: Capsule())

                Picker("排序", selection: $sortMode) {
                    ForEach(ConnectionSort.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 112)
                .help("排序方式")

                Toggle("仅看活跃", isOn: $activeSpeedOnly)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                Button(role: .destructive) {
                    Task { await store.closeAllConnections() }
                } label: {
                    Label("全部断开", systemImage: "xmark.octagon")
                }
                .buttonStyle(.glass)
                .disabled(store.liveConnections.isEmpty)
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)

            if rows.isEmpty {
                ContentUnavailableView(
                    "无匹配连接",
                    systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                    description: Text("当前没有符合筛选条件的活跃连接。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(rows) { row in
                            ConnectionGlassRow(row: row) {
                                Task { await store.closeConnection(id: row.id) }
                            }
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
}

private struct ConnectionSummary: View {
    let store: AppStore
    let count: Int

    var body: some View {
        Text("\(count) / \(store.liveConnections.count) 条连接 · 累计 ↓ \(ByteFormat.bytes(store.sessionDownTotal))  ↑ \(ByteFormat.bytes(store.sessionUpTotal))")
    }
}

private struct ConnectionGlassRow: View {
    let row: LiveConnectionRow
    let onClose: () -> Void
    @ViewState private var isHovering = false

    var body: some View {
        let conn = row.connection
        let isActiveFlow = row.totalSpeed > 0
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        HStack(spacing: 12) {
            Image(nsImage: AppIconCache.shared.icon(for: conn.metadata.processPath, processName: conn.displayProcess))
                .resizable()
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if isActiveFlow {
                        Circle()
                            .fill(.cyan)
                            .frame(width: 6, height: 6)
                            .shadow(color: .cyan.opacity(0.65), radius: 2)
                    }

                    Text(conn.displayHost)
                        .help(conn.displayHost)
                        .truncationMode(.middle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    if let port = conn.metadata.destinationPort, !port.isEmpty {
                        Text(":\(port)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if let net = conn.metadata.network?.uppercased() {
                        ProtocolTag(text: net, color: net == "UDP" ? .teal : .blue)
                    }
                }

                HStack(spacing: 6) {
                    Text(conn.displayProcess)
                        .help(conn.displayProcess)
                        .lineLimit(1)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(conn.rule + (conn.rulePayload.map { $0.isEmpty ? "" : "(\($0))" } ?? ""))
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
                ProtocolTag(text: conn.primaryChain, color: conn.primaryChain == "DIRECT" ? .green : .purple)
            }
            .frame(maxWidth: 190, alignment: .trailing)
            .help(conn.chains.reversed().joined(separator: " → "))

            VStack(alignment: .trailing, spacing: 2) {
                if isActiveFlow {
                    Text("↓ \(ByteFormat.speed(row.downSpeed))  ↑ \(ByteFormat.speed(row.upSpeed))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.cyan)
                }
                Text("↓ \(ByteFormat.bytes(conn.download))  ↑ \(ByteFormat.bytes(conn.upload))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: 150, alignment: .trailing)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .opacity(isHovering ? 1.0 : 0.65)
            .help("断开此连接")
        }
        .lineLimit(1)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.primary.opacity(isHovering ? 0.10 : 0.055), in: shape)
        .background(Color.cyan.opacity(isActiveFlow ? 0.045 : 0), in: shape)
        .animation(Motion.hover, value: isHovering)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
