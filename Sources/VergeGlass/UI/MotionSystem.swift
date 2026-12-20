import AppKit
import QuartzCore
import SwiftUI

// MARK: - Unified Spring & Timing Language

enum Motion {
    static let snappy = Animation.spring(response: 0.23, dampingFraction: 0.90)
    static let bouncy = Animation.spring(response: 0.32, dampingFraction: 0.83)
    static let morph = Animation.spring(response: 0.32, dampingFraction: 0.92)
    static let page = Animation.easeOut(duration: 0.18)
    static let list = Animation.easeInOut(duration: 0.22)
    static let hover = Animation.easeOut(duration: 0.14)
}

@propertyWrapper
struct ReducedMotion: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var systemPreference
    @AppStorage("vergeglass.reduceMotion") private var appPreference = false

    var wrappedValue: Bool { systemPreference || appPreference }
}

private struct MotionPreference: ViewModifier {
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        content.transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }
}

extension View {
    func respectMotionPreference() -> some View {
        modifier(MotionPreference())
    }
}

// MARK: - Tactile Interactive Press & Hover Lift

struct TactileGlassHover: ViewModifier {
    var hoverScale: CGFloat = 1.014
    @ViewState private var isHovering = false
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(reduceMotion ? 1.0 : (isHovering ? hoverScale : 1.0))
            .shadow(
                color: .black.opacity(isHovering ? 0.12 : 0.04),
                radius: isHovering ? 16 : 6,
                y: isHovering ? 6 : 2
            )
            .animation(Motion.hover, value: isHovering)
            .onHover { hovering in
                isHovering = hovering
            }
    }
}

extension View {
    func tactileGlassHover(hoverScale: CGFloat = 1.014) -> some View {
        modifier(TactileGlassHover(hoverScale: hoverScale))
    }
}

// MARK: - Liquid Shimmer Sweep (Used while testing node latency / refreshing)

struct LiquidShimmerOverlay: View {
    let isActive: Bool
    var cornerRadius: CGFloat = 18
    @ViewState private var phase: CGFloat = -1.2
    @ReducedMotion private var reduceMotion

    var body: some View {
        if isActive && !reduceMotion {
            GeometryReader { geo in
                LinearGradient(
                    colors: [
                        .clear,
                        Color.white.opacity(0.22),
                        Color.cyan.opacity(0.16),
                        .clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(width: geo.size.width * 0.7)
                .offset(x: phase * geo.size.width)
                .onAppear {
                    phase = -1.0
                    withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) {
                        phase = 1.5
                    }
                }
                .onDisappear {
                    phase = -1.2
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}

// MARK: - Living Concentric Pulse Status Dot (Zero-CPU CoreAnimation GPU Layer)

private final class PulseLayerHostView: NSView {
    private let haloLayer = CAShapeLayer()
    private let coreLayer = CAShapeLayer()
    private var currentColor: NSColor?
    private var currentDuration: CFTimeInterval = 2.2
    private var isAnimating: Bool = false
    private var dotSize: CGFloat = 7

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        haloLayer.isHidden = true
        layer?.addSublayer(haloLayer)
        layer?.addSublayer(coreLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let dotRect = CGRect(x: -dotSize / 2, y: -dotSize / 2, width: dotSize, height: dotSize)
        let circlePath = CGPath(ellipseIn: dotRect, transform: nil)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        haloLayer.position = center
        haloLayer.bounds = dotRect
        haloLayer.path = circlePath
        haloLayer.fillColor = nil
        haloLayer.lineWidth = 1.4

        coreLayer.position = center
        coreLayer.bounds = dotRect
        coreLayer.path = circlePath
        coreLayer.shadowOffset = .zero
        coreLayer.shadowRadius = 2.5
        coreLayer.shadowOpacity = 0.6
        CATransaction.commit()
    }

    func configure(color: NSColor, size: CGFloat, duration: CFTimeInterval, animate: Bool) {
        let colorChanged = color != currentColor
        let sizeChanged = abs(size - dotSize) > 0.1
        let animChanged = animate != isAnimating || (animate && duration != currentDuration)

        currentColor = color
        dotSize = size
        currentDuration = duration

        if sizeChanged {
            needsLayout = true
        }

        if colorChanged || sizeChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let cgColor = color.cgColor
            coreLayer.fillColor = cgColor
            coreLayer.shadowColor = cgColor
            haloLayer.strokeColor = cgColor
            CATransaction.commit()
        }

        if animChanged || (animate && haloLayer.animation(forKey: "sonarPulse") == nil) {
            isAnimating = animate
            haloLayer.removeAnimation(forKey: "sonarPulse")
            haloLayer.isHidden = !animate

            if animate {
                let scale = CABasicAnimation(keyPath: "transform.scale")
                scale.fromValue = 1.0
                scale.toValue = 2.0

                let opacity = CABasicAnimation(keyPath: "opacity")
                opacity.fromValue = 0.48
                opacity.toValue = 0.0

                let group = CAAnimationGroup()
                group.animations = [scale, opacity]
                group.duration = duration
                group.timingFunction = CAMediaTimingFunction(name: .easeOut)
                group.repeatCount = .infinity
                group.isRemovedOnCompletion = false
                haloLayer.add(group, forKey: "sonarPulse")
            }
        }
    }
}

private struct CoreAnimationPulseView: NSViewRepresentable {
    let color: NSColor
    let size: CGFloat
    let duration: CFTimeInterval
    let animate: Bool

    func makeNSView(context: Context) -> PulseLayerHostView {
        let v = PulseLayerHostView(frame: .zero)
        v.configure(color: color, size: size, duration: duration, animate: animate)
        return v
    }

    func updateNSView(_ nsView: PulseLayerHostView, context: Context) {
        nsView.configure(color: color, size: size, duration: duration, animate: animate)
    }
}

struct LivePulseDot: View {
    let state: CoreConnectionState
    var activityLevel: Double = 0
    var size: CGFloat = 7

    @ReducedMotion private var reduceMotion

    private var nsColor: NSColor {
        switch state {
        case .connected: return .systemGreen
        case .connecting: return .systemOrange
        case .disconnected: return .systemRed
        }
    }

    private var pulseDuration: CFTimeInterval {
        switch state {
        case .connected:
            return activityLevel > 0.35 ? 1.35 : 2.3
        case .connecting:
            return 0.95
        case .disconnected:
            return 2.6
        }
    }

    private var isDisconnected: Bool {
        if case .disconnected = state { return true }
        return false
    }

    var body: some View {
        CoreAnimationPulseView(
            color: nsColor,
            size: size,
            duration: pulseDuration,
            animate: !reduceMotion && !isDisconnected
        )
        .frame(width: size * 2.2, height: size * 2.2)
    }
}

// MARK: - Smooth Pressable Card ButtonStyle

struct TactileCardButtonStyle: ButtonStyle {
    @ReducedMotion private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1.0)
            .brightness(configuration.isPressed ? 0.03 : 0)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}
