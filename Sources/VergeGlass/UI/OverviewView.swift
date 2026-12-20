import SwiftUI

struct OverviewView: View {
    let store: AppStore

    var body: some View {
        GeometryReader { geometry in
            let narrow = geometry.size.width < 670
            ScrollView {
                VStack(spacing: 14) {
                    OverviewHeader(store: store)
                    if store.standalone { StandaloneBanner(store: store) }
                    ProxyControlDeck(store: store)
                    LiveTrafficCard(store: store, chartHeight: min(232, max(94, geometry.size.height - 536)))

                    let columns = narrow
                        ? AnyLayout(VStackLayout(spacing: 14))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                    columns {
                        ActiveProxyCard(store: store)
                        TopAppsCard(store: store)
                    }
                }
                .padding(.horizontal, narrow ? 16 : 20)
                .padding(.vertical, 16)
            }
            .scrollContentBackground(.hidden)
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
                        .font(.system(size: 25, weight: .bold, design: .rounded))
                    ConnectionStatusBadge(state: store.connectionState)
                    ProtocolTag(text: store.backendMode.title, color: .accentColor)
                }

                HStack(spacing: 12) {
                    if let profile = store.activeProfile {
                        Button {
                            store.selectedDestination = .subscriptions
                        } label: {
                            Label(profile.name, systemImage: "tray.full.fill")
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .buttonStyle(.plain)
                        .help("管理订阅 · \(profile.name)")
                    }
                    if let port = store.coreConfig?.activePort {
                        Label("端口 \(String(port))", systemImage: "cable.connector")
                            .fixedSize()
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
        GlassCard(cornerRadius: 21, padding: 16) {
            VStack(spacing: 14) {
                HStack(spacing: 16) {
                    metric("下行", symbol: "arrow.down.circle.fill", color: .cyan,
                           speed: sample?.down ?? store.currentDownSpeed,
                           peak: store.peakDownSpeed, total: store.sessionDownTotal)
                    Divider().frame(height: 40)
                    metric("上行", symbol: "arrow.up.circle.fill", color: .indigo,
                           speed: sample?.up ?? store.currentUpSpeed,
                           peak: store.peakUpSpeed, total: store.sessionUpTotal)

                    VStack(alignment: .trailing, spacing: 7) {
                        Button {
                            store.selectedDestination = .connections
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "link")
                                Text("\(store.liveConnections.count) 个连接")
                                Image(systemName: "chevron.right").font(.caption2)
                            }
                            .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.glass)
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
                    .frame(minWidth: 110, alignment: .trailing)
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
                    .font(.body.weight(.semibold))
                    .foregroundStyle(color)
                Text(name).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: parts.value)
                    .font(.system(size: 27, weight: .bold, design: .rounded).monospacedDigit())
                Text(verbatim: parts.unit)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 9) {
                Text("峰值 \(ByteFormat.speed(peak))")
                Text("累计 \(ByteFormat.bytes(total))")
            }
            .foregroundStyle(.primary.opacity(0.66))
            .font(.caption.monospacedDigit())
        }
        .lineLimit(1)
        .minimumScaleFactor(0.82)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ActiveProxyCard: View {
    let store: AppStore
    @Namespace private var selection

    var body: some View {
        let exit = store.activeExitInfo
        GlassCard(cornerRadius: 20, padding: 15) {
            VStack(alignment: .leading, spacing: 9) {
                OverviewCardHeader(title: "当前出口", icon: "paperplane.fill", actionTitle: "管理节点") {
                    store.selectedDestination = .proxies
                }

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(exit.groupName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(exit.nodeName)
                            .font(.subheadline.weight(.semibold))
                            .truncationMode(.middle)
                            .help(exit.nodeName)
                            .contentTransition(.opacity)
                    }
                    .lineLimit(1)
                    .animation(Motion.page, value: exit.nodeName)

                    Spacer(minLength: 0)
                    if exit.nodeName != "DIRECT" && exit.nodeName != "—" {
                        DelayBadge(delay: exit.delay, isTesting: store.testingProxies.contains(exit.nodeName)) {
                            Task { await store.testDelay(for: exit.nodeName) }
                        }
                        .fixedSize()
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 44)
                .background(.primary.opacity(0.055), in: .rect(cornerRadius: 11))

                if let group = store.primaryGroup, group.canManuallySelect,
                   let candidates = group.all, !candidates.isEmpty {
                    Text("快速切换")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 208), spacing: 6)], spacing: 5) {
                        ForEach(candidates.prefix(8), id: \.self) { name in
                            let selected = group.now == name
                            Button {
                                Task { await store.selectProxy(group: group.name, proxy: name) }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? Color.accentColor : .secondary.opacity(0.6))
                                    Text(name)
                                        .fontWeight(selected ? .semibold : .regular)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .font(.caption)
                                .padding(.horizontal, 9)
                                .frame(maxWidth: .infinity, minHeight: 26)
                                .background {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(Color.accentColor.opacity(0.20))
                                            .matchedGeometryEffect(id: "selection", in: selection)
                                    }
                                }
                                .background(.primary.opacity(0.045), in: .rect(cornerRadius: 9))
                                .contentShape(.rect)
                            }
                            .buttonStyle(TactileCardButtonStyle())
                            .help(name)
                        }
                    }
                    .animation(Motion.snappy, value: group.now)
                } else {
                    Text("当前模式由内核管理出口。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)
        }
    }
}

private struct TopAppsCard: View {
    let store: AppStore

    var body: some View {
        GlassCard(cornerRadius: 20, padding: 15) {
            VStack(alignment: .leading, spacing: 9) {
                OverviewCardHeader(title: "应用带宽排行", icon: "square.grid.2x2.fill", actionTitle: "查看全部") {
                    store.selectedDestination = .apps
                }
                if store.appTrafficSummaries.isEmpty {
                    ContentUnavailableView("暂无活跃连接", systemImage: "waveform.path")
                        .frame(height: 180)
                } else {
                    VStack(spacing: 4) {
                        ForEach(store.appTrafficSummaries.prefix(5)) { app in
                            Button {
                                store.selectedDestination = .apps
                            } label: {
                                HStack(spacing: 9) {
                                    Image(nsImage: AppIconCache.shared.icon(for: app.processPath, processName: app.processName))
                                        .resizable()
                                        .frame(width: 25, height: 25)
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
                                            .foregroundStyle(app.downSpeed > 0 ? Color.cyan : .secondary)
                                        Text("↑ \(ByteFormat.speed(app.upSpeed))")
                                            .foregroundStyle(app.upSpeed > 0 ? Color.indigo : .secondary)
                                    }
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .fixedSize()
                                }
                                .padding(.horizontal, 9)
                                .frame(height: 36)
                                .background(.primary.opacity(0.04), in: .rect(cornerRadius: 10))
                            }
                            .buttonStyle(TactileCardButtonStyle())
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)
        }
    }
}

private struct OverviewCardHeader: View {
    let title: String
    let icon: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack {
            Label(title, systemImage: icon).font(.headline)
            Spacer(minLength: 4)
            Button(actionTitle, action: action)
                .buttonStyle(.glass)
                .controlSize(.small)
        }
        .frame(height: 24)
    }
}
