import AppKit
import SwiftUI

struct FloatingHUDView: View {
    let store: AppStore
    let presentation: HUDPresentation
    @ReducedMotion private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let layout = presentation.layout
        let viewport = presentation.viewport
        surface(layout)
            .scaleEffect(presentation.visible || reduceMotion ? 1 : 0.97)
            .opacity(presentation.visible ? 1 : 0)
            .offset(x: layout.frame.minX, y: -layout.frame.maxY)
            .animation(reduceMotion ? nil : QuickNodeTray.motion, value: layout)
            .offset(x: -viewport.minX, y: viewport.maxY)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(.rect)
            .onHover { _ in presentation.controller?.updateHover() }
    }

    private func surface(_ layout: HUDLayout) -> some View {
        let dark = scheme == .dark
        let size = layout.frame.size
        let tab = layout.mode == .tab
        let alignment: Alignment = layout.opensUp ? .bottom : .top
        let direction: CGFloat = layout.opensUp ? -1 : 1
        let header = HUDLayout.headerHeight
        let controls = HUDLayout.controlsHeight
        let radius: CGFloat = tab ? 8 : (layout.mode == .compact ? 25 : 19)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return Color.clear
            .frame(width: size.width, height: size.height)
            .overlay(alignment: alignment) {
                if !tab {
                    HStack(spacing: 8) {
                        HUDMeters(store: store, expanded: layout.mode.expanded)
                            .overlay { HUDDragRegion(presentation: presentation) }
                            .help("拖动网速区移动胶囊，靠近屏幕边缘松开以吸附")
                        Divider().frame(height: 24).opacity(0.45)
                        HUDNodePicker(store: store, isOpen: layout.mode == .nodes) {
                            presentation.controller?.toggleNodes()
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(width: size.width, height: header)
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }
            }
            .overlay(alignment: alignment) {
                if layout.mode.expanded {
                    HUDControls(store: store)
                        .padding(.horizontal, 12)
                        .padding(layout.opensUp ? .top : .bottom, 7)
                        .frame(width: size.width, height: controls)
                        .offset(y: direction * header)
                        .transition(.opacity.combined(with: .offset(y: -direction * 8)))
                }
            }
            .overlay(alignment: alignment) {
                if layout.mode == .nodes {
                    QuickNodeTray(
                        store: store,
                        allowsSearch: false,
                        onClose: { presentation.controller?.closeNodes() },
                        onCountChange: { presentation.controller?.refreshTraySize() }
                    )
                    .frame(width: size.width, height: max(0, size.height - header - controls))
                    .offset(y: direction * (header + controls))
                    .transition(QuickNodeTray.transition(opensUp: layout.opensUp))
                }
            }
            .overlay {
                if tab {
                    HUDEdgeIndicator(store: store, vertical: layout.edge?.vertical == true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(.rect)
                        .onTapGesture { presentation.controller?.revealTab() }
                        .transition(.opacity)
                }
            }
            .background(.regularMaterial, in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
    }
}

private struct HUDEdgeIndicator: View {
    let store: AppStore
    let vertical: Bool

    private var connection: (tint: Color, description: String) {
        switch store.connectionState {
        case .connected:
            return store.isProxyConnected ? (.green, "代理已接管") : (.yellow, "接管已暂停")
        case .connecting: return (.orange, "正在连接")
        case .disconnected: return (.red, "内核未连接")
        }
    }

    var body: some View {
        let exit = store.activeExitInfo
        let connected = store.connectionState.isConnected
        let testing = connected && store.testingProxies.contains(exit.nodeName)
        let latency = NodeLatency(delay: connected ? exit.delay : nil, testing: testing)
        let stack = vertical ? AnyLayout(VStackLayout(spacing: 5)) : AnyLayout(HStackLayout(spacing: 5))
        let info = connection
        stack {
            Circle()
                .fill(info.tint)
                .frame(width: 6.5, height: 6.5)
            Capsule()
                .fill(.primary.opacity(0.20))
                .frame(width: vertical ? 8 : 1, height: vertical ? 1 : 8)
            if testing {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: vertical ? 10 : 20, height: vertical ? 20 : 10)
            } else {
                LatencyBars(status: latency, vertical: vertical, compact: false)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("展开悬浮胶囊")
        .accessibilityValue("\(info.description)，\(latency.text)")
        .help("\(info.description) · \(latency.text)")
    }
}

private struct HUDMeters: View {
    let store: AppStore
    let expanded: Bool

    var body: some View {
        HStack(spacing: 7) {
            LivePulseDot(state: store.connectionState, activityLevel: store.trafficActivityLevel, size: 6)
            MiniTrafficSparkline(samples: store.trafficHistory, showGlowingTip: false)
                .frame(width: expanded ? 56 : 44, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                speed(store.currentDownSpeed, icon: "arrow.down", tint: AppPalette.download)
                speed(store.currentUpSpeed, icon: "arrow.up", tint: AppPalette.upload)
            }
            .frame(width: 72, alignment: .leading)
        }
        .frame(height: 46)
    }

    private func speed(_ value: Int64, icon: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(ByteFormat.compactSpeed(value)).lineLimit(1).minimumScaleFactor(0.85)
        }
        .font(.system(size: 11, weight: .semibold).monospacedDigit())
    }
}

/// Only the speed area owns drag events. Buttons, scrolling and node presses remain independent.
private struct HUDDragRegion: NSViewRepresentable {
    let presentation: HUDPresentation

    func makeNSView(context: Context) -> Grip {
        let grip = Grip()
        grip.presentation = presentation
        return grip
    }

    func updateNSView(_ nsView: Grip, context: Context) {}

    final class Grip: NSView {
        weak var presentation: HUDPresentation?
        private var start: CGPoint?
        private var dragging = false
        private var pushedCursor = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        private func cleanupCursorIfNeeded() {
            if pushedCursor {
                NSCursor.pop()
                pushedCursor = false
            }
            dragging = false
            start = nil
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                cleanupCursorIfNeeded()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func mouseDown(with event: NSEvent) {
            start = NSEvent.mouseLocation
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let mouse = NSEvent.mouseLocation
            if !dragging {
                guard hypot(mouse.x - start.x, mouse.y - start.y) > 2 else { return }
                dragging = true
                presentation?.controller?.beginDrag(at: start)
                if !pushedCursor {
                    NSCursor.closedHand.push()
                    pushedCursor = true
                }
            }
            presentation?.controller?.drag(to: mouse)
        }

        override func mouseUp(with event: NSEvent) {
            let wasDragging = dragging
            cleanupCursorIfNeeded()
            guard wasDragging else { return }
            presentation?.controller?.endDrag(NSEvent.mouseLocation)
        }
    }
}

private extension FloatingHUDController {
    func endDrag(_ location: CGPoint) {
        endDrag(at: location)
    }
}

private struct HUDControls: View {
    let store: AppStore

    var body: some View {
        HStack(spacing: 6) {
            ModeSwitcherBar(currentMode: store.currentMode, compact: true, showsIcons: false) { mode in
                Task { await store.setMode(mode) }
            }
            .fixedSize()

            Spacer(minLength: 0)

            action("power", title: store.isProxyConnected ? "暂停代理接管" : "开启代理接管",
                   tint: store.isProxyConnected ? .green : .secondary) {
                Task { await store.setMasterProxyEnabled(!store.isProxyConnected) }
            }
            .disabled(!store.connectionState.isConnected || store.isTogglingMaster)
            action("shield.lefthalf.filled", title: store.isTunEnabled ? "关闭 TUN 模式" : "开启 TUN 模式",
                   tint: store.isTunEnabled ? .teal : .secondary) {
                Task { await store.setTunEnabled(!store.isTunEnabled) }
            }
            .disabled(!store.connectionState.isConnected || store.isTogglingTun || store.isTogglingMaster)
            action("globe", title: store.isSystemProxyEnabled ? "关闭系统代理" : "开启系统代理",
                   tint: store.isSystemProxyEnabled ? .blue : .secondary) {
                Task { await store.setSystemProxyEnabled(!store.isSystemProxyEnabled) }
            }
            .disabled(!store.connectionState.isConnected || store.isTogglingSystemProxy || store.isTogglingMaster)
            action("macwindow", title: "打开主窗口") { store.onOpenMainWindow?() }
            action("xmark", title: "隐藏悬浮胶囊") { store.showFloatingHUD = false }
        }
    }

    private func action(_ symbol: String, title: String, tint: Color = .primary, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 25, height: 25)
                .background(.primary.opacity(0.07), in: Circle())
                .contentShape(.circle)
        }
        .buttonStyle(TactileCardButtonStyle())
        .accessibilityLabel(title)
        .help(title)
    }
}

private struct HUDNodePicker: View {
    let store: AppStore
    let isOpen: Bool
    let onChooseNode: () -> Void

    var body: some View {
        let exit = store.activeExitInfo
        Button(action: onChooseNode) {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(exit.nodeName)
                        .font(.caption.weight(.semibold))
                    HStack(spacing: 3) {
                        Text(store.currentMode.localizedTitle)
                            .foregroundStyle(.secondary)
                        if let delay = exit.delay {
                            Text(verbatim: delay > 0 ? "· \(delay)ms" : "· 超时")
                                .foregroundStyle(delay < 0 ? .red : (delay < 150 ? .green : .orange))
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .minimumScaleFactor(0.82)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 38)
            .contentShape(.rect)
        }
        .buttonStyle(TactileCardButtonStyle())
        .disabled(!store.connectionState.isConnected)
        .help("切换节点 · \(exit.nodeName)")
        .accessibilityLabel(isOpen ? "收起节点" : "切换节点")
        .accessibilityValue(exit.nodeName)
    }
}
