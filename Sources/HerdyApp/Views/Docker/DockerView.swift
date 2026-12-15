import HerdyCore
import SwiftUI

struct DockerView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var docker: DockerViewModel

    @State private var showInspectorSheet = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            if let error = docker.lastError {
                DockerBannerView(
                    message: error,
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .red,
                    buttonTitle: "Dismiss",
                    action: { docker.lastError = nil }
                )
            } else if let status = docker.toolStatus, status.isReadyForColima, status.isContextMismatch {
                let contextName = status.activeDockerContext ?? "other"
                DockerBannerView(
                    message: "CLI context is '\(contextName)' (Herdy targets Colima socket directly). Activate '\(status.expectedColimaContext)' to match in Terminal.",
                    systemImage: "arrow.triangle.2.circlepath",
                    tint: .orange,
                    buttonTitle: "Activate CLI Context",
                    action: { docker.activateCLIContext() }
                )
            }

            if let status = docker.toolStatus, !status.isReadyForColima {
                DockerSetupRequiredView(docker: docker, status: status)
            } else {
                subTabBar

                Divider()

                Group {
                    switch docker.selectedSubTab {
                    case .containers:
                        DockerContainersView(docker: docker)
                    case .compose:
                        DockerComposeView(viewModel: viewModel, docker: docker)
                    case .images:
                        DockerImagesView(docker: docker)
                    case .volumes:
                        DockerVolumesView(docker: docker)
                    case .networks:
                        DockerNetworksView(docker: docker)
                    case .colimaVM:
                        ColimaVMView(docker: docker)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .bottom) {
            if docker.isBusy, let op = docker.activeOperationLabel {
                DockerActivityToast(label: op)
                    .padding(.bottom, viewModel.activeToast != nil ? 64 : 18)
                    .padding(.horizontal, 20)
                    .allowsHitTesting(false)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.25), value: docker.isBusy)
        .animation(.spring(duration: 0.25), value: viewModel.activeToast != nil)
        .sheet(item: $docker.inspectedContainerRef, onDismiss: {
            docker.closeContainerInspector()
        }) { container in
            DockerContainerInspectorSheet(
                docker: docker,
                container: container,
                initialTab: docker.inspectorInitialTab
            )
        }
        .sheet(item: $docker.composeLogsStack, onDismiss: {
            docker.closeComposeLogs()
        }) { stack in
            DockerComposeLogsSheet(docker: docker, stack: stack)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Docker (Colima)")
                    .font(.title2.bold())
                Text(headerSubtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !docker.profiles.isEmpty {
                Picker("Profile", selection: Binding(
                    get: { docker.activeProfileName },
                    set: { docker.selectProfile($0) }
                )) {
                    ForEach(docker.profiles) { profile in
                        HStack {
                            Text(profile.name)
                            if !profile.isDockerRuntime {
                                Text("(\(profile.runtime))")
                            }
                        }
                        .tag(profile.name)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(docker.isActiveProfileRunning ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 8, height: 8)
                Text(docker.isActiveProfileRunning ? "VM Running" : "VM Stopped")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.1))
            .clipShape(Capsule())

            if docker.toolStatus?.isReadyForColima == true {
                if docker.isActiveProfileRunning {
                    Button {
                        let cfg = docker.loadProfileConfig(docker.activeProfileName)
                        docker.restartProfile(config: cfg)
                    } label: {
                        Label("Restart VM", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.bordered)
                    .disabled(docker.isBusy)

                    Button(role: .destructive) {
                        docker.stopActiveProfile()
                    } label: {
                        Label("Stop VM", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(docker.isBusy)
                } else {
                    Button {
                        docker.startActiveProfile()
                    } label: {
                        Label("Start VM", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(docker.isBusy)
                }
            }

            Button {
                docker.refreshAll()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .help("Refresh Colima and Docker status")
            .disabled(docker.isRefreshing || docker.isBusy)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    private var headerSubtitle: String {
        if let profile = docker.activeProfileStatus {
            return "Profile '\(profile.name)' · \(profile.specsSummary) · \(profile.runtime)"
        }
        return "Lightweight container runtime & Docker resource manager powered by Colima."
    }

    private var subTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(DockerSubTab.allCases) { tab in
                    let isSelected = docker.selectedSubTab == tab
                    Button {
                        docker.selectedSubTab = tab
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tab.symbolName)
                            Text(tabTitleWithCount(tab))
                        }
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(isSelected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.08))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
        }
    }

    private func tabTitleWithCount(_ tab: DockerSubTab) -> String {
        switch tab {
        case .containers:
            return docker.containers.isEmpty ? tab.title : "\(tab.title) (\(docker.runningContainersCount)/\(docker.containers.count))"
        case .compose:
            return docker.composeStacks.isEmpty ? tab.title : "\(tab.title) (\(docker.composeStacks.count))"
        case .images:
            return docker.images.isEmpty ? tab.title : "\(tab.title) (\(docker.images.count))"
        case .volumes:
            return docker.volumes.isEmpty ? tab.title : "\(tab.title) (\(docker.volumes.count))"
        case .networks:
            return docker.networks.isEmpty ? tab.title : "\(tab.title) (\(docker.networks.count))"
        case .colimaVM:
            return docker.profiles.isEmpty ? tab.title : "\(tab.title) (\(docker.profiles.count))"
        }
    }
}

private struct DockerBannerView: View {
    let message: String
    let systemImage: String
    let tint: Color
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(message)
                .font(.callout)
                .lineLimit(2)
            Spacer()
            Button(buttonTitle, action: action)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(tint.opacity(0.12))
    }
}

private struct DockerActivityToast: View {
    let label: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(label)
                .font(.callout.weight(.medium))
                .lineLimit(2)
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

private struct DockerSetupRequiredView: View {
    @ObservedObject var docker: DockerViewModel
    let status: DockerToolStatus

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GroupBox("Colima & Docker Tools Setup") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Herdy uses Colima + Docker CLI for lightweight container management without Docker Desktop.")
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        ToolStatusRow(name: "Colima", path: status.colimaPath, detail: status.colimaVersion)
                        ToolStatusRow(name: "Docker CLI", path: status.dockerPath, detail: status.dockerVersion)
                        ToolStatusRow(
                            name: "Docker Compose",
                            path: status.dockerComposePath,
                            detail: status.dockerComposeIsPlugin ? "CLI plugin ready" : (status.dockerComposePath != nil ? "Plugin config needed" : nil)
                        )
                        ToolStatusRow(name: "Docker Buildx", path: status.dockerBuildxPath, detail: nil)

                        HStack(spacing: 10) {
                            if status.hasMissingTools {
                                Button {
                                    docker.installMissingTools()
                                } label: {
                                    Label("Install Missing Docker Tools", systemImage: "arrow.down.circle.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(docker.isBusy || status.homebrewPath == nil)
                            }

                            if !status.cliPluginsConfigured {
                                Button {
                                    docker.configureCLIPlugins()
                                } label: {
                                    Label("Fix Docker CLI Plugins", systemImage: "wrench.and.screwdriver")
                                }
                                .buttonStyle(.bordered)
                                .disabled(docker.isBusy)
                            }

                            if status.homebrewPath == nil {
                                Text("Homebrew is required for 1-click install (https://brew.sh).")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    .padding(10)
                }

                if !docker.operationLogs.isEmpty {
                    GroupBox("Installation Output") {
                        ScrollView {
                            Text(docker.operationLogs.joined(separator: "\n"))
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                        .frame(height: 180)
                    }
                }
            }
            .padding(20)
        }
    }
}

private struct ToolStatusRow: View {
    let name: String
    let path: String?
    let detail: String?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: path != nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(path != nil ? .green : .orange)
            Text(name)
                .font(.callout.weight(.medium))
            Text(path ?? "Missing")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
