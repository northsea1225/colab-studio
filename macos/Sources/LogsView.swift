import SwiftUI

struct LogsView: View {
    @ObservedObject var state: AppState
    @State private var filter: LogFilter = .all
    @State private var autoScroll: Bool = true
    @State private var searchText: String = ""

    private var filteredLogs: [(offset: Int, element: String)] {
        let all = state.snapshot?.logs ?? []
        let indexed = Array(all.enumerated())
        let byKind: [(offset: Int, element: String)]
        switch filter {
        case .all:
            byKind = indexed
        case .heartbeat:
            byKind = indexed.filter { $0.element.contains(" hb ") }
        case .alerts:
            byKind = indexed.filter { item in
                let lower = item.element.lowercased()
                return !lower.contains(" hb ")
                    || lower.contains("=err")
                    || lower.contains("=down")
                    || lower.contains("=fail")
                    || lower.contains("error")
                    || lower.contains("warn")
                    || lower.contains("lost")
                    || lower.contains("timeout")
                    || lower.contains("bootstrap")
                    || lower.contains("verified")
            }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            return byKind
        }
        return byKind.filter { $0.element.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 10) {
            toolbar
            searchBar
            terminalBox
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("过滤日志关键词（如 VRAM、OOM、failover、ERROR）…", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Picker("", selection: $filter) {
                ForEach(LogFilter.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Text("\(filteredLogs.count) 行")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize()

            Spacer(minLength: 4)

            Toggle("滚底", isOn: $autoScroll)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .fixedSize()

            Button {
                let text = filteredLogs.map(\.element).joined(separator: "\n")
                state.copyToClipboard(text, label: "当前日志")
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.bordered)
            .help("复制日志")
            .disabled(filteredLogs.isEmpty)

            Button {
                Task { await state.refreshLogs() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.bordered)
            .help("重新拉取最近 160 行日志")
            .disabled(state.isLogsLoading)

            Button {
                state.openTerminalLiveLogs()
            } label: {
                Label("终端跟踪", systemImage: "terminal")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .fixedSize()
        }
        .controlSize(.small)
    }

    private var terminalBox: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if filteredLogs.isEmpty {
                        Text("暂无匹配日志（可点击右上角刷新）")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.gray)
                            .padding(8)
                    } else {
                        ForEach(filteredLogs, id: \.offset) { item in
                            logRow(item.element)
                                .id(item.offset)
                        }
                    }
                    Color.clear.frame(height: 1).id("LOG_BOTTOM")
                }
                .padding(12)
                .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 0.055, green: 0.07, blue: 0.095), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.75)
            )
            .onChange(of: state.snapshot?.logs.last ?? "") { _, _ in
                if autoScroll {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("LOG_BOTTOM", anchor: .bottom)
                    }
                }
            }
            .onChange(of: filter) { _, _ in
                if autoScroll {
                    proxy.scrollTo("LOG_BOTTOM", anchor: .bottom)
                }
            }
            .onAppear {
                if autoScroll {
                    proxy.scrollTo("LOG_BOTTOM", anchor: .bottom)
                }
            }
        }
    }

    private func logRow(_ line: String) -> some View {
        let parts = splitTimestamp(line)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(parts.ts.isEmpty ? "        " : parts.ts)
                .foregroundStyle(Color.gray.opacity(0.7))
            Text(QwenFormatters.prettyLogBody(parts.body))
                .foregroundStyle(colorForLine(parts.body))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11.2, design: .monospaced))
    }

    private func splitTimestamp(_ line: String) -> (ts: String, body: String) {
        // "2026-11-26T19:11:08+00:00 host python[27445]: msg" -> local "03:11:08" + "msg"
        guard line.hasPrefix("20"), let sp = line.firstIndex(of: " ") else { return ("", line) }
        let isoText = String(line[..<sp])
        var ts = isoText.count >= 19 ? String(isoText.dropFirst(11).prefix(8)) : isoText
        if let date = Self.isoParser.date(from: isoText) {
            ts = Self.localClock.string(from: date)
        }
        return (ts, DashboardView.stripJournalPrefix(line))
    }

    private static let isoParser: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let localClock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private func colorForLine(_ body: String) -> Color {
        let lower = body.lowercased()
        if lower.contains("=err") || lower.contains("=down") || lower.contains("=fail")
            || lower.contains("error") || lower.contains("failed") || lower.contains("lost") || lower.contains("timed out") {
            return Color(red: 1.0, green: 0.45, blue: 0.42)
        }
        if lower.contains("warn") || lower.contains("retry") || lower.contains("idle_timeout") {
            return Color(red: 0.98, green: 0.76, blue: 0.34)
        }
        if lower.contains("bootstrap_ok") || lower.contains("verified public endpoint") || lower.contains("success") || lower.contains("loaded_ctx") {
            return Color(red: 0.42, green: 0.88, blue: 0.56)
        }
        if body.contains(" hb ") {
            return Color(red: 0.48, green: 0.83, blue: 0.95)
        }
        return Color(white: 0.88)
    }
}
