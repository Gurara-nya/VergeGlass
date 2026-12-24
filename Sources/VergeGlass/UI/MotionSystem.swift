import AppKit
import SwiftUI

// MARK: - Unified Spring & Timing Language

enum Motion {
    static let snappy = Animation.spring(response: 0.22, dampingFraction: 0.92)
    static let bouncy = Animation.spring(response: 0.28, dampingFraction: 0.88)
    static let morph = Animation.spring(response: 0.28, dampingFraction: 0.94)
    static let page = Animation.easeOut(duration: 0.15)
    static let list = Animation.easeInOut(duration: 0.18)
    static let hover = Animation.easeOut(duration: 0.12)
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

// MARK: - Clean Status Dot (Zero-CPU when connected/disconnected; subtle pulse only while connecting)

struct LivePulseDot: View {
    let state: CoreConnectionState
    var activityLevel: Double = 0
    var size: CGFloat = 7

    @ReducedMotion private var reduceMotion
    @ViewState private var pulsing = false

    private var dotColor: Color {
        switch state {
        case .connected: return .green
        case .connecting: return .orange
        case .disconnected: return .red
        }
    }

    private var isConnecting: Bool {
        if case .connecting = state { return true }
        return false
    }

    var body: some View {
        Circle()
            .fill(dotColor)
            .frame(width: size, height: size)
            .opacity(isConnecting && !reduceMotion && pulsing ? 0.42 : 1.0)
            .frame(width: size + 2, height: size + 2)
            .onAppear {
                updatePulse()
            }
            .onChange(of: isConnecting) { _, _ in
                updatePulse()
            }
    }

    private func updatePulse() {
        if isConnecting && !reduceMotion {
            withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        } else {
            pulsing = false
        }
    }
}

// MARK: - Smooth Pressable Card ButtonStyle

struct TactileCardButtonStyle: ButtonStyle {
    @ReducedMotion private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}
