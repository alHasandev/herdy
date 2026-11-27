import HerdyCore
import SwiftUI

struct OnboardingSheetView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    var onInstallUpdate: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "server.rack")
                    .font(.largeTitle)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Herdy Setup Assistant")
                        .font(.title2.bold())
                    Text("Checks local requirements and installs only what is missing (already installed tools are skipped).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            SourceUpdateView(updater: viewModel.sourceUpdater) {
                // macOS defers the updater's quit request while a sheet is open.
                onInstallUpdate()
                dismiss()
            }

            VStack(spacing: 8) {
                ForEach(viewModel.requirements) { req in
                    HStack(spacing: 10) {
                        Image(systemName: req.installed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(req.installed ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(req.name)
                                .font(.body.weight(.medium))
                            Text(req.installed ? (req.installedPath ?? "Detected") : (req.brewFormula.map { "Missing — will run `brew install \($0)`" } ?? "Missing — install from https://brew.sh"))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(req.installed ? "Skipped (Installed)" : "Missing")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background((req.installed ? Color.green : Color.orange).opacity(0.15))
                            .foregroundStyle(req.installed ? .green : .orange)
                            .clipShape(Capsule())
                    }
                    .padding(10)
                    .background(Color.secondary.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            if let resolver = viewModel.diagnostics?.resolverStatus {
                HStack(spacing: 10) {
                    Image(systemName: resolverStatusIcon(resolver))
                        .foregroundStyle(resolverStatusColor(resolver))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Wildcard DNS Resolver (/etc/resolver/\(viewModel.config.tld))")
                            .font(.callout.weight(.medium))
                        Text(resolverWarningText(resolver))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if case .configuredForHerdy = resolver {
                        Text("Ready")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                    } else {
                        Button("Configure DNS...") {
                            viewModel.configureDNSResolverWithPrompt()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.07))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if !viewModel.installProgressLines.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(viewModel.installProgressLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .frame(height: 120)
                .background(Color.black.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                if viewModel.diagnostics?.caddyPath != nil {
                    Button("Trust Caddy Root CA...") {
                        viewModel.trustCaddyCAWithPrompt()
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                if viewModel.hasMissingInstallableRequirements {
                    Button {
                        viewModel.installMissingRequirements()
                    } label: {
                        if viewModel.isInstallingDependencies {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Installing...")
                            }
                        } else {
                            Text("Install Missing Requirements")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.isInstallingDependencies)
                } else {
                    Button("Done") {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(width: 580)
    }

    private func resolverStatusIcon(_ status: ResolverStatus) -> String {
        switch status {
        case .configuredForHerdy: return "checkmark.circle.fill"
        case .configuredExternal: return "exclamationmark.shield.fill"
        case .missing: return "network"
        }
    }

    private func resolverStatusColor(_ status: ResolverStatus) -> Color {
        switch status {
        case .configuredForHerdy: return .green
        case .configuredExternal: return .orange
        case .missing: return .blue
        }
    }

    private func resolverWarningText(_ status: ResolverStatus) -> String {
        switch status {
        case .configuredForHerdy(let port):
            return "Active on 127.0.0.1:\(port)"
        case .configuredExternal:
            return "Existing resolver detected (e.g. Laravel Herd). Click only if you want to switch *.\(viewModel.config.tld) to Herdy."
        case .missing:
            return "Required once so macOS routes *.\(viewModel.config.tld) to Herdy's embedded DNS."
        }
    }
}
