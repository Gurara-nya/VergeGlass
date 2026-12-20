import SwiftUI

/// Aliases the official `SwiftUI.State<Value>` property wrapper directly so the project compiles
/// cleanly under both full Xcode and standalone macOS 27 Command Line Tools (where `SwiftUIMacros`
/// is not bundled).
typealias ViewState<Value> = SwiftUI.State<Value>

// The backdrop has no fixed layout size and never observes one-second traffic samples.
struct AmbientGlassBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        LinearGradient(
            colors: dark
                ? [Color(red: 0.05, green: 0.07, blue: 0.115), Color(red: 0.075, green: 0.095, blue: 0.15)]
                : [Color(red: 0.923, green: 0.946, blue: 0.985), Color(red: 0.962, green: 0.972, blue: 0.997)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .overlay {
            RadialGradient(colors: [.cyan.opacity(dark ? 0.14 : 0.12), .clear],
                           center: UnitPoint(x: 0.82, y: 0.13), startRadius: 0, endRadius: 440)
        }
        .overlay {
            RadialGradient(colors: [.indigo.opacity(dark ? 0.19 : 0.11), .clear],
                           center: UnitPoint(x: 0.26, y: 0.86), startRadius: 0, endRadius: 480)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Keep controls legible and move them below the title on narrow windows.
struct PageHeader<Heading: View, Controls: View>: View {
    @ViewBuilder var heading: () -> Heading
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                heading().fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                actions
            }
            VStack(alignment: .leading, spacing: 12) {
                heading()
                actions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var actions: some View {
        HStack(spacing: 10) { controls() }
            .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - Native Liquid Glass Card Container

struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 22
    var padding: CGFloat = 18
    var tint: Color? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let glass: Glass = tint.map { Glass.regular.tint($0) } ?? .regular

        content()
            .padding(padding)
            .glassEffect(glass, in: shape)
    }
}

// MARK: - Connection Status Indicator

struct ConnectionStatusBadge: View {
    let state: CoreConnectionState
    var activityLevel: Double = 0
    var compact: Bool = false

    private var dotColor: Color {
        switch state {
        case .connected: return .green
        case .connecting: return .orange
        case .disconnected: return .red
        }
    }

    private var labelText: String {
        switch state {
        case .connected(let version):
            return compact ? "已连接" : "Mihomo \(version)"
        case .connecting:
            return "连接中…"
        case .disconnected:
            return "未连接"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            LivePulseDot(state: state, activityLevel: activityLevel, size: 6.5)

            Text(labelText)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .contentTransition(.interpolate)
        }
        .padding(.leading, 7)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
        .glassEffect(.regular.tint(dotColor.opacity(0.14)), in: Capsule())
        .animation(Motion.morph, value: state)
    }
}

// MARK: - Latency Delay Pill

struct DelayBadge: View {
    let delay: Int?
    let isTesting: Bool
    var onTap: (() -> Void)? = nil

    private var color: Color {
        guard let delay else { return .secondary }
        if delay < 0 { return .red }
        if delay < 120 { return .green }
        if delay < 280 { return .orange }
        return .red
    }

    private var text: String {
        guard let delay else { return "测速" }
        if delay < 0 { return "超时" }
        return "\(delay) ms"
    }

    var body: some View {
        Group {
            if let onTap {
                Button(action: onTap) {
                    pillBody
                }
                .buttonStyle(TactileCardButtonStyle())
            } else {
                pillBody
            }
        }
    }

    private var pillBody: some View {
        HStack(spacing: 4) {
            if isTesting {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .symbolEffect(.pulse, options: .repeating)
                Text("测速")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 5, height: 5)
                    .shadow(color: delay != nil ? color.opacity(0.6) : .clear, radius: 2)
                Text(text)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(delay == nil ? .secondary : color)
                    .contentTransition(.numericText(value: Double(delay ?? 0)))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(delay == nil ? 0.08 : 0.14), in: Capsule())
        .animation(Motion.snappy, value: delay)
        .animation(Motion.snappy, value: isTesting)
    }
}

// MARK: - Protocol Tag Pill

struct ProtocolTag: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(text)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }
}

// MARK: - Smooth Catmull-Rom Fluid Sparkline with Glowing Live Tip

struct MiniTrafficSparkline: View {
    let samples: [TrafficSample]
    var downColor: Color = .cyan
    var upColor: Color = .indigo
    var showUpload: Bool = true
    var showGlowingTip: Bool = true

    var body: some View {
        let recent = samples.suffix(26)
        let instantMax = max(
            Double(recent.reduce(Int64(0)) { max($0, $1.down, showUpload ? $1.up : 0) }),
            1024.0
        )

        Canvas { context, size in
            guard recent.count >= 2 else { return }
            let ceiling = instantMax * 1.12

            func points(for key: KeyPath<TrafficSample, Int64>) -> [CGPoint] {
                let stepX = (size.width - (showGlowingTip ? 4 : 0)) / CGFloat(max(recent.count - 1, 1))
                return recent.enumerated().map { index, sample in
                    let x = CGFloat(index) * stepX
                    let normalized = min(max(Double(sample[keyPath: key]) / ceiling, 0), 1)
                    let y = size.height - CGFloat(normalized) * (size.height - 5) - 2.5
                    return CGPoint(x: x, y: y)
                }
            }

            let downPts = points(for: \.down)
            let downLine = TrafficPlot.curve(downPts)
            let downArea = TrafficPlot.area(downLine, from: 0, to: downPts.last?.x ?? size.width, baseline: size.height)
            context.fill(
                downArea,
                with: .linearGradient(
                    Gradient(colors: [downColor.opacity(0.36), downColor.opacity(0.01)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            context.stroke(
                downLine,
                with: .color(downColor),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )

            if showUpload {
                let upPts = points(for: \.up)
                context.stroke(
                    TrafficPlot.curve(upPts),
                    with: .color(upColor.opacity(0.85)),
                    style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
                )
            }

            if showGlowingTip, let tip = downPts.last {
                let haloRect = CGRect(x: tip.x - 4.5, y: tip.y - 4.5, width: 9, height: 9)
                context.fill(Path(ellipseIn: haloRect), with: .color(downColor.opacity(0.28)))
                let dotRect = CGRect(x: tip.x - 2, y: tip.y - 2, width: 4, height: 4)
                context.fill(Path(ellipseIn: dotRect), with: .color(downColor))
            }
        }
    }
}

// MARK: - Mode Switcher Pill Bar with Sliding Liquid Glass Selection Capsule

struct ModeSwitcherBar: View {
    let currentMode: ProxyMode
    var compact: Bool = false
    var showsIcons: Bool = true
    let onSelect: (ProxyMode) -> Void

    @Namespace private var modeNS

    var body: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 4) {
                ForEach(ProxyMode.allCases) { mode in
                    let isSelected = currentMode == mode
                    Button {
                        withAnimation(Motion.bouncy) {
                            onSelect(mode)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if showsIcons {
                                Image(systemName: mode.symbolName)
                                    .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                                    .symbolEffect(.bounce, value: isSelected)
                            }
                            Text(mode.localizedTitle)
                                .fixedSize()
                                .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                        }
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .padding(.horizontal, showsIcons ? (compact ? 10 : 13) : 9)
                        .padding(.vertical, compact ? 6 : 7)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color.accentColor.opacity(0.22))
                                    .glassEffect(.regular.tint(.accentColor.opacity(0.26)), in: Capsule())
                                    .matchedGeometryEffect(id: "active-mode-pill", in: modeNS)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(TactileCardButtonStyle())
                }
            }
            .padding(3)
            .glassEffect(.regular, in: Capsule())
        }
        .animation(Motion.bouncy, value: currentMode)
    }
}

// MARK: - Master Connection, TUN & System Proxy Liquid Glass Control Deck

struct ProxyControlDeck: View {
    @Bindable var store: AppStore
    var compact: Bool = false

    var body: some View {
        GlassEffectContainer(spacing: compact ? 6 : 12) {
            HStack(spacing: compact ? 6 : 12) {
                controlTile(
                    title: compact ? "代理接管" : (store.isProxyConnected ? "已连接" : "已暂停"),
                    subtitle: compact ? (store.isProxyConnected ? "点击断开" : "点击开启") : store.takeoverSummaryText,
                    symbol: store.isProxyConnected ? "power.circle.fill" : "power.circle",
                    isOn: store.isProxyConnected,
                    isBusy: store.isTogglingMaster,
                    activeColor: .green,
                    disabled: !store.connectionState.isConnected
                ) {
                    Task { await store.setMasterProxyEnabled(!store.isProxyConnected) }
                }

                controlTile(
                    title: compact ? "TUN" : "TUN 模式",
                    subtitle: store.isTunEnabled
                        ? (store.coreConfig?.tun?.device ?? "utun 已接管")
                        : "虚拟网卡接管",
                    symbol: "shield.lefthalf.filled",
                    isOn: store.isTunEnabled,
                    isBusy: store.isTogglingTun,
                    activeColor: .teal,
                    disabled: !store.connectionState.isConnected
                ) {
                    Task { await store.setTunEnabled(!store.isTunEnabled) }
                }

                controlTile(
                    title: "系统代理",
                    subtitle: store.isSystemProxyEnabled
                        ? ":\(store.systemProxyStatus.port ?? store.coreConfig?.activePort ?? 7897) \(store.systemProxyStatus.primaryServiceName ?? "")"
                        : "HTTP / SOCKS5",
                    symbol: "globe.badge.chevron.backward",
                    isOn: store.isSystemProxyEnabled,
                    isBusy: store.isTogglingSystemProxy,
                    activeColor: .blue,
                    disabled: !store.connectionState.isConnected
                ) {
                    Task { await store.setSystemProxyEnabled(!store.isSystemProxyEnabled) }
                }
            }
        }
    }

    private func controlTile(
        title: String,
        subtitle: String,
        symbol: String,
        isOn: Bool,
        isBusy: Bool,
        activeColor: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 15 : 20, style: .continuous)
        return Button(action: action) {
            HStack(spacing: compact ? 5 : 12) {
                ZStack {
                    Circle()
                        .fill(isOn ? activeColor.opacity(0.22) : Color.primary.opacity(0.07))
                        .frame(width: compact ? 24 : 38, height: compact ? 24 : 38)
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(compact ? 0.72 : 0.85)
                    } else {
                        Image(systemName: symbol)
                            .font(compact ? .caption.weight(.bold) : .body.weight(.semibold))
                            .foregroundStyle(isOn ? activeColor : .secondary)
                            .symbolEffect(.bounce, value: isOn)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(verbatim: title)
                            .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if !compact {
                            Circle()
                                .fill(isOn ? activeColor : .secondary.opacity(0.35))
                                .frame(width: 6, height: 6)
                                .shadow(color: isOn ? activeColor.opacity(0.6) : .clear, radius: 3)
                        }
                    }

                    if !compact {
                        Text(verbatim: subtitle.trimmingCharacters(in: .whitespaces))
                            .font(.caption)
                            .foregroundStyle(.primary.opacity(0.66))
                            .lineLimit(1)
                    } else {
                        Text(verbatim: isOn ? "已开启" : "已关闭")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(isOn ? activeColor : .secondary)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, compact ? 7 : 14)
            .padding(.vertical, compact ? 8 : 10)
            .frame(maxWidth: .infinity)
            .contentShape(shape)
        }
        .buttonStyle(TactileCardButtonStyle())
        .disabled(disabled || isBusy)
        .glassEffect(
            isOn
                ? .regular.tint(activeColor.opacity(0.22)).interactive()
                : .regular.interactive(),
            in: shape
        )
        .overlay {
            if isOn {
                shape.strokeBorder(activeColor.opacity(0.45), lineWidth: 1.1)
            }
        }
        .animation(Motion.bouncy, value: isOn)
    }
}
