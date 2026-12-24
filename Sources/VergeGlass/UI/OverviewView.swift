import AppKit
import SwiftUI

struct OverviewView: View {
    let store: AppStore

    var body: some View {
        GeometryReader { geometry in
            let narrow = geometry.size.width < 670
            ScrollView {
                VStack(spacing: 12) {
                    OverviewHeader(store: store)
                    if store.standalone { StandaloneBanner(store: store) }
                    ProxyControlDeck(store: store)
                    LiveTrafficCard(store: store, chartHeight: min(220, max(96, geometry.size.height - 536)))

                    let columns = narrow
                        ? AnyLayout(VStackLayout(spacing: 12))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                    columns {
                        ActiveProxyCard(store: store)
                        TopAppsCard(store: store)
                    }
                }
                .padding(.horizontal, narrow ? 16 : 22)
                .padding(.vertical, 18)
            }
        }
    }
}

private struct OverviewHeader: View {
    let store: AppStore

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text("网络概览")
                        .font(.system(size: 22, weight: .bold))
                    ConnectionStatusBadge(state: store.connectionState)
                    ProtocolTag(text: store.backendMode.title, color: .secondary)
                }

                HStack(spacing: 12) {
                    if let profile = store.activeProfile {
                        Button {
                            store.selectedDestination = .subscriptions
                        } label: {
                            Label(profile.name, systemImage: "tray.full")
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .buttonStyle(.plain)
                        .help("管理订阅 · \(profile.name)")
                    }
                    if let port = store.coreConfig?.activePort {
                        Menu {
                            Button("复制终端代理命令 (export)") {
                                store.copyProxyEnvCommand()
                            }
                            Button("复制 HTTP 代理地址") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("http://127.0.0.1:\(port)", forType: .string)
                                store.showToast("已复制 http://127.0.0.1:\(port)")
                            }
                            Button("复制 SOCKS5 代理地址") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("socks5://127.0.0.1:\(port)", forType: .string)
                                store.showToast("已复制 socks5://127.0.0.1:\(port)")
                            }
                        } label: {
                            Label("端口 \(String(port))", systemImage: "cable.connector")
                                .fixedSize()
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("点击复制本机代理端口与终端环境变量")
                    }
                    if store.memoryInUse > 0 {
                        Label(ByteFormat.bytes(store.memoryInUse), systemImage: "memorychip")
                            .fixedSize()
                            .help("内核内存占用")
                    }
                }
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            ModeSwitcherBar(currentMode: store.currentMode) { mode in
                Task { await store.setMode(mode) }
            }
            .fixedSize()
        }
    }
}

private struct LiveTrafficCard: View {
    let store: AppStore
    let chartHeight: CGFloat
    @ViewState private var hoveredIndex: Int?

    var body: some View {
        let samples = store.trafficHistory
        let sample = hoveredIndex.flatMap { samples.indices.contains($0) ? samples[$0] : nil }
        GlassCard(cornerRadius: 15, padding: 16) {
            VStack(spacing: 14) {
                HStack(spacing: 16) {
                    metric("下行", symbol: "arrow.down.circle.fill", color: AppPalette.download,
                           speed: sample?.down ?? store.currentDownSpeed,
                           peak: store.peakDownSpeed, total: store.sessionDownTotal)
                    Divider().frame(height: 38)
                    metric("上行", symbol: "arrow.up.circle.fill", color: AppPalette.upload,
                           speed: sample?.up ?? store.currentUpSpeed,
                           peak: store.peakUpSpeed, total: store.sessionUpTotal)

                    VStack(alignment: .trailing, spacing: 6) {
                        Button {
                            store.selectedDestination = .connections
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "link")
                                Text("\(store.liveConnections.count) 个连接")
                                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                            }
                            .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        if let sample {
                            Text(sample.timestamp, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute().second())
                                .foregroundStyle(.primary)
                        } else {
                            Text("最近 60 秒")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 108, alignment: .trailing)
                    .fixedSize()
                }

                FluidThroughputChart(samples: samples, hoveredIndex: hoveredIndex) {
                    hoveredIndex = $0
                }
                .frame(height: chartHeight)
            }
        }
    }

    private func metric(_ name: String, symbol: String, color: Color,
                        speed: Int64, peak: Int64, total: Int64) -> some View {
        let parts = ByteFormat.speedComponents(speed)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: symbol)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(color)
                Text(name).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: parts.value)
                    .font(.system(size: 25, weight: .bold).monospacedDigit())
                Text(verbatim: parts.unit)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 10) {
                Text("峰值 \(ByteFormat.speed(peak))")
                Text("累计 \(ByteFormat.bytes(total))")
            }
            .foregroundStyle(.secondary)
            .font(.caption.monospacedDigit())
        }
        .lineLimit(1)
        .minimumScaleFactor(0.82)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ActiveProxyCard: View {
    let store: AppStore

    private func quickCandidates(for group: ProxyItem) -> [String] {
        var seen = Set<String>()
        let valid = (group.all ?? []).filter { name in
            guard seen.insert(name).inserted else { return false }
            if let item = store.proxies[name], ["Reject", "RejectDrop", "Pass"].contains(item.type) {
                return false
            }
            return true
        }
        var picked = Array(valid.prefix(8))
        if let active = group.now, valid.contains(active), !picked.contains(active) {
            if picked.count >= 8 { picked.removeLast() }
            picked.insert(active, at: 0)
        }
        return picked
    }

    var body: some View {
        let exit = store.activeExitInfo
        let primary = store.primaryGroup
        GlassCard(cornerRadius: 15, padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("当前出口", systemImage: "paperplane.fill")
                        .font(.headline)
                    Spacer(minLength: 4)
                    if let primary {
                        Button {
                            Task { await store.testGroupDelays(group: primary) }
                        } label: {
                            Image(systemName: "bolt")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.isTestingGroup || !store.connectionState.isConnected)
                        .help("测试当前策略组延迟")
                    }
                    Button("管理节点") {
                        if let primary { store.selectedProxyGroupName = primary.name }
                        store.selectedDestination = .proxies
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(height: 24)

                HStack(spacing: 8) {
                    Button {
                        if let primary { store.selectedProxyGroupName = primary.name }
                        store.selectedDestination = .proxies
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(exit.groupName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(exit.nodeName)
                                .font(.subheadline.weight(.semibold))
                                .truncationMode(.middle)
                        }
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("点击前往策略组 · \(exit.nodeName)")

                    if exit.nodeName != "DIRECT" && exit.nodeName != "—" {
                        DelayBadge(delay: exit.delay, isTesting: store.testingProxies.contains(exit.nodeName)) {
                            Task { await store.testDelay(for: exit.nodeName) }
                        }
                        .fixedSize()
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 44)
                .background(.primary.opacity(0.04), in: .rect(cornerRadius: 9))

                if let group = primary, group.canManuallySelect {
                    let candidates = quickCandidates(for: group)
                    if !candidates.isEmpty {
                        HStack {
                            Text("快速切换")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if (group.all?.count ?? 0) > candidates.count {
                                Button("全部 \(group.all?.count ?? 0) 个 ›") {
                                    store.selectedProxyGroupName = group.name
                                    store.selectedDestination = .proxies
                                }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 220), spacing: 6)], spacing: 6) {
                            ForEach(candidates, id: \.self) { name in
                                let selected = group.now == name
                                let delay = store.effectiveDelay(for: name)
                                Button {
                                    guard !selected else { return }
                                    Task { await store.selectProxy(group: group.name, proxy: name) }
                                } label: {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(selected ? Color.accentColor : .secondary.opacity(0.35))
                                            .frame(width: 6, height: 6)
                                        Text(name)
                                            .fontWeight(selected ? .semibold : .regular)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 2)
                                        if let delay, delay > 0 {
                                            Text(verbatim: "\(delay)")
                                                .font(.system(size: 10, weight: .medium).monospacedDigit())
                                                .foregroundStyle(NodeSample.Quality(delay: delay).tint)
                                        }
                                    }
                                    .font(.caption)
                                    .padding(.horizontal, 9)
                                    .frame(maxWidth: .infinity, minHeight: 27)
                                    .background(
                                        selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.038),
                                        in: .rect(cornerRadius: 7)
                                    )
                                    .overlay {
                                        if selected {
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                                        }
                                    }
                                    .contentShape(.rect)
                                }
                                .buttonStyle(TactileCardButtonStyle())
                                .help(name)
                            }
                        }
                    }
                } else {
                    Text("当前模式由内核自动管理出口。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 224, alignment: .topLeading)
        }
    }
}

private struct TopAppsCard: View {
    let store: AppStore

    var body: some View {
        GlassCard(cornerRadius: 15, padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("应用带宽排行", systemImage: "square.grid.2x2")
                        .font(.headline)
                    Spacer(minLength: 4)
                    Button("查看全部") {
                        store.selectedDestination = .apps
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(height: 24)

                if store.appTrafficSummaries.isEmpty {
                    ContentUnavailableView("暂无活跃连接", systemImage: "waveform.path")
                        .frame(height: 176)
                } else {
                    VStack(spacing: 5) {
                        ForEach(store.appTrafficSummaries.prefix(5)) { app in
                            Button {
                                store.selectedDestination = .apps
                            } label: {
                                HStack(spacing: 9) {
                                    Image(nsImage: AppIconCache.shared.icon(for: app.processPath, processName: app.processName))
                                        .resizable()
                                        .frame(width: 24, height: 24)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(app.processName)
                                            .font(.subheadline.weight(.medium))
                                        Text("\(app.connectionCount) 连接 · \(app.primaryProxies.first ?? "DIRECT")")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    .lineLimit(1)
                                    Spacer(minLength: 0)
                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text("↓ \(ByteFormat.speed(app.downSpeed))")
                                            .foregroundStyle(app.downSpeed > 0 ? AppPalette.download : .secondary)
                                        Text("↑ \(ByteFormat.speed(app.upSpeed))")
                                            .foregroundStyle(app.upSpeed > 0 ? AppPalette.upload : .secondary)
                                    }
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .fixedSize()
                                }
                                .padding(.horizontal, 9)
                                .frame(height: 36)
                                .background(.primary.opacity(0.035), in: .rect(cornerRadius: 8))
                                .contentShape(.rect)
                            }
                            .buttonStyle(TactileCardButtonStyle())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 224, alignment: .topLeading)
        }
    }
}
