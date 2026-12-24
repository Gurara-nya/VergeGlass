import AppKit
import Observation
import SwiftUI

private final class FloatingCapsulePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Dragging can cross a display boundary. The controller clamps the final position.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Ensures hover enter/exit events fire reliably even when another app is active in the foreground.
private final class AlwaysTrackingHostingView<Content: View>: NSHostingView<Content> {
    var onHoverChanged: (() -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?()
    }
}

enum HUDEdge: String, Codable {
    case left, right, top, bottom
    var vertical: Bool { self == .left || self == .right }

    static func nearest(to frame: CGRect, in bounds: CGRect) -> HUDEdge? {
        let distances: [(HUDEdge, CGFloat)] = [
            (.left, frame.minX - bounds.minX), (.right, bounds.maxX - frame.maxX),
            (.top, bounds.maxY - frame.maxY), (.bottom, frame.minY - bounds.minY)
        ]
        guard let nearest = distances.min(by: { $0.1 < $1.1 }), nearest.1 <= 18 else { return nil }
        return nearest.0
    }
}

enum HUDMode {
    case tab, compact, controls, nodes
    var expanded: Bool { self == .controls || self == .nodes }
}

struct HUDLayout: Equatable {
    static let headerHeight: CGFloat = 50
    static let controlsHeight: CGFloat = 46

    let mode: HUDMode
    let frame: CGRect
    let opensUp: Bool
    let edge: HUDEdge?

    var headerCenter: CGPoint {
        CGPoint(x: frame.midX, y: opensUp ? frame.minY + Self.headerHeight / 2 : frame.maxY - Self.headerHeight / 2)
    }
}

@MainActor
@Observable
final class HUDPresentation {
    var layout = HUDLayout(mode: .compact, frame: .zero, opensUp: false, edge: nil)
    var viewport: CGRect = .zero
    var visible = false
    @ObservationIgnored weak var controller: FloatingHUDController?
}

@MainActor
final class FloatingHUDController: NSObject {
    private struct Position: Codable {
        var center: CGPoint
        var edge: HUDEdge?
    }

    private static let positionKey = "vergeglass.hud.position"
    private let store: AppStore
    private let presentation = HUDPresentation()
    private var panel: FloatingCapsulePanel?
    private var position = Position(center: .zero, edge: nil)
    private var origin: CGPoint = .zero
    private var dragStart: (mouse: CGPoint, window: CGRect)?
    private var hoverTask: Task<Void, Never>?
    private var trimTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var globalClick: Any?
    private var localClick: Any?

    init(store: AppStore) {
        self.store = store
        super.init()
        presentation.controller = self
        store.onFloatingHUDChange = { [weak self] visible in
            if visible { self?.show() } else { self?.hide() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if store.showFloatingHUD { show() }
    }

    private func screen(at point: CGPoint) -> CGRect {
        (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func restorePosition() {
        if let data = UserDefaults.standard.data(forKey: Self.positionKey),
           let saved = try? JSONDecoder().decode(Position.self, from: data) {
            position = saved
        } else if let legacy = UserDefaults.standard.string(forKey: "NSWindow Frame VergeGlassFloatingHUDv2") {
            let values = legacy.split(separator: " ").compactMap { Double($0) }
            if values.count >= 4 {
                position.center = CGPoint(x: values[0] + values[2] / 2, y: values[1] + values[3] - 31)
            }
        }
        if position.center == .zero || !NSScreen.screens.contains(where: { $0.frame.contains(position.center) }) {
            let bounds = NSScreen.main?.visibleFrame ?? screen(at: .zero)
            position.center = CGPoint(x: bounds.maxX - 190, y: bounds.maxY - 50)
        }
        origin = position.center
    }

    private func savePosition() {
        if let data = try? JSONEncoder().encode(position) {
            UserDefaults.standard.set(data, forKey: Self.positionKey)
        }
    }

    private func show() {
        hideTask?.cancel()
        hideTask = nil
        if panel == nil {
            restorePosition()
            let window = FloatingCapsulePanel(
                contentRect: NSRect(x: 0, y: 0, width: 288, height: 50),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
            )
            window.level = .floating
            window.hidesOnDeactivate = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = false
            window.acceptsMouseMovedEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let host = AlwaysTrackingHostingView(rootView: FloatingHUDView(store: store, presentation: presentation)
                .respectMotionPreference())
            host.sizingOptions = []
            host.onHoverChanged = { [weak self] in
                self?.updateHover()
            }
            window.contentView = host
            panel = window
        }
        display(.compact, immediate: true)
        panel?.orderFrontRegardless()
        withAnimation(Motion.morph) { presentation.visible = true }
        updateHover()
    }

    private func hide() {
        hoverTask?.cancel()
        trimTask?.cancel()
        removeDismissMonitors()
        dragStart = nil
        withAnimation(.easeOut(duration: 0.15)) { presentation.visible = false }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(170))
            guard let self, !Task.isCancelled, !self.presentation.visible else { return }
            self.panel?.orderOut(nil)
            self.panel = nil
        }
    }

    @objc private func screenChanged() {
        guard panel != nil, presentation.visible else { return }
        dragStart = nil
        restorePosition()
        display(presentation.layout.mode, immediate: true)
        updateHover()
    }

    private func layout(for mode: HUDMode) -> HUDLayout {
        let edge = position.edge
        let anchor = position.center
        let bounds = screen(at: anchor)
        let opensUp = edge == .bottom || (edge != .top && anchor.y < bounds.midY)
        let size: CGSize
        switch mode {
        case .tab:
            size = edge?.vertical == true ? CGSize(width: 16, height: 58) : CGSize(width: 58, height: 16)
        case .compact:
            size = CGSize(width: 288, height: HUDLayout.headerHeight)
        case .controls:
            size = CGSize(width: 342, height: HUDLayout.headerHeight + HUDLayout.controlsHeight)
        case .nodes:
            let room = opensUp ? bounds.maxY - anchor.y : anchor.y - bounds.minY
            let chrome = HUDLayout.headerHeight + HUDLayout.controlsHeight + QuickNodeTray.headerAndInsets
            let roomForRows = Int((room + HUDLayout.headerHeight / 2 - 6 - chrome) / QuickNodeTray.rowStride)
            let rows = max(2, min(7, roomForRows, store.quickNodeSelection?.nodes.count ?? 0))
            let height = chrome + CGFloat(rows) * QuickNodeTray.rowStride
            size = CGSize(width: min(388, bounds.width - 12), height: min(height, bounds.height - 12))
        }

        let gap: CGFloat = mode == .tab ? 0 : 5
        var x = anchor.x - size.width / 2
        var y = opensUp ? anchor.y - HUDLayout.headerHeight / 2 : anchor.y + HUDLayout.headerHeight / 2 - size.height
        if mode == .tab { y = anchor.y - size.height / 2 }
        switch edge {
        case .left: x = bounds.minX + gap
        case .right: x = bounds.maxX - size.width - gap
        case .top: y = bounds.maxY - size.height - gap
        case .bottom: y = bounds.minY + gap
        case .none: break
        }
        x = min(max(x, bounds.minX + gap), bounds.maxX - size.width - gap)
        y = min(max(y, bounds.minY + gap), bounds.maxY - size.height - gap)
        let rect = CGRect(x: x.rounded() - origin.x, y: y.rounded() - origin.y, width: size.width, height: size.height)
        return HUDLayout(mode: mode, frame: rect, opensUp: opensUp, edge: edge)
    }

    private func screenRect(_ local: CGRect) -> CGRect {
        local.offsetBy(dx: origin.x, dy: origin.y)
    }

    private func display(_ mode: HUDMode, immediate: Bool = false) {
        guard let panel else { return }
        let next = layout(for: mode)
        trimTask?.cancel()
        hoverTask?.cancel()
        let target = screenRect(next.frame).insetBy(dx: -6, dy: -6)
            .intersection(screen(at: position.center))
        let animate = !immediate && presentation.layout != next && !store.startup.reduceMotion
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        setViewport(animate ? panel.frame.union(target) : target)
        presentation.layout = next
        if mode == .nodes { installDismissMonitors() } else { removeDismissMonitors() }
        if animate {
            trimTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(420))
                guard let self, !Task.isCancelled, self.dragStart == nil else { return }
                self.setViewport(target)
                self.updateHover()
            }
        }
    }

    private func setViewport(_ rect: CGRect) {
        presentation.viewport = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        if panel?.frame != rect { panel?.setFrame(rect, display: false) }
    }

    func revealTab() {
        if presentation.layout.mode == .tab { display(.controls) }
    }

    func toggleNodes() {
        guard dragStart == nil else { return }
        display(presentation.layout.mode == .nodes ? .controls : .nodes)
    }

    func refreshTraySize() {
        if presentation.layout.mode == .nodes && dragStart == nil { display(.nodes) }
    }

    func closeNodes() {
        guard presentation.layout.mode == .nodes else { return }
        let inside = screenRect(presentation.layout.frame).contains(NSEvent.mouseLocation)
        display(inside ? .controls : restingMode)
    }

    private var restingMode: HUDMode { position.edge == nil ? .compact : .tab }

    func updateHover() {
        hoverTask?.cancel()
        guard dragStart == nil, presentation.visible else { return }
        let mode = presentation.layout.mode
        let inside = screenRect(presentation.layout.frame).insetBy(dx: -6, dy: -6).contains(NSEvent.mouseLocation)
        if inside && mode.expanded { return }
        if !inside && (mode == restingMode || (mode == .nodes && position.edge == nil)) { return }
        let delay = inside ? 55 : (position.edge == nil ? 240 : (mode == .nodes ? 800 : 480))
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard let self, !Task.isCancelled, self.dragStart == nil else { return }
            let stillInside = self.screenRect(self.presentation.layout.frame).insetBy(dx: -6, dy: -6)
                .contains(NSEvent.mouseLocation)
            if inside == stillInside { self.display(inside ? .controls : self.restingMode) }
        }
    }

    func beginDrag(at point: CGPoint) {
        guard let panel else { return }
        hoverTask?.cancel()
        trimTask?.cancel()
        dragStart = (point, panel.frame)
    }

    func drag(to point: CGPoint) {
        guard let start = dragStart else { return }
        panel?.setFrameOrigin(CGPoint(x: start.window.minX + point.x - start.mouse.x,
                                     y: start.window.minY + point.y - start.mouse.y))
    }

    func endDrag(at point: CGPoint) {
        guard let start = dragStart, let panel else { return }
        drag(to: point)
        dragStart = nil
        origin.x += panel.frame.minX - start.window.minX
        origin.y += panel.frame.minY - start.window.minY
        let bounds = screen(at: point)
        let rect = screenRect(presentation.layout.frame)
        let center = presentation.layout.headerCenter
        let edge = HUDEdge.nearest(to: rect, in: bounds)
        position = Position(center: CGPoint(
            x: min(max(origin.x + center.x, bounds.minX + 1), bounds.maxX - 1),
            y: min(max(origin.y + center.y, bounds.minY + 1), bounds.maxY - 1)
        ), edge: edge)
        savePosition()
        display(.controls)
        updateHover()
    }

    private func installDismissMonitors() {
        guard localClick == nil else { return }
        globalClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.closeNodes() }
        }
        localClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return event }
                self.closeNodes()
                return nil
            }
            if event.window !== self.panel { self.closeNodes() }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let globalClick { NSEvent.removeMonitor(globalClick) }
        if let localClick { NSEvent.removeMonitor(localClick) }
        globalClick = nil
        localClick = nil
    }
}
