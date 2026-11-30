import HerdyCore
import SwiftUI

private enum LogHubSelection: Hashable {
    case processStream(String)
    case logFile(String)
}

struct LogsView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var selection: LogHubSelection = .processStream("all")
    @State private var searchQuery: String = ""
    @State private var severityFilter: LogSeverity? = nil
    @State private var autoScroll: Bool = true
    @State private var showClearLogFilesConfirmation = false

    private var processSources: [String] {
        let unique = Set(viewModel.logs.map(\.source)).sorted()
        return ["all"] + unique
    }

    private var filteredProcessLogs: [LogEntry] {
        let src: String
        if case .processStream(let s) = selection {
            src = s
        } else {
            return []
        }

        return viewModel.logs.filter { entry in
            let matchesSrc = (src == "all") || (entry.source == src)
            let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matchesQuery = q.isEmpty || entry.message.lowercased().contains(q) || entry.source.lowercased().contains(q)
            let matchesSev: Bool
            if let sev = severityFilter {
                let inferred = inferSeverity(entry)
                matchesSev = (inferred == sev)
            } else {
                matchesSev = true
            }
            return matchesSrc && matchesQuery && matchesSev
        }
    }

    private var filteredParsedLogs: [ParsedLogEntry] {
        viewModel.parsedFileLogs.filter { entry in
            let matchesSev = (severityFilter == nil) || (entry.level == severityFilter)
            let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matchesQuery = q.isEmpty ||
                entry.summary.lowercased().contains(q) ||
                (entry.details?.lowercased().contains(q) == true)
            return matchesSev && matchesQuery
        }
    }

    var body: some View {
        HSplitView {
            // Left: Sources (Process Streams + App Log Files)
            List(selection: $selection) {
                Section("Process Streams") {
                    ForEach(processSources, id: \.self) { src in
                        Label(src == "all" ? "All Processes" : src, systemImage: "waveform")
                            .tag(LogHubSelection.processStream(src))
                    }
                }

                Section {
                    HStack {
                        Text("Application & PHP Log Files")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        Button {
                            showClearLogFilesConfirmation = true
                        } label: {
                            Label("Clear All Log Files", systemImage: "trash")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                        .help("Clear All Log Files")
                        .disabled(viewModel.discoveredLogFiles.isEmpty)
                    }
                    .selectionDisabled()

                    if viewModel.discoveredLogFiles.isEmpty {
                        Text("No log files discovered")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.discoveredLogFiles) { file in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name)
                                    .font(.callout)
                                    .lineLimit(1)
                                Text("\(file.sourceLabel) · \(ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .tag(LogHubSelection.logFile(file.path))
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(minWidth: 200, idealWidth: 230)

            // Right: Filter bar + Logs
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("Filter log messages...", text: $searchQuery)
                            .textFieldStyle(.plain)
                    }
                    .padding(6)
                    .background(Color.secondary.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .frame(maxWidth: 240)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            SeverityPill(title: "All", selected: severityFilter == nil) {
                                severityFilter = nil
                            }
                            ForEach([LogSeverity.critical, .error, .warning, .info, .debug], id: \.self) { sev in
                                SeverityPill(title: sev.displayName, selected: severityFilter == sev) {
                                    severityFilter = (severityFilter == sev) ? nil : sev
                                }
                            }
                        }
                    }

                    Spacer()

                    Toggle("Auto-scroll", isOn: $autoScroll)
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    if case .logFile = selection {
                        Button("Truncate File") {
                            viewModel.truncateSelectedLogFile()
                        }
                        .controlSize(.small)
                    } else {
                        Button("Clear") {
                            viewModel.clearLogs()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(10)

                Divider()

                switch selection {
                case .processStream:
                    processLogListView
                case .logFile:
                    fileLogListView
                }
            }
        }
        .alert("Clear all log files?", isPresented: $showClearLogFilesConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All Log Files", role: .destructive) {
                viewModel.clearAllLogFiles()
            }
        } message: {
            Text("This permanently clears the contents of all listed application and PHP log files.")
        }
        .onChange(of: selection) { _, newSel in
            switch newSel {
            case .processStream:
                viewModel.selectLogFile(nil)
            case .logFile(let path):
                viewModel.selectLogFile(path)
            }
        }
    }

    @ViewBuilder
    private var processLogListView: some View {
        if filteredProcessLogs.isEmpty {
            emptyState("No process logs matching filter.")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(filteredProcessLogs) { entry in
                            HStack(alignment: .top, spacing: 8) {
                                Text(formatTime(entry.timestamp))
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                Text("[\(entry.source)]")
                                    .font(.caption.monospaced().bold())
                                    .foregroundStyle(colorForStream(entry.stream))
                                Text(entry.message)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                            .id(entry.id)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: filteredProcessLogs.count) { _, _ in
                    if autoScroll, let last = filteredProcessLogs.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var fileLogListView: some View {
        if filteredParsedLogs.isEmpty {
            emptyState("Log file is empty or no lines match the current filter.")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(filteredParsedLogs) { entry in
                            ParsedLogRow(entry: entry)
                                .id(entry.id)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: filteredParsedLogs.count) { _, _ in
                    if autoScroll, let last = filteredParsedLogs.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func emptyState(_ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "doc.text")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(text)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func formatTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    private func colorForStream(_ stream: LogStream) -> Color {
        switch stream {
        case .stdout: return .primary
        case .stderr: return .orange
        case .system: return .blue
        }
    }

    private func inferSeverity(_ entry: LogEntry) -> LogSeverity {
        let upper = entry.message.uppercased()
        if upper.contains("CRITICAL") || upper.contains("FATAL") { return .critical }
        if entry.stream == .stderr || upper.contains("ERROR") { return .error }
        if upper.contains("WARN") { return .warning }
        if upper.contains("DEBUG") { return .debug }
        return .info
    }
}

private struct ParsedLogRow: View {
    let entry: ParsedLogEntry
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                Text(entry.level.displayName)
                    .font(.caption2.monospaced().bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(colorForLevel(entry.level).opacity(0.16))
                    .foregroundStyle(colorForLevel(entry.level))
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                if let ts = entry.timestamp {
                    Text(ts)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }

                Text(entry.summary)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if entry.details != nil {
                    Button(expanded ? "Hide Trace" : "Stack Trace") {
                        expanded.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            if expanded, let details = entry.details {
                Text(details)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.vertical, 3)
    }

    private func colorForLevel(_ level: LogSeverity) -> Color {
        switch level {
        case .critical, .error: return .red
        case .warning: return .orange
        case .info: return .blue
        case .debug: return .teal
        case .raw: return .secondary
        }
    }
}

private struct SeverityPill: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(selected ? Color.accentColor : Color.secondary.opacity(0.14))
                .foregroundStyle(selected ? Color.white : Color.primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
