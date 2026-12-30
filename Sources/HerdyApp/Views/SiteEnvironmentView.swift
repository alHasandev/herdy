import SwiftUI
import HerdyCore

struct SiteEnvironmentView: View {
    @ObservedObject var viewModel: AppViewModel
    let site: DetectedSite
    @State private var integration: Varlock?
    @State private var report: Varlock.Report?
    @State private var checking = false

    @State private var storage = Varlock.SecretStorage.keychain
    @State private var selectedKey = ""
    @State private var secret = ""
    @State private var notice: String?
    @State private var confirming = false

    var body: some View {
        GroupBox("Varlock") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Use Varlock on server start", isOn: Binding(
                    get: { site.varlockEnabled },
                    set: { viewModel.setVarlock(site.id, enabled: $0) }
                ))
                .disabled(checking || (!site.varlockEnabled && integration?.issue != nil))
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
                            clearInput()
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
                if site.varlockEnabled, let integration {
                    Divider()
                    Toggle("Manage secrets for this project", isOn: Binding(
                        get: { site.varlockSecrets },
                        set: { viewModel.setVarlockSecrets(site.id, enabled: $0) }
                    ))
                    .disabled(checking)
                    if site.varlockSecrets {
                        secretControls(integration)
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
        .onDisappear { clearInput() }
        .onChange(of: site, initial: true) { _, _ in refresh() }
    }

    @ViewBuilder
    private func secretControls(_ integration: Varlock) -> some View {
        Text("Add a reference to .env.local. Existing entries are preserved. Turning this off hides the editor and keeps saved references.")
            .font(.callout).foregroundStyle(.secondary)
        if let notice { Text(verbatim: notice).textSelection(.enabled) }
        if let report, !report.sensitiveKeys.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Variable", selection: $selectedKey) {
                    Text("Choose a sensitive variable").tag("")
                    ForEach(report.sensitiveKeys, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                .onChange(of: selectedKey) { secret = "" }
                Picker("Storage", selection: $storage) {
                    ForEach(Varlock.SecretStorage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if storage == .encrypted {
                    Text("Only this device can decrypt the value. Keep a separate recovery copy.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                SecureField("Secret value", text: $secret)
                    .textFieldStyle(.roundedBorder)
                    .disabled(selectedKey.isEmpty)
                Button("Add Secret…") { confirming = true }
                    .disabled(selectedKey.isEmpty || secret.isEmpty)
                    .alert("Save \(selectedKey) using \(storage.rawValue)?", isPresented: $confirming) {
                        Button("Cancel", role: .cancel) { secret = "" }
                        Button("Save") { save(integration, report: report) }
                    } message: {
                        Text("Only continue if you trust this executable. It will receive the secret through standard input.\n\n\(integration.executable?.resolvingSymlinksInPath().path ?? "Unavailable")")
                    }
            }
            .disabled(checking)
        } else if !checking {
            Text(report == nil ? "Click Validate to find sensitive variables." : "No sensitive variables found. Check @sensitive in .env.schema.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func save(_ integration: Varlock, report: Varlock.Report) {
        let key = selectedKey
        let value = secret
        let method = storage
        clearInput()
        checking = true
        Task {
            let message = await Task.detached {
                do {
                    try integration.addSecret(key: key, value: value, storage: method, report: report)
                    return "Added \(key) to .env.local. Validate again and restart the server."
                } catch {
                    return error.localizedDescription
                }
            }.value
            self.report = nil
            notice = message
            checking = false
        }
    }

    private func clearInput() {
        secret = ""
        selectedKey = ""
        notice = nil
    }

    private func refresh() {
        clearInput()
        integration = viewModel.varlock(for: site)
        report = nil
    }
}
