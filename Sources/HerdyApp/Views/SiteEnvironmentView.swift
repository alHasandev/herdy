import SwiftUI
import HerdyCore

struct SiteEnvironmentView: View {
    @ObservedObject var viewModel: AppViewModel
    let site: DetectedSite
    @State private var integration: Varlock?
    @State private var report: Varlock.Report?
    @State private var checking = false

    var body: some View {
        GroupBox("Varlock") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Use Varlock on server start", isOn: Binding(
                    get: { site.varlockEnabled },
                    set: { viewModel.setVarlock(site.id, enabled: $0) }
                ))
                .disabled(!site.varlockEnabled && integration?.issue != nil)
                Text("Local to this project. Restart the server to apply changes. Only run Varlock in trusted projects.")
                    .foregroundStyle(.secondary)
                if let integration {
                    InfoRow(label: "CLI", value: integration.executable?.path ?? "Not found")
                    InfoRow(label: ".env.schema", value: integration.hasSchema ? "Detected" : "Not found")
                    if let issue = integration.issue {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    HStack {
                        Button("Validate") {
                            checking = true
                            report = nil
                            Task {
                                report = await Task.detached { integration.validate() }.value
                                checking = false
                            }
                        }
                        .disabled(checking || integration.issue != nil)
                        Button("Refresh") { refresh() }.disabled(checking)
                        if checking { ProgressView().controlSize(.small) }
                        Spacer()
                        Link("Varlock documentation", destination: URL(string: "https://varlock.dev/")!)
                    }
                }
                if let report {
                    Divider()
                    Label(report.summary, systemImage: report.valid ? "checkmark.circle" : "exclamationmark.circle")
                        .foregroundStyle(report.valid ? Color.green : .orange)
                    ForEach(report.keys, id: \.self) { key in
                        InfoRow(label: key, value: report.invalid.contains(key) ? "Invalid or missing" : report.valid ? "Valid" : "—")
                    }
                }
            }
            .padding(6)
        }
        .onChange(of: site, initial: true) { _, _ in refresh() }
    }

    private func refresh() {
        integration = viewModel.varlock(for: site)
        report = nil
    }
}
