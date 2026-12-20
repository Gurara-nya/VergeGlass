import SwiftUI

struct LogsView: View {
    @Bindable var store: AppStore

    @ViewState private var searchText = ""
    @ViewState private var autoScroll = true

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var filteredLogs: [LogEntry] {
        guard !searchText.isEmpty else { return store.logs }
        return store.logs.filter {
            $0.payload.localizedCaseInsensitiveContains(searchText)
                || $0.level.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        let entries = filteredLogs
        VStack(spacing: 0) {
            PageHeader {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("内核实时日志")
                            .font(.system(size: 26, weight: .bold, design: .rounded))

                        HStack(spacing: 4) {
                            LivePulseDot(
                                state: store.isLogsPaused ? .connecting : store.connectionState,
                                activityLevel: store.isLogsPaused ? 0 : 0.4,
                                size: 6
                            )
                            Text(store.isLogsPaused ? "已暂停" : "实时流")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(store.isLogsPaused ? .orange : .green)
                                .contentTransition(.interpolate)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .glassEffect(.regular.tint((store.isLogsPaused ? Color.orange : Color.green).opacity(0.14)), in: Capsule())
                        .animation(Motion.snappy, value: store.isLogsPaused)
                    }
                    Text("匹配 \(entries.count) 条 · 保留最近 \(AppStore.logLimit) 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } controls: {
                TextField("过滤日志关键字…", text: $searchText)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(width: 190)
                    .glassEffect(.regular, in: Capsule())

                Picker("级别", selection: $store.logLevelFilter) {
                    ForEach(LogLevel.allCases) { level in
                        Text(level.displayTitle).tag(level)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 112)
                .help("日志级别")

                Toggle("跟随最新", isOn: $autoScroll)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                Button {
                    withAnimation(Motion.snappy) {
                        store.isLogsPaused.toggle()
                    }
                } label: {
                    Label {
                        Text(store.isLogsPaused ? "继续" : "暂停")
                    } icon: {
                        Image(systemName: store.isLogsPaused ? "play.fill" : "pause.fill")
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .buttonStyle(.glass)

                Button {
                    withAnimation(Motion.morph) {
                        store.clearLogs()
                    }
                } label: {
                    Label("清空", systemImage: "trash")
                }
                .buttonStyle(.glass)
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)

            GlassCard(cornerRadius: 20, padding: 12) {
                if entries.isEmpty {
                    ContentUnavailableView(
                        searchText.isEmpty ? (store.isLogsPaused ? "已暂停日志" : "等待内核日志输出…") : "没有匹配的日志",
                        systemImage: "waveform.path.ecg.text",
                        description: Text(searchText.isEmpty ? "显示所选级别的网络路由事件。" : "请尝试其他关键字。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 5) {
                                ForEach(entries) { entry in
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(verbatim: Self.timeFormatter.string(from: entry.timestamp))
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.tertiary)

                                        ProtocolTag(text: entry.level.uppercased(), color: levelColor(entry.level))
                                            .frame(width: 75, alignment: .leading)

                                        Text(verbatim: entry.payload)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(.primary)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.vertical, 3)
                                    .padding(.horizontal, 6)
                                    .id(entry.id)
                                }
                            }
                        }
                        .onChange(of: autoScroll ? entries.last?.id : nil, initial: true) { _, lastID in
                            guard let lastID else { return }
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
        }
    }

    private func levelColor(_ level: String) -> Color {
        switch level.lowercased() {
        case "error": return .red
        case "warning", "warn": return .orange
        case "debug": return .purple
        default: return .cyan
        }
    }
}
