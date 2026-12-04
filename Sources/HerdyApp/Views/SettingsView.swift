import AppKit
import HerdyCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: AppViewModel

    @State private var tldInput: String = ""
    @State private var dnsPortInput: String = ""
    @State private var httpPortInput: String = ""
    @State private var httpsPortInput: String = ""
    @State private var caddyPathInput: String = ""
    @State private var cloudflareTokenInput: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Settings")
                    .font(.title2.bold())

                AssistantSettingsView(assistant: viewModel.assistant)
                DecisionModelSettingsView(assistant: viewModel.assistant)
                SourceUpdateView(updater: viewModel.sourceUpdater)

                // Parked Directories
                GroupBox("Parked Directories") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Every subfolder inside a parked directory is automatically exposed as `<folder>.\(viewModel.config.tld)`.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if viewModel.config.parkedPaths.isEmpty {
                            Text("No parked folders configured.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 6)
                        } else {
                            ForEach(viewModel.config.parkedPaths, id: \.self) { path in
                                HStack {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(.blue)
                                    Text(path)
                                        .font(.callout.monospaced())
                                        .textSelection(.enabled)
                                    Spacer()
                                    Button("Remove") {
                                        viewModel.unparkDirectory(path)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }

                        Button {
                            pickDirectory { path in
                                viewModel.parkDirectory(path)
                            }
                        } label: {
                            Label("Add Parked Directory...", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(8)
                }

                // Network & Caddy
                GroupBox("Network & Caddy") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            LabeledField(title: "Local TLD", text: $tldInput)
                            LabeledField(title: "DNS Port (UDP)", text: $dnsPortInput)
                            LabeledField(title: "HTTP Port", text: $httpPortInput)
                            LabeledField(title: "HTTPS Port", text: $httpsPortInput)
                        }

                        LabeledField(title: "Caddy Binary Override (optional)", text: $caddyPathInput)
                        LabeledField(title: "Cloudflare Named Tunnel Token (optional)", text: $cloudflareTokenInput)

                        HStack {
                            Spacer()
                            Button("Save Network Settings") {
                                viewModel.updateNetworkSettings(
                                    tld: tldInput,
                                    dnsPort: Int(dnsPortInput) ?? 10053,
                                    httpPort: Int(httpPortInput) ?? 80,
                                    httpsPort: Int(httpsPortInput) ?? 443,
                                    caddyPath: caddyPathInput,
                                    cloudflareToken: cloudflareTokenInput
                                )
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(8)
                }

                // Data & CLI
                GroupBox("Storage & Companion CLI") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Herdy Config & Runtime Data: `\(viewModel.herdyHomePath)`")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Text("To install the `herdy` CLI globally from the bundled app:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        let symlinkCmd = "sudo ln -sf \"/Applications/Herdy.app/Contents/Resources/herdy\" /usr/local/bin/herdy"
                        HStack {
                            Text(symlinkCmd)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                            Spacer()
                            Button("Copy") {
                                viewModel.copyToClipboard(symlinkCmd)
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(8)
                }
            }
            .padding(20)
        }
        .onAppear { syncInputs() }
    }

    private func syncInputs() {
        tldInput = viewModel.config.tld
        dnsPortInput = String(viewModel.config.dnsPort)
        httpPortInput = String(viewModel.config.httpPort)
        httpsPortInput = String(viewModel.config.httpsPort)
        caddyPathInput = viewModel.config.caddyBinaryPath ?? ""
        cloudflareTokenInput = viewModel.config.cloudflareTunnelToken ?? ""
    }

    private func pickDirectory(completion: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            completion(url.path)
        }
    }
}

private struct LabeledField: View {
    let title: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.callout.monospaced())
        }
    }
}
