import SwiftUI

struct WorkspaceTitle: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 25, weight: .bold, design: .rounded))
            Text(detail)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct WorkspaceSearch: View {
    @Binding var query: String
    let prompt: String
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(prompt, text: $query)
                .textFieldStyle(.plain)
                .focused($focused)
                .onExitCommand { query = ""; focused = false }
            if !query.isEmpty {
                Button { query = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
                .transition(.opacity)
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(width: 192, height: 30)
        .background(.primary.opacity(0.055), in: shape)
        .overlay { shape.strokeBorder(focused ? Color.accentColor.opacity(0.65) : .primary.opacity(0.08), lineWidth: focused ? 1.5 : 1) }
        .animation(Motion.hover, value: focused)
    }
}

struct WorkspaceSymbol: View {
    let symbol: String
    var color: Color = .accentColor
    var size: CGFloat = 36

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.13), in: .rect(cornerRadius: size * 0.3))
            .accessibilityHidden(true)
    }
}

/// A light surface for repeated cells. Reserve glass for navigation and section actions.
struct WorkspaceTile: ViewModifier {
    let selected: Bool
    var radius: CGFloat = 16
    @ViewState private var hovering = false
    @Environment(\.colorScheme) private var scheme
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                shape.fill(.white.opacity(scheme == .dark ? 0.067 : 0.68))
                shape.fill(Color.accentColor.opacity(selected ? 0.13 : (hovering ? 0.045 : 0)))
                shape.strokeBorder(selected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(hovering ? 0.17 : 0.07),
                                   lineWidth: selected ? 1.3 : 0.8)
            }
            .contentShape(shape)
            .offset(y: hovering && !reduceMotion ? -1 : 0)
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : Motion.hover, value: hovering)
            .animation(reduceMotion ? nil : Motion.snappy, value: selected)
    }
}

struct PreferenceSection<Content: View>: View {
    let title: String
    let symbol: String
    var tint: Color = .accentColor
    @ViewBuilder var content: () -> Content

    var body: some View {
        GlassCard(cornerRadius: 19, padding: 16) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 9) {
                    WorkspaceSymbol(symbol: symbol, color: tint, size: 27)
                    Text(title).font(.system(size: 14, weight: .semibold))
                }
                .padding(.bottom, 12)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct PreferenceRow<Control: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium))
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.primary.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            control().fixedSize(horizontal: true, vertical: false)
        }
        .frame(minHeight: 35)
    }
}

struct PreferenceDivider: View {
    var body: some View { Divider().opacity(0.45).padding(.vertical, 10) }
}
