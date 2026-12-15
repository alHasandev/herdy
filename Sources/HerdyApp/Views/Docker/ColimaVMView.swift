import HerdyCore
import SwiftUI

struct ColimaVMView: View {
    @ObservedObject var docker: DockerViewModel

    @State private var showCreateSheet = false
    @State private var editingProfile: ColimaProfileStatus? = nil
    @State private var deleteCandidate: ColimaProfileStatus? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Colima VM Profiles")
                            .font(.headline)
                        Text("Manage multiple Colima virtual machines, hardware allocations, and macOS virtualization options.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        showCreateSheet = true
                    } label: {
                        Label("New Profile...", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(docker.isBusy)
                }

                if docker.profiles.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No Colima Profiles Created Yet")
                                .font(.headline)
                            Text("Start the default profile or create a new named profile to initialize a Colima Docker VM.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Button("Start Default Profile") {
                                    docker.startActiveProfile()
                                }
                                .buttonStyle(.borderedProminent)
                                Button("Create Custom Profile...") {
                                    showCreateSheet = true
                                }
                                .buttonStyle(.bordered)
                            }
                            .disabled(docker.isBusy)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    ForEach(docker.profiles) { profile in
                        profileCard(profile)
                    }
                }

                GroupBox("Herdy Integration & Lifecycle") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(
                            "Auto-start active Colima profile when clicking Start Services",
                            isOn: Binding(
                                get: { docker.settings.autoStartOnCoreServices },
                                set: { enabled in
                                    docker.updateDockerSettings { $0.autoStartOnCoreServices = enabled }
                                }
                            )
                        )
                        Toggle(
                            "Stop active Colima profile when quitting Herdy",
                            isOn: Binding(
                                get: { docker.settings.stopOnQuit },
                                set: { enabled in
                                    docker.updateDockerSettings { $0.stopOnQuit = enabled }
                                }
                            )
                        )
                        if let status = docker.toolStatus, !status.cliPluginsConfigured {
                            HStack {
                                Text("Homebrew `docker-compose` plugin is not yet linked in ~/.docker/config.json.")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                Spacer()
                                Button("Fix Docker CLI Plugins") {
                                    docker.configureCLIPlugins()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(6)
                }

                if !docker.operationLogs.isEmpty {
                    GroupBox("VM Operation Output") {
                        ScrollView {
                            Text(docker.operationLogs.joined(separator: "\n"))
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                        }
                        .frame(height: 170)
                    }
                }
            }
            .padding(20)
        }
        .sheet(isPresented: $showCreateSheet) {
            ColimaProfileEditorSheet(docker: docker, existingProfile: nil)
        }
        .sheet(item: $editingProfile) { profile in
            ColimaProfileEditorSheet(docker: docker, existingProfile: profile)
        }
        .alert(
            "Delete Colima Profile?",
            isPresented: Binding(get: { deleteCandidate != nil }, set: { if !$0 { deleteCandidate = nil } }),
            presenting: deleteCandidate
        ) { profile in
            Button("Delete", role: .destructive) {
                docker.deleteProfile(profile.name)
            }
            Button("Cancel", role: .cancel) {}
        } message: { profile in
            Text("This deletes VM '\(profile.name)' and all containers/images/volumes stored inside it.")
        }
    }

    private func profileCard(_ profile: ColimaProfileStatus) -> some View {
        let isActive = profile.name == docker.activeProfileName

        return GroupBox {
            HStack(spacing: 12) {
                Circle()
                    .fill(profile.status.isRunning ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 10, height: 10)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(profile.name)
                            .font(.headline)

                        if isActive {
                            Text("Active")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15))
                                .foregroundStyle(Color.accentColor)
                                .clipShape(Capsule())
                        }

                        if !profile.isDockerRuntime {
                            Text("\(profile.runtime) (read-only)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.15))
                                .foregroundStyle(.orange)
                                .clipShape(Capsule())
                        }
                    }

                    Text("\(profile.status.label) · \(profile.specsSummary)\(profile.address.map { " · IP \($0)" } ?? "")")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 6) {
                    if !isActive && profile.isDockerRuntime {
                        Button("Use") {
                            docker.selectProfile(profile.name)
                        }
                    }

                    if profile.isDockerRuntime {
                        if profile.status.isRunning {
                            Button("Stop") {
                                docker.stopProfile(profile.name)
                            }
                            .tint(.red)
                        } else {
                            Button("Start") {
                                let cfg = docker.loadProfileConfig(profile.name)
                                docker.startProfile(config: cfg)
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        Button("Configure...") {
                            editingProfile = profile
                        }

                        Button("Activate Context") {
                            docker.activateCLIContext(profile: profile.name)
                        }

                        Button(role: .destructive) {
                            deleteCandidate = profile
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(docker.isBusy)
            }
            .padding(6)
        }
    }
}
