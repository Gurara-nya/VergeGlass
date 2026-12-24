import SwiftUI

struct WorkspaceTitle: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
            Text(detail)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct WorkspaceSearch: View {
    @Binding var query: String
    let prompt: String
    var width: CGFloat = 204
    var focusTrigger: Int = 0
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(prompt, text: $query)
                .textFieldStyle(.plain)
                .focused($focused)
                .onExitCommand {
                    if !query.isEmpty {
                        query = ""
                    } else {
                        focused = false
                    }
                }
            if !query.isEmpty {
                Button {
                    query = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
                .transition(.opacity)
            }
        }
        .font(.callout)
        .padding(.horizontal, 9)
        .frame(width: width, height: 29)
        .background(dark ? Color.white.opacity(0.055) : Color.white, in: shape)
        .overlay {
            shape.strokeBorder(
                focused
                    ? Color.accentColor.opacity(0.75)
                    : (dark ? Color.white.opacity(0.09) : Color.black.opacity(0.09)),
                lineWidth: focused ? 1.4 : 1
            )
        }
        .onChange(of: focusTrigger) { _, _ in
            focused = true
        }
        .animation(Motion.hover, value: focused)
    }
}

struct WorkspaceSymbol: View {
    let symbol: String
    var color: Color = .accentColor
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.11), in: .rect(cornerRadius: size * 0.26))
            .accessibilityHidden(true)
    }
}

/// Clean elevated surface for repeated cards and selectable tiles.
struct WorkspaceTile: ViewModifier {
    let selected: Bool
    var radius: CGFloat = 13
    @ViewState private var hovering = false
    @Environment(\.colorScheme) private var scheme
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                shape.fill(dark ? Color.white.opacity(hovering ? 0.068 : 0.045) : Color.white)
                if selected {
                    shape.fill(Color.accentColor.opacity(dark ? 0.14 : 0.07))
                } else if hovering && !dark {
                    shape.fill(Color.black.opacity(0.015))
                }
            }
            .overlay {
                shape.strokeBorder(
                    selected
                        ? Color.accentColor.opacity(0.65)
                        : (dark
                            ? Color.white.opacity(hovering ? 0.14 : 0.075)
                            : Color.black.opacity(hovering ? 0.13 : 0.07)),
                    lineWidth: selected ? 1.3 : 1
                )
            }
            .contentShape(shape)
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
        GlassCard(cornerRadius: 14, padding: 16) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    WorkspaceSymbol(symbol: symbol, color: tint, size: 26)
                    Text(title).font(.system(size: 13.5, weight: .semibold))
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
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            control().fixedSize(horizontal: true, vertical: false)
        }
        .frame(minHeight: 34)
    }
}

struct PreferenceDivider: View {
    var body: some View { Divider().opacity(0.45).padding(.vertical, 10) }
}
