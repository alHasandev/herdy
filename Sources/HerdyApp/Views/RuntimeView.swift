import HerdyCore
import SwiftUI

struct RuntimeView: View {
    @ObservedObject var viewModel: AppViewModel
    let kind: ManagedRuntimeKind
    @State private var uninstallCandidate: RuntimeUninstallPlan? = nil

    private var installations: [RuntimeInstallation] {
        viewModel.installations(for: kind)
    }

    private var activeInstallation: RuntimeInstallation? {
        viewModel.defaultInstallation(for: kind)
    }

    private var recipes: [RuntimeInstallRecipe] {
        RuntimeManager.installRecipes(for: kind)
    }

    private var matchingSites: [DetectedSite] {
        viewModel.sites(for: kind)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    HStack(spacing: 12) {
                        Image(systemName: kind.symbolName)
                            .font(.title2)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 30)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(kind.displayName) Runtime")
                                .font(.title2.bold())
                            Text(kind.subtitle)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        viewModel.refreshAll()
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Installed Versions")
                        .font(.headline)

                    if kind == .php {
                        phpInstalledSection
                    } else {
                        genericInstalledSection
                    }
                }

                GroupBox("Install & Manage \(kind.displayName)") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(recipes) { recipe in
                            let installed = RuntimeManager.isRecipeInstalled(recipe, installations: installations)
                            let isInstallingThis = viewModel.isInstallingRuntime && viewModel.installingRecipeID == recipe.id
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(recipe.label)
                                        .font(.callout.weight(.medium))
                                    Text(recipe.commandPreview)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if installed {
                                    HStack(spacing: 8) {
                                        Text("Installed")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.green.opacity(0.16))
                                            .foregroundStyle(.green)
                                            .clipShape(Capsule())

                                        if let matched = RuntimeManager.matchingInstallation(for: recipe, installations: installations),
                                           let plan = RuntimeManager.uninstallPlan(for: matched, herdyBinDir: viewModel.herdyBinDir) {
                                            uninstallButton(for: plan)
                                        }
                                    }
                                } else {
                                    Button {
                                        viewModel.installRuntime(recipe: recipe)
                                    } label: {
                                        if isInstallingThis {
                                            HStack(spacing: 6) {
                                                ProgressView().controlSize(.small)
                                                Text("Installing...")
                                            }
                                        } else {
                                            Label("Install", systemImage: "arrow.down.circle")
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(viewModel.isMutatingRuntime)
                                }
                            }
                            if recipe.id != recipes.last?.id {
                                Divider()
                            }
                        }
                    }
                    .padding(8)
                }

                if viewModel.lastInstalledRuntimeKind == kind && !viewModel.runtimeInstallLogs.isEmpty {
                    runtimeOutputSection
                }

                if !matchingSites.isEmpty {
                    GroupBox("Sites Using \(kind.displayName) (\(matchingSites.count))") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(matchingSites) { site in
                                HStack(spacing: 10) {
                                    Image(systemName: site.runtime.symbolName)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 18)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(site.name)
                                            .font(.callout.weight(.medium))
                                        Text(site.urlString(httpPort: viewModel.config.httpPort, httpsPort: viewModel.config.httpsPort))
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(site.runtime.displayName)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Button("Open Site") {
                                        viewModel.selectedSiteID = site.id
                                        viewModel.selectedTab = .sites
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                if site.id != matchingSites.last?.id {
                                    Divider()
                                }
                            }
                        }
                        .padding(8)
                    }
                }
            }
            .padding(20)
        }
        .confirmationDialog(
            "Uninstall \(uninstallCandidate?.label ?? kind.displayName)?",
            isPresented: Binding(
                get: { uninstallCandidate != nil },
                set: { if !$0 { uninstallCandidate = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let plan = uninstallCandidate {
                Button("Uninstall", role: .destructive) {
                    viewModel.uninstallRuntime(plan: plan)
                    uninstallCandidate = nil
                }
                Button("Cancel", role: .cancel) {
                    uninstallCandidate = nil
                }
            }
        } message: {
            if let plan = uninstallCandidate {
                Text(uninstallConfirmationMessage(for: plan))
            }
        }
    }

    @ViewBuilder
    private var phpInstalledSection: some View {
        if viewModel.phpInstallations.isEmpty {
            emptyStateBox(message: "No PHP-FPM binaries detected. Install a PHP version below or via Homebrew, then click Rescan.")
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
                                    globalBadge
                                }
                            }

                            Text("Source: \(php.source)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Binary: \(php.phpBinary)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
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

                            Button("Copy Path") {
                                viewModel.copyToClipboard(php.phpBinary)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if !isGlobal {
                                Button("Set Default") {
                                    viewModel.setGlobalPHPVersion(php.version)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }

                            let runtimeItem = RuntimeManager.phpInstallationAsRuntime(php)
                            if let plan = RuntimeManager.uninstallPlan(for: runtimeItem, herdyBinDir: viewModel.herdyBinDir) {
                                uninstallButton(for: plan)
                            }
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    @ViewBuilder
    private var genericInstalledSection: some View {
        if installations.isEmpty {
            emptyStateBox(message: "No \(kind.displayName) binaries detected. Install a version below and click Rescan.")
        } else {
            ForEach(installations) { item in
                let isGlobal = activeInstallation?.id == item.id
                GroupBox {
                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("\(kind.displayName) \(item.version)")
                                    .font(.headline)
                                Text(item.fullVersion)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                if isGlobal {
                                    globalBadge
                                }
                            }

                            Text("Source: \(item.source)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Binary: \(item.binaryPath)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            if let extra = item.extraInfo, !extra.isEmpty {
                                Text(extra)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()

                        HStack(spacing: 8) {
                            Button("Copy Path") {
                                viewModel.copyToClipboard(item.binaryPath)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if !isGlobal {
                                Button("Set Default") {
                                    viewModel.setGlobalRuntimeVersion(item.fullVersion, for: kind)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }

                            if let plan = RuntimeManager.uninstallPlan(for: item, herdyBinDir: viewModel.herdyBinDir) {
                                uninstallButton(for: plan)
                            }
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    private var runtimeOutputSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Runtime Output")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !viewModel.isMutatingRuntime {
                        Button("Clear") {
                            viewModel.clearRuntimeInstallLogs()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(viewModel.runtimeInstallLogs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .frame(height: 130)
                .background(Color.black.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .padding(6)
        }
    }

    private func uninstallButton(for plan: RuntimeUninstallPlan) -> some View {
        let isUninstallingThis = viewModel.isUninstallingRuntime && viewModel.uninstallingInstallationID == plan.id
        return Button(role: .destructive) {
            uninstallCandidate = plan
        } label: {
            if isUninstallingThis {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Uninstalling...")
                }
            } else {
                Label("Uninstall", systemImage: "trash")
            }
        }
        .buttonStyle(.bordered)
        .tint(.red)
        .controlSize(.small)
        .disabled(viewModel.isMutatingRuntime)
    }

    private func uninstallConfirmationMessage(for plan: RuntimeUninstallPlan) -> String {
        var parts = ["Command: \(plan.commandPreview)"]
        if plan.installation.kind == .php && viewModel.activeFPMPools.contains(plan.installation.version) {
            parts.append("Active PHP-FPM pool for PHP \(plan.installation.version) will be stopped first.")
        }
        if plan.installation.kind == .php {
            let affected = matchingSites.filter { $0.phpVersion == plan.installation.version }
            if !affected.isEmpty {
                parts.append("Used by \(affected.count) site\(affected.count == 1 ? "" : "s").")
            }
        } else if installations.count <= 1 && !matchingSites.isEmpty {
            parts.append("This is the last installed \(kind.displayName) version and is used by \(matchingSites.count) site\(matchingSites.count == 1 ? "" : "s").")
        }
        return parts.joined(separator: "\n")
    }

    private func emptyStateBox(message: String) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                Text("No \(kind.displayName) Installations Detected")
                    .font(.headline)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var globalBadge: some View {
        Text("Global Default")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.18))
            .foregroundStyle(Color.accentColor)
            .clipShape(Capsule())
    }
}
