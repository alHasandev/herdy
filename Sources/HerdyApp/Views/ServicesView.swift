import HerdyCore
import SwiftUI

struct ServicesView: View {
    @ObservedObject var viewModel: AppViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Core Services & Environment")
                            .font(.title2.bold())
                        Text("Caddy auto-HTTPS reverse proxy, embedded wildcard DNS (*.\(viewModel.config.tld)), and port diagnostics.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        viewModel.toggleAllServices()
                    } label: {
                        Label(
                            (viewModel.caddyRunning || viewModel.dnsRunning) ? "Stop All" : "Start All",
                            systemImage: (viewModel.caddyRunning || viewModel.dnsRunning) ? "stop.fill" : "play.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint((viewModel.caddyRunning || viewModel.dnsRunning) ? .red : .accentColor)
                }

                // Service Status Cards
                HStack(spacing: 12) {
                    ServiceCard(
                        title: "Caddy Proxy",
                        running: viewModel.caddyRunning,
                        detail: viewModel.diagnostics?.caddyVersion ?? (viewModel.diagnostics?.caddyPath == nil ? "Not Installed" : "Installed"),
                        portInfo: "HTTP :\(viewModel.config.httpPort) · HTTPS :\(viewModel.config.httpsPort)"
                    )
                    ServiceCard(
                        title: "Embedded DNS",
                        running: viewModel.dnsRunning,
                        detail: "*.\(viewModel.config.tld) → 127.0.0.1",
                        portInfo: "UDP 127.0.0.1:\(viewModel.config.dnsPort)"
                    )
                    ServiceCard(
                        title: "macOS Resolver",
                        running: {
                            if case .configuredForHerdy = viewModel.diagnostics?.resolverStatus { return true }
                            return false
                        }(),
                        detail: viewModel.diagnostics?.resolverStatus.descriptionText ?? "Checking...",
                        portInfo: "/etc/resolver/\(viewModel.config.tld)"
                    )
                }

                // Requirements & Auto-Setup
                GroupBox("Requirements & Auto-Setup") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(viewModel.requirements) { req in
                            HStack(spacing: 8) {
                                Image(systemName: req.installed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(req.installed ? .green : .orange)
                                Text(req.name)
                                    .font(.callout.weight(.medium))
                                Text(req.installed ? (req.installedPath ?? "Installed") : "Missing")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Text(req.installed ? "Installed (Skipped)" : "Missing")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(req.installed ? .green : .orange)
                            }
                        }

                        HStack(spacing: 10) {
                            if viewModel.hasMissingInstallableRequirements {
                                Button {
                                    viewModel.showOnboardingSheet = true
                                } label: {
                                    Label("Install Missing Requirements...", systemImage: "arrow.down.circle.fill")
                                }
                                .buttonStyle(.borderedProminent)
                            } else {
                                Label("All Homebrew requirements installed", systemImage: "checkmark.seal.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            }

                            Spacer()

                            Button("Configure /etc/resolver/\(viewModel.config.tld)...") {
                                viewModel.configureDNSResolverWithPrompt()
                            }
                            .controlSize(.small)

                            Button("Trust Caddy Root CA...") {
                                viewModel.trustCaddyCAWithPrompt()
                            }
                            .controlSize(.small)
                            .disabled(viewModel.diagnostics?.caddyPath == nil)
                        }
                    }
                    .padding(8)
                }

                // Port Mode Toggle
                GroupBox("Port Mode (Coexistence with Laravel Herd / Nginx)") {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(viewModel.config.httpPort == 80 ? "Standard Ports (80 / 443)" : "Coexist Ports (\(viewModel.config.httpPort) / \(viewModel.config.httpsPort))")
                                .font(.headline)
                            Text("Use 8080/8443 when another local server (such as Herd's nginx-arm64) already binds ports 80 and 443.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Standard (80/443)") {
                            viewModel.switchToStandardPorts()
                        }
                        .disabled(viewModel.config.httpPort == 80 && viewModel.config.httpsPort == 443)

                        Button("Coexist (8080/8443)") {
                            viewModel.switchToCoexistPorts()
                        }
                        .disabled(viewModel.config.httpPort == 8080 && viewModel.config.httpsPort == 8443)
                    }
                    .padding(8)
                }

                // One-time macOS Setup Commands
                GroupBox("macOS Setup Commands (Caddy, Wildcard DNS Resolver & Local Root CA)") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Run these commands in Terminal if Caddy, `/etc/resolver/\(viewModel.config.tld)`, or the local Root CA isn't configured yet:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                viewModel.copyToClipboard(viewModel.setupInstructions)
                            } label: {
                                Label("Copy Commands", systemImage: "doc.on.doc")
                            }
                            .controlSize(.small)
                        }

                        Text(viewModel.setupInstructions)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .padding(8)
                }

                // Generated Caddyfile Preview
                GroupBox("Generated Caddyfile Preview") {
                    ScrollView {
                        Text(viewModel.generatedCaddyfilePreview)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(height: 220)
                }
            }
            .padding(20)
        }
    }
}

private struct ServiceCard: View {
    let title: String
    let running: Bool
    let detail: String
    let portInfo: String

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Circle()
                        .fill(running ? Color.green : Color.secondary.opacity(0.4))
                        .frame(width: 9, height: 9)
                    Text(title)
                        .font(.headline)
                    Spacer()
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(portInfo)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
