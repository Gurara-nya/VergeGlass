import AppKit
import SwiftUI

struct LogsView: View {
    @Bindable var store: AppStore

    @ViewState private var searchText = ""
    @ViewState private var autoScroll = true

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
                        Text("内核日志")
                            .font(.system(size: 22, weight: .bold))

                        HStack(spacing: 5) {
                            LivePulseDot(
                                state: store.isLogsPaused ? .connecting : store.connectionState,
                                activityLevel: store.isLogsPaused ? 0 : 0.4,
                                size: 5.5
                            )
                            Text(store.isLogsPaused ? "已暂停" : "实时流")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(store.isLogsPaused ? .orange : .green)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background((store.isLogsPaused ? Color.orange : Color.green).opacity(0.11), in: Capsule())
                    }
                    Text("匹配 \(entries.count) 条  ·  保留最近 \(AppStore.logLimit) 条")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } controls: {
                WorkspaceSearch(
                    query: $searchText,
                    prompt: "过滤日志关键字",
                    width: 196,
                    focusTrigger: store.searchFocusTrigger
                )

                Picker("级别", selection: $store.logLevelFilter) {
                    ForEach(LogLevel.allCases) { level in
                        Text(level.displayTitle).tag(level)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 100)
                .help("日志级别")

                Toggle("跟随最新", isOn: $autoScroll)
                    .toggleStyle(.checkbox)
                    .font(.callout)

                Button {
                    store.isLogsPaused.toggle()
                } label: {
                    Label(
                        store.isLogsPaused ? "继续" : "暂停",
                        systemImage: store.isLogsPaused ? "play.fill" : "pause.fill"
                    )
                }
                .buttonStyle(.bordered)

                Button {
                    let lines = entries.map { "\($0.timeText) [\($0.level.uppercased())] \($0.payload)" }.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(lines, forType: .string)
                    store.showToast("已复制 \(entries.count) 条日志")
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .disabled(entries.isEmpty)
                .help("复制当前显示的日志")

                Button {
                    store.clearLogs()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .disabled(store.logs.isEmpty)
                .help("清空日志")
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)

            GlassCard(cornerRadius: 14, padding: 10) {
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
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(entries) { entry in
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(verbatim: entry.timeText)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.tertiary)

                                        ProtocolTag(text: entry.level.uppercased(), color: levelColor(entry.level))
                                            .frame(width: 68, alignment: .leading)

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
        case "debug": return .indigo
        default: return .blue
        }
    }
}
