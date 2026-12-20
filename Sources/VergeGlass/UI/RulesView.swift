import SwiftUI

struct RulesView: View {
    @Bindable var store: AppStore

    @ViewState private var searchText = ""
    @ViewState private var selectedType: String = "ALL"
    @Namespace private var ruleFilterNS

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
        let matches = filteredRules
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("分流规则")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                        Text("共加载 \(store.rules.count) 条内核规则（当前匹配 \(matches.count) 条）")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText(value: Double(matches.count)))
                            .animation(Motion.snappy, value: matches.count)
                    }

                    Spacer()

                    TextField("搜索域名 / 规则集 / 出口…", text: $searchText)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .frame(width: 240)
                        .glassEffect(.regular, in: Capsule())
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 6) {
                        HStack(spacing: 6) {
                            ForEach(store.ruleTypes, id: \.self) { type in
                                let isSelected = selectedType == type
                                Button {
                                    selectedType = type
                                } label: {
                                    Text(type == "ALL" ? "全部" : type)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(isSelected ? .primary : .secondary)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .background {
                                            if isSelected {
                                                Capsule()
                                                    .fill(Color.accentColor.opacity(0.20))
                                                    .matchedGeometryEffect(id: "rule-type-pill", in: ruleFilterNS)
                                            }
                                        }
                                }
                                .buttonStyle(TactileCardButtonStyle())
                                .glassEffect(
                                    isSelected
                                        ? .regular.tint(.accentColor.opacity(0.22)).interactive()
                                        : .regular.interactive(),
                                    in: Capsule()
                                )
                                .glassEffectID(type, in: ruleFilterNS)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .animation(Motion.bouncy, value: selectedType)
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)

            if matches.isEmpty {
                ContentUnavailableView(
                    "未找到匹配规则",
                    systemImage: "list.bullet.rectangle.portrait",
                    description: Text("请尝试调整搜索关键词或规则类型过滤。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(matches) { rule in
                            HStack(spacing: 12) {
                                Text("#\((rule.index ?? 0) + 1)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 42, alignment: .leading)

                                ProtocolTag(text: rule.type, color: ruleColor(rule.type))
                                    .frame(width: 112, alignment: .leading)

                                Text(rule.payload.isEmpty ? "MATCH ALL" : rule.payload)
                                    .font(.subheadline.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                Spacer()

                                if let size = rule.size, size > 0 {
                                    Text("\(size) 项")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                }

                                ProtocolTag(
                                    text: rule.proxy,
                                    color: rule.proxy == "DIRECT" ? .green : (rule.proxy == "REJECT" ? .red : .accentColor)
                                )
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(.primary.opacity(0.055), in: .rect(cornerRadius: 11))
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 24)
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func ruleColor(_ type: String) -> Color {
        switch type.uppercased().replacingOccurrences(of: "-", with: "") {
        case "DOMAIN", "DOMAINSUFFIX", "DOMAINKEYWORD": return .blue
        case "GEOSITE", "GEOIP", "IPCIDR", "IPCIDR6": return .teal
        case "RULESET": return .purple
        case "PROCESSNAME", "PROCESSPATH", "PROCESSPATHREGEX": return .orange
        case "MATCH": return .pink
        default: return .secondary
        }
    }
}
