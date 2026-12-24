import SwiftUI

/// Aliases the official `SwiftUI.State<Value>` property wrapper directly so the project compiles
/// cleanly under both full Xcode and standalone macOS 27 Command Line Tools (where `SwiftUIMacros`
/// is not bundled).
typealias ViewState<Value> = SwiftUI.State<Value>

enum AppPalette {
    static let download = Color.blue
    static let upload = Color.indigo
}

/// Clean, restful neutral workspace canvas without radial glow blobs or heavy gradients.
struct AmbientGlassBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        (dark
            ? Color(red: 0.098, green: 0.102, blue: 0.112)
            : Color(red: 0.962, green: 0.966, blue: 0.974))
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
        HStack(spacing: 8) { controls() }
            .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - Clean Neutral Elevated Card Container

struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 16
    var padding: CGFloat = 16
    var tint: Color? = nil
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        content()
            .padding(padding)
            .background {
                shape.fill(dark ? Color.white.opacity(0.048) : Color.white)
                if let tint {
                    shape.fill(tint.opacity(dark ? 0.10 : 0.06))
                }
            }
            .overlay {
                shape.strokeBorder(
                    dark ? Color.white.opacity(0.085) : Color.black.opacity(0.07),
                    lineWidth: 1
                )
            }
            .shadow(
                color: dark ? .clear : .black.opacity(0.025),
                radius: 5,
                y: 1.5
            )
    }
}

// MARK: - Connection Status Indicator

struct ConnectionStatusBadge: View {
    let state: CoreConnectionState
    var activityLevel: Double = 0
    var compact: Bool = false
    @Environment(\.colorScheme) private var scheme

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
        HStack(spacing: 5) {
            LivePulseDot(state: state, activityLevel: activityLevel, size: 6.5)

            Text(labelText)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(1)
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
        .background(
            dotColor.opacity(scheme == .dark ? 0.13 : 0.10),
            in: Capsule()
        )
        .overlay {
            Capsule().strokeBorder(dotColor.opacity(0.24), lineWidth: 0.8)
        }
        .animation(Motion.snappy, value: state)
    }
}

// MARK: - Latency Delay Pill

struct DelayBadge: View {
    let delay: Int?
    let isTesting: Bool
    var onTap: (() -> Void)? = nil

    private var color: Color {
        guard let delay else { return .secondary }
        return NodeSample.Quality(delay: delay).tint
    }

    private var text: String {
        guard let delay else { return "测速" }
        if delay <= 0 { return "失败" }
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
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.75)
                    .frame(width: 11, height: 11)
                Text("测速")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 5, height: 5)
                Text(text)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(delay == nil ? .secondary : color)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(delay == nil ? 0.08 : 0.12), in: Capsule())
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
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(color == .secondary ? Color.secondary : color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

// MARK: - Clean Smooth Sparkline

struct MiniTrafficSparkline: View {
    let samples: [TrafficSample]
    var downColor: Color = AppPalette.download
    var upColor: Color = AppPalette.upload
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
                let stepX = (size.width - (showGlowingTip ? 3 : 0)) / CGFloat(max(recent.count - 1, 1))
                return recent.enumerated().map { index, sample in
                    let x = CGFloat(index) * stepX
                    let normalized = min(max(Double(sample[keyPath: key]) / ceiling, 0), 1)
                    let y = size.height - CGFloat(normalized) * (size.height - 4) - 2
                    return CGPoint(x: x, y: y)
                }
            }

            let downPts = points(for: \.down)
            let downLine = TrafficPlot.curve(downPts)
            let downArea = TrafficPlot.area(downLine, from: 0, to: downPts.last?.x ?? size.width, baseline: size.height)
            context.fill(
                downArea,
                with: .linearGradient(
                    Gradient(colors: [downColor.opacity(0.18), downColor.opacity(0.0)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            context.stroke(
                downLine,
                with: .color(downColor),
                style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
            )

            if showUpload {
                let upPts = points(for: \.up)
                context.stroke(
                    TrafficPlot.curve(upPts),
                    with: .color(upColor.opacity(0.75)),
                    style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round)
                )
            }

            if showGlowingTip, let tip = downPts.last {
                let dotRect = CGRect(x: tip.x - 1.75, y: tip.y - 1.75, width: 3.5, height: 3.5)
                context.fill(Path(ellipseIn: dotRect), with: .color(downColor))
            }
        }
    }
}

// MARK: - Clean Segmented Mode Switcher Bar

struct ModeSwitcherBar: View {
    let currentMode: ProxyMode
    var compact: Bool = false
    var showsIcons: Bool = true
    let onSelect: (ProxyMode) -> Void

    @Namespace private var modeNS
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        HStack(spacing: 3) {
            ForEach(ProxyMode.allCases) { mode in
                let isSelected = currentMode == mode
                Button {
                    withAnimation(Motion.snappy) {
                        onSelect(mode)
                    }
                } label: {
                    HStack(spacing: 5) {
                        if showsIcons {
                            Image(systemName: mode.symbolName)
                                .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                        }
                        Text(mode.localizedTitle)
                            .fixedSize()
                            .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.medium))
                    }
                    .foregroundStyle(isSelected ? Color.primary : .secondary)
                    .padding(.horizontal, showsIcons ? (compact ? 9 : 12) : 9)
                    .padding(.vertical, compact ? 5 : 6)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(dark ? Color.white.opacity(0.14) : Color.white)
                                .overlay {
                                    Capsule().strokeBorder(
                                        dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
                                        lineWidth: 0.8
                                    )
                                }
                                .shadow(color: dark ? .clear : .black.opacity(0.05), radius: 2, y: 1)
                                .matchedGeometryEffect(id: "active-mode-pill", in: modeNS)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(TactileCardButtonStyle())
            }
        }
        .padding(3)
        .background(
            dark ? Color.white.opacity(0.055) : Color.black.opacity(0.045),
            in: Capsule()
        )
        .overlay {
            Capsule().strokeBorder(dark ? Color.white.opacity(0.07) : Color.black.opacity(0.05), lineWidth: 0.8)
        }
        .animation(Motion.snappy, value: currentMode)
    }
}

// MARK: - Master Connection, TUN & System Proxy Control Deck

struct ProxyControlDeck: View {
    @Bindable var store: AppStore
    var compact: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: compact ? 6 : 10) {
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
                symbol: "globe",
                isOn: store.isSystemProxyEnabled,
                isBusy: store.isTogglingSystemProxy,
                activeColor: .blue,
                disabled: !store.connectionState.isConnected
            ) {
                Task { await store.setSystemProxyEnabled(!store.isSystemProxyEnabled) }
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
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: compact ? 12 : 14, style: .continuous)
        return Button(action: action) {
            HStack(spacing: compact ? 6 : 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: compact ? 7 : 10, style: .continuous)
                        .fill(isOn ? activeColor.opacity(0.15) : Color.primary.opacity(0.055))
                        .frame(width: compact ? 24 : 36, height: compact ? 24 : 36)
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(compact ? 0.70 : 0.82)
                    } else {
                        Image(systemName: symbol)
                            .font(compact ? .caption.weight(.semibold) : .body.weight(.semibold))
                            .foregroundStyle(isOn ? activeColor : .secondary)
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
                                .fill(isOn ? activeColor : .secondary.opacity(0.3))
                                .frame(width: 5.5, height: 5.5)
                        }
                    }

                    if !compact {
                        Text(verbatim: subtitle.trimmingCharacters(in: .whitespaces))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(verbatim: isOn ? "已开启" : "已关闭")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(isOn ? activeColor : .secondary)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, compact ? 8 : 13)
            .padding(.vertical, compact ? 7 : 10)
            .frame(maxWidth: .infinity)
            .background {
                shape.fill(dark ? Color.white.opacity(0.048) : Color.white)
                if isOn {
                    shape.fill(activeColor.opacity(dark ? 0.11 : 0.06))
                }
            }
            .overlay {
                shape.strokeBorder(
                    isOn
                        ? activeColor.opacity(dark ? 0.45 : 0.35)
                        : (dark ? Color.white.opacity(0.085) : Color.black.opacity(0.07)),
                    lineWidth: 1
                )
            }
            .contentShape(shape)
        }
        .buttonStyle(TactileCardButtonStyle())
        .disabled(disabled || isBusy)
        .animation(Motion.snappy, value: isOn)
    }
}
