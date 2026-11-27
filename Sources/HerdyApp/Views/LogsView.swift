import HerdyCore
import SwiftUI

struct LogsView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var sourceFilter: String = "all"

    private var availableSources: [String] {
        let unique = Set(viewModel.logs.map(\.source)).sorted()
        return ["all"] + unique
    }

    private var filteredLogs: [LogEntry] {
        if sourceFilter == "all" {
            return viewModel.logs
        }
        return viewModel.logs.filter { $0.source == sourceFilter }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("System & Process Logs")
                    .font(.headline)

                Spacer()

                Picker("Source", selection: $sourceFilter) {
                    ForEach(availableSources, id: \.self) { src in
                        Text(src == "all" ? "All Sources" : src).tag(src)
                    }
                }
                .frame(width: 180)

                Button("Clear") {
                    viewModel.clearLogs()
                }
            }
            .padding(12)

            Divider()

            if filteredLogs.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("No logs captured yet.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(filteredLogs) { entry in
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
                    .onChange(of: filteredLogs.count) { _, _ in
                        if let last = filteredLogs.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }
        }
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
}
