import HerdyCore
import SwiftUI

struct PHPView: View {
    @ObservedObject var viewModel: AppViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("PHP Installations")
                            .font(.title2.bold())
                        Text("Herdy automatically runs isolated on-demand PHP-FPM Unix sockets per PHP version.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        viewModel.refreshAll()
                    } label: {
                        Label("Rescan PHPs", systemImage: "arrow.clockwise")
                    }
                }

                if viewModel.phpInstallations.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No PHP-FPM binaries detected.")
                                .font(.headline)
                            Text("Install PHP via Homebrew (`brew install php` or `brew install php@8.4`) and click Rescan PHPs.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    ForEach(viewModel.phpInstallations) { php in
                        let isGlobal = (viewModel.config.globalPHPVersion ?? viewModel.phpInstallations.first?.version) == php.version
                        let isPoolRunning = viewModel.activeFPMPools.contains(php.version)
                        GroupBox {
                            HStack(alignment: .center, spacing: 14) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text("PHP \(php.version)")
                                            .font(.headline)
                                        Text(php.fullVersion)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                        if isGlobal {
                                            Text("Global Default")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(Color.accentColor.opacity(0.18))
                                                .foregroundStyle(Color.accentColor)
                                                .clipShape(Capsule())
                                        }
                                    }

                                    Text("Source: \(php.source)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text("FPM Socket: \(viewModel.phpSocketPath(for: php.version))")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }

                                Spacer()

                                HStack(spacing: 10) {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(isPoolRunning ? Color.green : Color.secondary.opacity(0.4))
                                            .frame(width: 8, height: 8)
                                        Text(isPoolRunning ? "FPM Active" : "Idle")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }

                                    if !isGlobal {
                                        Button("Set Default") {
                                            viewModel.setGlobalPHPVersion(php.version)
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                }
                            }
                            .padding(8)
                        }
                    }
                }
            }
            .padding(20)
        }
    }
}
