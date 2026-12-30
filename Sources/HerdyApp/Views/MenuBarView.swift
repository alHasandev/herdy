import HerdyCore
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                HerdyAppIconView(size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Herdy")
                        .font(.headline)
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    viewModel.toggleAllServices()
                } label: {
                    Text((viewModel.caddyRunning || viewModel.dnsRunning) ? "Stop All" : "Start All")
                }
                .buttonStyle(.borderedProminent)
                .tint((viewModel.caddyRunning || viewModel.dnsRunning) ? .red : .accentColor)
                .controlSize(.small)
            }

            Divider()

            if viewModel.sites.isEmpty {
                Text("No sites found yet. Open Dashboard to park a projects folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(viewModel.sites.prefix(12)) { site in
                            HStack(spacing: 8) {
                                Image(systemName: site.runtime.symbolName)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(site.name)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    Text(site.urlString(httpPort: viewModel.config.httpPort, httpsPort: viewModel.config.httpsPort))
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                if site.runtime.usesReverseProxy {
                                    let running = viewModel.siteStates[site.id]?.isRunning == true
                                    Button {
                                        if running {
                                            viewModel.stopSite(site.id)
                                        } else {
                                            viewModel.startSite(site.id)
                                        }
                                    } label: {
                                        Image(systemName: running ? "stop.circle.fill" : "play.circle.fill")
                                            .foregroundStyle(running ? .red : .green)
                                    }
                                    .buttonStyle(.plain)
                                    .help(running ? "Stop dev server" : "Start dev server")
                                }

                                Button {
                                    viewModel.openSiteInBrowser(site)
                                } label: {
                                    Image(systemName: "arrow.up.right.square")
                                }
                                .buttonStyle(.plain)
                                .help("Open in browser")
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }

            Divider()

            HStack(spacing: 8) {
                Circle()
                    .fill(viewModel.docker.isActiveProfileRunning ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Docker · \(viewModel.docker.activeProfileName)")
                        .font(.caption.weight(.medium))
                    Text(viewModel.docker.menuBarStatusDetail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if viewModel.docker.toolStatus?.colimaPath != nil {
                    Button(viewModel.docker.isActiveProfileRunning ? "Stop" : "Start") {
                        viewModel.docker.toggleActiveProfile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(viewModel.docker.isBusy)
                }
                Button("Open") {
                    viewModel.selectedTab = .docker
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "dashboard")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            Divider()

            HStack {
                Button("Open Dashboard") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "dashboard")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Herdy DB") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "herdy-db")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("Quit") {
                    viewModel.shutdown()
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .font(.caption)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private var statusSubtitle: String {
        let caddy = viewModel.caddyRunning ? "Proxy On" : "Proxy Off"
        let dns = viewModel.dnsRunning ? "DNS On" : "DNS Off"
        let runningServices = viewModel.serviceStates.values.filter(\.isRunning).count
        let shares = viewModel.exposeSessions.count
        let dockerPart = viewModel.docker.isActiveProfileRunning ? " · Docker \(viewModel.docker.runningContainersCount)" : ""
        return "\(caddy) · \(dns) · \(runningServices) svc · \(shares) shared\(dockerPart)"
    }
}
