import SwiftUI

extension NodeSample.Quality {
    var tint: Color {
        switch self {
        case .fast: Color(red: 0.12, green: 0.73, blue: 0.52)
        case .normal: Color(red: 0.92, green: 0.71, blue: 0.13)
        case .slow: Color(red: 0.98, green: 0.48, blue: 0.16)
        case .failed: Color(red: 0.92, green: 0.28, blue: 0.35)
        }
    }

    var legend: String {
        switch self {
        case .fast: "< 120 ms"
        case .normal: "120–279 ms"
        case .slow: "≥ 280 ms"
        case .failed: "失败"
        }
    }
}

struct FollowButton: View {
    let monitor: NodeMonitor
    let name: String

    var body: some View {
        let followed = monitor.followed.contains(name)
        Button {
            Task { await monitor.toggle(name) }
        } label: {
            Image(systemName: followed ? "star.fill" : "star")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(followed ? Color.orange : .secondary)
                .frame(width: 24, height: 24)
                .contentShape(.rect)
                .contentTransition(.opacity)
                .animation(Motion.page, value: followed)
        }
        .buttonStyle(TactileCardButtonStyle())
        .disabled(!monitor.ready)
        .help(followed ? "取消关注，保留已有记录" : "关注此节点，每分钟自动测速")
        .accessibilityLabel((followed ? "取消关注 " : "关注 ") + name)
    }
}

struct QualityLegend: View {
    var body: some View {
        HStack(spacing: 13) {
            ForEach(NodeSample.Quality.allCases, id: \.self) { category in
                HStack(spacing: 4) {
                    Circle().fill(category.tint).frame(width: 7, height: 7)
                    Text(category.legend)
                }
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .fixedSize()
    }
}

/// Every filled position corresponds to one real measurement. Empty positions
/// belong to the left margin, never synthesized downtime during sleep.
struct NodeDots: View {
    let samples: [NodeSample]
    let columns: Int
    var detailed = false
    var focus: Date?
    var inspect: ((Date?) -> Void)?
    var pin: ((Date) -> Void)?

    private var rows: Int { max(1, (samples.count + columns - 1) / columns) }
    private var padding: Int { rows * columns - samples.count }
    private var stepY: CGFloat { detailed ? 13 : 12 }

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let stepX = size.width / CGFloat(columns)
                let radius = min(detailed ? 4.4 : 3.5, stepX * 0.38)
                let empty = Color.primary.opacity(0.105)
                for slot in 0..<(rows * columns) {
                    let index = slot - padding
                    let x = (CGFloat(slot % columns) + 0.5) * stepX
                    let y = (CGFloat(slot / columns) + 0.5) * stepY
                    let dot = CGRect(x: x-radius, y: y-radius, width: radius*2, height: radius*2)
                    let sample = index >= 0 ? samples[index] : nil
                    context.fill(Path(ellipseIn: dot), with: .color(sample?.quality.tint ?? empty))
                    if let sample, sample.time == focus {
                        context.stroke(Path(ellipseIn: dot.insetBy(dx: -1.5, dy: -1.5)), with: .color(.primary), lineWidth: 1)
                    }
                }
            }
            .contentShape(.rect)
            .onContinuousHover { phase in
                guard let inspect else { return }
                switch phase {
                case .active(let point): inspect(sampleTime(at: point, width: geo.size.width))
                case .ended: inspect(nil)
                }
            }
            .onTapGesture { location in
                if let date = sampleTime(at: location, width: geo.size.width) { pin?(date) }
            }
        }
        .frame(height: stepY * CGFloat(rows))
        .allowsHitTesting(detailed)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("最近 \(samples.count) 次测速，失败 \(samples.lazy.filter { $0.delay == nil }.count) 次")
    }

    private func sampleTime(at point: CGPoint, width: CGFloat) -> Date? {
        guard width > 0, point.x >= 0, point.x < width, point.y >= 0 else { return nil }
        let index = Int(point.y / stepY) * columns + Int(point.x / width * CGFloat(columns)) - padding
        return samples.indices.contains(index) ? samples[index].time : nil
    }
}

struct NodeHistoryDetail: View {
    let store: AppStore
    let name: String
    let dismiss: () -> Void

    @ViewState private var hours = 1
    @ViewState private var hovered: Date?
    @ViewState private var pinned: Date?
    @ViewState private var confirmClear = false
    @ReducedMotion private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let cutoff = timeline.date.addingTimeInterval(-3600 * Double(hours))
            let all = store.nodeMonitor.history[name] ?? []
            let samples = Array(all.drop(while: { $0.time < cutoff }))
            let summary = NodeSummary(samples)
            let focused = (pinned ?? hovered).flatMap { time in samples.first { $0.time == time } } ?? samples.last
            VStack(alignment: .leading, spacing: 14) {
                header
                HStack(spacing: 0) {
                    metric("成功率", summary.availability.map { String(format: "%.1f%%", $0) } ?? "—")
                    Divider().frame(height: 30)
                    metric("平均延迟", milliseconds(summary.average))
                    Divider().frame(height: 30)
                    metric("最低 / 最高", extremes(summary))
                    Divider().frame(height: 30)
                    metric("失败 / 总次数", "\(summary.failures) / \(summary.count)")
                }
                .padding(.vertical, 11)
                .background(.primary.opacity(0.038), in: .rect(cornerRadius: 11))

                if samples.isEmpty {
                    Label("这段时间还没有记录。点击测速，或点星标每分钟自动检查。", systemImage: "clock")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                } else {
                    HStack(spacing: 8) {
                        if let sample = focused {
                            Circle().fill(sample.quality.tint).frame(width: 8, height: 8)
                            Text(sample.time, format: .dateTime.month().day().hour().minute().second())
                            Text(sample.source == .scheduled ? "自动" : "手动").foregroundStyle(.secondary)
                            Text(sample.delay.map { "\($0) ms" } ?? "检测失败")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                        if pinned != nil {
                            Button("回到最新") { pinned = nil; hovered = nil }.buttonStyle(.link)
                        } else {
                            Text("悬停查看 · 点击固定").foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout.monospacedDigit())
                    NodeDots(samples: samples, columns: 60, detailed: true, focus: focused?.time,
                             inspect: { hovered = $0 }, pin: { pinned = pinned == $0 ? nil : $0 })
                    HStack {
                        Text(samples.first?.time ?? timeline.date, style: .time)
                        Spacer()
                        Text("按检测顺序排列，最新在右下")
                        Spacer()
                        Text(samples.last?.time ?? timeline.date, style: .time)
                    }
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                HStack {
                    QualityLegend()
                    Spacer()
                    Button("清空此节点记录") { confirmClear = true }
                        .font(.caption)
                        .buttonStyle(.link)
                        .disabled(all.isEmpty)
                }
            }
            .padding(16)
            .background(Color.accentColor.opacity(0.045), in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.25), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : Motion.page, value: hours)
        }
        .onChange(of: hours) { _, _ in pinned = nil; hovered = nil }
        .alert("清空此节点最近 24 小时的记录？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空记录", role: .destructive) { Task { await store.nodeMonitor.clear(name) } }
        } message: {
            Text("此操作不会取消关注，也不会更改代理选择。")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            FollowButton(monitor: store.nodeMonitor, name: name)
            Text(verbatim: name).font(.headline).lineLimit(1).truncationMode(.middle).help(name)
            Spacer(minLength: 0)
            Picker("查看范围", selection: $hours) {
                ForEach([1, 6, 24], id: \.self) { Text("\($0) 小时").tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            Button { Task { await store.testDelay(for: name) } } label: {
                Label(store.testingProxies.contains(name) ? "检测中" : "测速", systemImage: "bolt.fill")
            }
            .buttonStyle(.bordered)
            .disabled(store.testingProxies.contains(name) || !store.connectionState.isConnected || store.proxies[name]?.canMonitor != true)
            Button(action: dismiss) { Image(systemName: "chevron.up").frame(width: 22, height: 22) }
                .buttonStyle(.plain).help("收起历史").accessibilityLabel("收起历史")
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                .minimumScaleFactor(0.7).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private func milliseconds(_ value: Int?) -> String { value.map { "\($0) ms" } ?? "—" }
    private func extremes(_ summary: NodeSummary) -> String {
        guard let best = summary.best, let worst = summary.worst else { return "—" }
        return "\(best) / \(worst) ms"
    }
}
