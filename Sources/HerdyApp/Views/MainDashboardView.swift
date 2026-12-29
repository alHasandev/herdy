import HerdyCore
import SwiftUI

struct MainDashboardView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @Environment(\.openWindow) private var openWindow
    @State private var isRuntimesExpanded: Bool = true
    @State private var openSettingsAfterOnboardingDismiss: Bool = false

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: $viewModel.selectedTab) {
                    Label("Sites", systemImage: "globe")
                        .tag(SidebarTab.sites)

                    DisclosureGroup(isExpanded: $isRuntimesExpanded) {
                        ForEach(ManagedRuntimeKind.allCases) { kind in
                            HStack(spacing: 6) {
                                Label(kind.displayName, systemImage: kind.symbolName)
                                Spacer()
                                if let active = viewModel.defaultInstallation(for: kind) {
                                    Text(active.version)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .tag(SidebarTab.runtime(kind))
                        }
                    } label: {
                        Label("Runtimes", systemImage: "cpu")
                    }

                    Label("Services", systemImage: "cylinder.split.1x2")
                        .tag(SidebarTab.services)
                    Label("Docker", systemImage: "shippingbox")
                        .tag(SidebarTab.docker)
                    Label("Expose", systemImage: "network")
                        .tag(SidebarTab.expose)
                    Label("Logs", systemImage: "doc.text.magnifyingglass")
                        .tag(SidebarTab.logs)
                    Label("Assistant", systemImage: "bubble.left.and.text.bubble.right")
                        .tag(SidebarTab.assistant)
                    Label("Infrastructure", systemImage: "server.rack")
                        .tag(SidebarTab.infrastructure)
                    Label("Settings", systemImage: "gearshape")
                        .tag(SidebarTab.settings)
                }
                .listStyle(.sidebar)

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    let localServices = viewModel.managedServices.filter { !$0.isRemote }
                    let activeSvcCount = localServices.filter { viewModel.serviceStates[$0.id]?.isRunning == true }.count
                    let remoteServices = viewModel.managedServices.filter(\.isRemote)
                    let savedConnections = viewModel.config.databaseConnections
                    let connectedDatabases = savedConnections.filter { dbViewModel.connectedIDs.contains($0.id) }.count
                    let authenticatedRemoteServices = remoteServices.filter { service in
                        guard let result = viewModel.remoteProbeResults[service.id] else { return false }
                        return result.reachable && result.authenticated
                    }.count
                    let connectedCount = connectedDatabases + authenticatedRemoteServices
                    let externalCount = savedConnections.count + remoteServices.count
                    StatusDotRow(label: "Caddy Proxy", active: viewModel.caddyRunning, detail: ":\(viewModel.config.httpsPort)")
                    StatusDotRow(label: "Wildcard DNS", active: viewModel.dnsRunning, detail: "*.\(viewModel.config.tld)")
                    StatusDotRow(label: "PHP-FPM Pools", active: !viewModel.activeFPMPools.isEmpty, detail: "\(viewModel.activeFPMPools.count) active")
                    StatusDotRow(label: "Managed Services", active: activeSvcCount > 0, detail: "\(activeSvcCount)/\(localServices.count)")
                    DockerStatusRow(docker: viewModel.docker)
                    StatusDotRow(label: "Connected Services", active: connectedCount > 0, detail: "\(connectedCount)/\(externalCount)")
                    StatusDotRow(label: "Active Shares", active: !viewModel.exposeSessions.isEmpty, detail: "\(viewModel.exposeSessions.count)")

                    Button {
                        viewModel.toggleAllServices()
                    } label: {
                        Label(
                            (viewModel.caddyRunning || viewModel.dnsRunning) ? "Stop Services" : "Start Services",
                            systemImage: (viewModel.caddyRunning || viewModel.dnsRunning) ? "stop.fill" : "play.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint((viewModel.caddyRunning || viewModel.dnsRunning) ? .red : .accentColor)
                    .padding(.top, 4)
                }
                .padding(12)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            VStack(spacing: 0) {
                if let error = viewModel.lastError {
                    AlertBanner(
                        title: error,
                        systemImage: "exclamationmark.triangle.fill",
                        tint: .red,
                        actionLabel: "Dismiss",
                        action: { viewModel.lastError = nil }
                    )
                } else if let diag = viewModel.diagnostics, diag.caddyPath == nil {
                    AlertBanner(
                        title: "Caddy is not installed. Install Caddy via Homebrew to enable auto-HTTPS & reverse proxy.",
                        systemImage: "wrench.and.screwdriver.fill",
                        tint: .orange,
                        actionLabel: "Install Caddy...",
                        action: { viewModel.showOnboardingSheet = true }
                    )
                } else if let diag = viewModel.diagnostics, diag.hasBlockingPortConflict && !viewModel.caddyRunning {
                    let procName = diag.httpsPortConflict?.processName ?? diag.httpPortConflict?.processName ?? "another process"
                    AlertBanner(
                        title: "Ports \(viewModel.config.httpPort)/\(viewModel.config.httpsPort) are currently used by \(procName).",
                        systemImage: "network.badge.shield.half.filled",
                        tint: .orange,
                        actionLabel: "Use Coexist Ports (8080/8443)",
                        action: { viewModel.switchToCoexistPorts() }
                    )
                }

                Group {
                    switch viewModel.selectedTab {
                    case .sites:
                        SitesView(viewModel: viewModel)
                    case .runtime(let kind):
                        RuntimeView(viewModel: viewModel, kind: kind)
                    case .services:
                        ServicesView(viewModel: viewModel, dbViewModel: dbViewModel)
                    case .docker:
                        DockerView(viewModel: viewModel, docker: viewModel.docker)
                    case .expose:
                        ExposeView(viewModel: viewModel)
                    case .logs:
                        LogsView(viewModel: viewModel)
                    case .infrastructure:
                        InfrastructureView(viewModel: viewModel)
                    case .assistant:
                        AssistantView(viewModel: viewModel, assistant: viewModel.assistant)
                    case .settings:
                        SettingsView(viewModel: viewModel)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .bottom) {
                if let toast = viewModel.activeToast {
                    ToastBanner(toast: toast) {
                        viewModel.dismissToast()
                    }
                    .padding(.bottom, 18)
                    .padding(.horizontal, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.25), value: viewModel.activeToast)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "herdy-db")
                } label: {
                    Label("Herdy DB", systemImage: "tablecells")
                }
                .help("Open Herdy DB database viewer & editor")

                Button {
                    viewModel.showOnboardingSheet = true
                } label: {
                    Label("Setup Assistant", systemImage: "checklist")
                }
                .help("Check and install missing requirements (Caddy, PHP, DNS)")

                Button {
                    viewModel.refreshAll()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Rescan parked directories and reload diagnostics")
            }
        }
        .onChange(of: viewModel.selectedTab, initial: true) { _, tab in
            viewModel.docker.setDockerTabVisible(tab == .docker)
        }
        .sheet(isPresented: $viewModel.showOnboardingSheet, onDismiss: {
            if openSettingsAfterOnboardingDismiss {
                openSettingsAfterOnboardingDismiss = false
                viewModel.selectedTab = .settings
            }
        }) {
            OnboardingSheetView(viewModel: viewModel) {
                openSettingsAfterOnboardingDismiss = true
            }
        }
    }
}

private struct DockerStatusRow: View {
    @ObservedObject var docker: DockerViewModel

    var body: some View {
        StatusDotRow(label: "Docker (Colima)", active: docker.isActiveProfileRunning, detail: docker.sidebarStatusDetail)
    }
}

private struct StatusDotRow: View {
    let label: String
    let active: Bool
    let detail: String

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(active ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 8, height: 8)
            Text(label)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            Spacer(minLength: 4)
            Text(detail)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

private struct AlertBanner: View {
    let title: String
    let systemImage: String
    let tint: Color
    let actionLabel: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(title)
                .font(.callout)
                .lineLimit(2)
            Spacer()
            Button(actionLabel, action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(tint.opacity(0.12))
    }
}

private struct ToastBanner: View {
    let toast: ToastNotification
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.systemImage)
                .foregroundStyle(.green)
            Text(toast.message)
                .font(.callout.weight(.medium))
                .lineLimit(2)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)
    }
}
