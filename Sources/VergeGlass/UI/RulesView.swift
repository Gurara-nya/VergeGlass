import AppKit
import SwiftUI

struct RulesView: View {
    @Bindable var store: AppStore

    @ViewState private var searchText = ""
    @ViewState private var selectedType: String = "ALL"
    @ViewState private var visibleLimit: Int = 300
    @Namespace private var ruleFilterNS
    @Environment(\.colorScheme) private var scheme

    private var filteredRules: [RuleItem] {
        if selectedType == "ALL" && searchText.isEmpty { return store.rules }
        return store.rules.filter { rule in
            if selectedType != "ALL" && rule.type != selectedType {
                return false
            }
            guard !searchText.isEmpty else { return true }
            return rule.payload.localizedCaseInsensitiveContains(searchText)
                || rule.proxy.localizedCaseInsensitiveContains(searchText)
                || rule.type.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        let dark = scheme == .dark
        let matches = filteredRules
        let displayed = matches.count > visibleLimit ? Array(matches.prefix(visibleLimit)) : matches
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                PageHeader {
                    WorkspaceTitle(
                        title: "分流规则",
                        detail: "共加载 \(store.rules.count) 条内核规则  ·  当前匹配 \(matches.count) 条"
                    )
                } controls: {
                    WorkspaceSearch(
                        query: $searchText,
                        prompt: "搜索域名 / 规则集 / 出口",
                        width: 228,
                        focusTrigger: store.searchFocusTrigger
                    )
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(store.ruleTypes, id: \.self) { type in
                            let isSelected = selectedType == type
                            Button {
                                selectedType = type
                                visibleLimit = 300
                            } label: {
                                Text(type == "ALL" ? "全部" : type)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isSelected ? Color.primary : .secondary)
                                    .padding(.horizontal, 11)
                                    .frame(height: 27)
                                    .background {
                                        if isSelected {
                                            Capsule()
                                                .fill(dark ? Color.accentColor.opacity(0.22) : Color.accentColor.opacity(0.12))
                                                .overlay {
                                                    Capsule().strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                                                }
                                                .matchedGeometryEffect(id: "rule-type-pill", in: ruleFilterNS)
                                        } else {
                                            Capsule()
                                                .fill(dark ? Color.white.opacity(0.045) : Color.white)
                                                .overlay {
                                                    Capsule().strokeBorder(
                                                        dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07),
                                                        lineWidth: 0.8
                                                    )
                                                }
                                        }
                                    }
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(TactileCardButtonStyle())
                        }
                    }
                    .padding(.vertical, 1)
                }
                .animation(Motion.snappy, value: selectedType)
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)
            .onChange(of: searchText) { _, _ in
                visibleLimit = 300
            }

            if matches.isEmpty {
                ContentUnavailableView(
                    "未找到匹配规则",
                    systemImage: "list.bullet.rectangle.portrait",
                    description: Text("请尝试调整搜索关键词或规则类型过滤。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(displayed) { rule in
                            let canJump = store.orderedGroups.contains(where: { $0.name == rule.proxy })
                            RuleRowView(
                                rule: rule,
                                typeColor: ruleColor(rule.type),
                                canJumpToProxy: canJump,
                                onJumpToProxy: {
                                    store.selectedProxyGroupName = rule.proxy
                                    store.selectedDestination = .proxies
                                }
                            )
                        }

                        if matches.count > visibleLimit {
                            HStack(spacing: 12) {
                                Text("已显示前 \(visibleLimit) / \(matches.count) 条")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Button("继续加载 500 条") {
                                    visibleLimit += 500
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .onAppear {
                                    if visibleLimit < 2000 {
                                        visibleLimit += 300
                                    }
                                }
                                if matches.count <= 5000 {
                                    Button("显示全部") {
                                        visibleLimit = matches.count
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            .padding(.vertical, 12)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private func ruleColor(_ type: String) -> Color {
        switch type.uppercased().replacingOccurrences(of: "-", with: "") {
        case "DOMAIN", "DOMAINSUFFIX", "DOMAINKEYWORD": return .blue
        case "GEOSITE", "GEOIP", "IPCIDR", "IPCIDR6": return .teal
        case "RULESET": return .indigo
        case "PROCESSNAME", "PROCESSPATH", "PROCESSPATHREGEX": return .orange
        default: return .secondary
        }
    }
}

private struct RuleRowView: View {
    let rule: RuleItem
    let typeColor: Color
    let canJumpToProxy: Bool
    let onJumpToProxy: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let payloadText = rule.payload.isEmpty ? "MATCH ALL" : rule.payload
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)

        HStack(spacing: 12) {
            Text("#\((rule.index ?? rule.id) + 1)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 46, alignment: .leading)

            ProtocolTag(text: rule.type, color: typeColor)
                .frame(width: 112, alignment: .leading)

            Text(verbatim: payloadText)
                .font(.system(size: 12.5, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            if let size = rule.size, size > 0 {
                Text("\(size) 项")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            if canJumpToProxy {
                Button(action: onJumpToProxy) {
                    ProtocolTag(text: rule.proxy, color: .accentColor)
                }
                .buttonStyle(.plain)
                .help("跳转到策略组 \(rule.proxy)")
            } else {
                ProtocolTag(
                    text: rule.proxy,
                    color: rule.proxy == "DIRECT" ? .green : (rule.proxy == "REJECT" ? .red : .secondary)
                )
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(dark ? Color.white.opacity(0.04) : Color.white, in: shape)
        .overlay {
            shape.strokeBorder(dark ? Color.white.opacity(0.07) : Color.black.opacity(0.06), lineWidth: 0.8)
        }
        .contextMenu {
            if !rule.payload.isEmpty {
                Button("复制匹配内容", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(rule.payload, forType: .string)
                }
            }
            Button("复制完整规则", systemImage: "list.bullet.clipboard") {
                NSPasteboard.general.clearContents()
                let full = rule.payload.isEmpty ? "\(rule.type),\(rule.proxy)" : "\(rule.type),\(rule.payload),\(rule.proxy)"
                NSPasteboard.general.setString(full, forType: .string)
            }
            if canJumpToProxy {
                Divider()
                Button("跳转到策略组「\(rule.proxy)」", systemImage: "arrow.right.circle", action: onJumpToProxy)
            }
        }
    }
}
