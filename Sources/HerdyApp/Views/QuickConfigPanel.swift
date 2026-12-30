import HerdyCore
import SwiftUI

struct QuickConfigPanel: View {
    @ObservedObject var model: AppViewModel
    let site: DetectedSite
    let previewVite: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var scan: QuickScan?
    @State private var currentIssue: String?
    @State private var checked: Draft?
    @State private var original: DetectedSite?
    private struct Draft: Equatable {
        let selected: String
        let command: String
        let port: String
    }
    private var draft: Draft { Draft(selected: selected, command: command, port: port) }
    @State private var saveScript = false
    @State private var scriptName = "dev"
    @State private var command = ""
    @State private var port = ""
    @State private var api = ""
    @State private var selected = ""
    @State private var suggestion: QuickSuggestion?
    @State private var suggestionIssue: String?
    private enum AIRequest: Equatable {
        case automatic
        case manual(UUID)
    }
    @State private var request: AIRequest?
    private var asking: Bool { request != nil }
    @State private var unavailable = false
    @State private var message = ""
    @State private var working = false
    @State private var missing = [RequirementStatus]()
    @State private var revision: String?
    @State private var confirm: Action?
    private enum Action: String, Identifiable {
        case install = "Install Missing Dependencies"
        case transfer = "Import private database"
        case approve = "Approve schema migration"
        var id: String { rawValue }
    }

    private var paths: HerdyPaths { model.herdyPaths }
    private var pair: WebAPIScript? {
        command == WebAPIScript.command ? scan?.webAPI : nil
    }
    private var canSaveScript: Bool { !command.hasPrefix("herdy:") && selected != "ai" }
    private var issue: String? {
        if saveScript && canSaveScript && scriptName.range(of: #"^[A-Za-z0-9_-]{1,48}$"#, options: .regularExpression) == nil {
            return "Use 1–48 letters, digits, underscores or hyphens for the script name."
        }
        if let pair, Int(port) != pair.webPort {
            return "This launcher requires web port \(pair.webPort)."
        }
        if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Choose or enter a command."
        }
        for field in [port, api] where !field.isEmpty {
            guard let n = Int(field), (1...65535).contains(n) else {
                return "Ports must be between 1 and 65535."
            }
        }
        if pair == nil, let n = Int(api), n == Int(port) { return "Web and API ports must differ." }
        if command == NativeProfile.command, let fixed = scan?.native?.fixedPort,
            Int(port) != fixed, !(site.https && site.env["LOCAL_PILOT_PORT"] == port)
        {
            return "The local origin requires port \(fixed)."
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Quick Config").font(.title2.bold())
                    Text(site.domain).foregroundStyle(.secondary)
                }
                Spacer()
                if asking { ProgressView().controlSize(.small) }
                Button {
                    guard !asking else { return }
                    request = .manual(UUID())
                } label: {
                    Label(unavailable ? "Retry AI" : "Ask AI", systemImage: "sparkles")
                }.disabled(asking || scan == nil)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let scan {
                        Text("Local recommendations").font(.headline)
                        if scan.candidates.isEmpty {
                            Text("No match. Enter a command below.").foregroundStyle(.secondary)
                        }
                        ForEach(scan.candidates) { item in
                            choice(item.title, item.command, item.port, item.evidence, item.id, item.score)
                        }
                        if site.runtime.category == .javascript {
                            Button("Preview Vite script changes…") {
                                dismiss()
                                previewVite()
                            }
                        }
                        if unavailable {
                            Label(
                                "AI unavailable. Local options and manual editing are ready.",
                                systemImage: "info.circle"
                            ).foregroundStyle(.secondary)
                        }
                        if let suggestion {
                            choice(
                                "AI suggestion", suggestion.command, suggestion.port, suggestion.reason, "ai", nil)
                            if let invalid = suggestionIssue {
                                Text(invalid).foregroundStyle(.orange)
                            }
                        }
                        if let native = scan.native, command == NativeProfile.command {
                            services(native)
                        }
                    } else {
                        ProgressView("Checking manifests…")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
            }
            Divider()
            Text("Command").font(.headline)
            TextField("Enter a command", text: $command).font(.body.monospaced())
            HStack {
                Text("Port")
                TextField("Automatic", text: $port).frame(width: 115)
                if let pair {
                    Text("API port " + String(pair.apiPort))
                } else if site.apiPort != nil {
                    Text("API port")
                    TextField("Automatic", text: $api).frame(width: 115)
                }
                Spacer()
                if selected == "ai" { Button("Use manual editor") { selectManual() } }
            }
            if canSaveScript {
                HStack {
                    Toggle("Save as script in herdy.toml", isOn: $saveScript)
                    if saveScript {
                        Text("herdy:run").font(.callout.monospaced())
                        TextField("Name", text: $scriptName).frame(width: 120)
                    }
                    Spacer()
                }
            }
            if pair != nil, scan?.hasWebAPIScript == false {
                Text("Apply writes the web and API commands, web port and launch command to herdy.toml. Check the project's API proxy and allowed origins.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let warning = issue ?? validation {
                Text(warning).foregroundStyle(.orange).textSelection(.enabled)
            } else if selected == "ai" {
                Label("Verified against local project files", systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            }
            if !message.isEmpty { Text(message).textSelection(.enabled) }
            HStack {
                Text("Saved changes take effect on the next start.").font(.caption).foregroundStyle(
                    .secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply() }.keyboardShortcut(.defaultAction)
                    .disabled(working || scan == nil || issue != nil || validation != nil)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(22).frame(width: 590, height: 640)
        .task(id: site.path) {
            let path = site.path
            original = site
            let value = await Task.detached { ProjectScanner.scan(path) }.value
            guard !Task.isCancelled else { return }
            scan = value
            api = site.apiPort.map(String.init) ?? ""
            if site.hasCustomCommand, let existing = site.command, command.isEmpty {
                let match = value.candidates.first { $0.command == existing }
                choose(match?.id ?? "", existing, match?.port ?? site.port)
            } else if let first = value.candidates.first, command.isEmpty {
                choose(first.id, first.command, first.port)
            }
            refresh()
            if value.needsAI && !asking { request = .automatic }
        }
        .task(id: draft) {
            let snapshot = draft
            guard requiresCheck else { return }
            let path = site.path
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let result = await Task.detached {
                CommandValidator.issue(command: snapshot.command, port: Int(snapshot.port), path: path)
            }.value
            guard !Task.isCancelled, snapshot == draft else { return }
            currentIssue = result
            checked = snapshot
        }
        .task(id: request) {
            guard let request, let scan else { return }
            defer {
                if self.request == request { self.request = nil }
            }
            do {
                let path = site.path
                let latest = await Task.detached { ProjectScanner.scan(path) }.value
                guard !Task.isCancelled, self.request == request else { return }
                guard latest == scan else {
                    message = "Project files changed. Reopen Quick Config to refresh."
                    return
                }
                let client: AssistantClient
                switch request {
                case .automatic:
                    guard let ready = try model.assistant.automaticQuickConfigClient() else { return }
                    client = ready
                case .manual:
                    client = try model.assistant.configuredClient()
                }
                let response = try await client.suggestQuickConfig(latest)
                let refreshed = await Task.detached { ProjectScanner.scan(path) }.value
                guard refreshed == latest else {
                    message = "Project files changed. Reopen Quick Config to refresh."
                    return
                }
                guard !Task.isCancelled, self.request == request else { return }
                let result = await Task.detached {
                    CommandValidator.issue(command: response.command, port: response.port, path: path)
                }.value
                guard !Task.isCancelled, self.request == request else { return }
                suggestionIssue = result
                suggestion = response
                unavailable = false
            } catch {
                guard !Task.isCancelled else { return }
                unavailable = true
            }
        }
        .alert(item: $confirm) { action in
            Alert(
                title: Text(action.rawValue), message: Text(details(action)),
                primaryButton: .default(Text("Continue")) { execute(action) }, secondaryButton: .cancel())
        }
    }

    private var requiresCheck: Bool { selected == "ai" || command == NativeProfile.command }
    private var validation: String? {
        guard requiresCheck else { return nil }
        return checked == draft ? currentIssue : "Checking local evidence…"
    }
    private func choice(
        _ title: String, _ cmd: String, _ number: Int?, _ reason: String, _ id: String, _ score: Int?
    ) -> some View {
        Button {
            choose(id, cmd, number)
        } label: {
            HStack(alignment: .top) {
                Image(systemName: selected == id ? "checkmark.circle.fill" : "circle").foregroundStyle(
                    Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).fontWeight(.semibold)
                    Text(cmd).font(.callout.monospaced()).lineLimit(3)
                    if let number { Text("Port \(String(number))").font(.caption.monospacedDigit()) }
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let score { Text("\(score)%").monospacedDigit().foregroundStyle(.secondary) }
            }.padding(10).background(
                .quaternary.opacity(selected == id ? 0.9 : 0.3), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
    }
    private func choose(_ id: String, _ cmd: String, _ number: Int?) {
        selected = id
        command = cmd
        let preferred =
            cmd == NativeProfile.command && site.https
            ? site.env["LOCAL_PILOT_PORT"].flatMap(Int.init) : nil
        port = (preferred ?? number ?? site.port).map(String.init) ?? ""
        message = ""
    }
    private func selectManual() { choose("", "", nil) }
    private func apply() {
        guard issue == nil, validation == nil else { return }
        guard let original, model.sites.contains(original), ProjectScanner.scan(site.path) == scan
        else {
            message = "Settings or project files changed. Reopen Quick Config before saving."
            return
        }
        if requiresCheck,
            let error = CommandValidator.issue(command: command, port: Int(port), path: site.path)
        {
            currentIssue = error
            return
        }
        if (pair != nil && scan?.hasWebAPIScript == false) || (saveScript && canSaveScript) {
            do {
                let file = try SiteConfigFile(projectPath: site.path)
                if let pair {
                    _ = try file.saveWebAPI(pair)
                } else {
                    _ = try file.saveScript(name: scriptName, command: command, port: Int(port))
                }
                // Let the TOML command and port take effect even if a local override was active.
                model.saveSiteCommand(site.id, command: nil, port: nil, apiPort: nil)
                if let error = model.lastError { message = error } else { dismiss() }
                return
            } catch {
                message = error.localizedDescription
                return
            }
        }
        model.saveSiteCommand(site.id, command: command, port: Int(port), apiPort: pair?.apiPort ?? Int(api))
        if let error = model.lastError { message = error } else { dismiss() }
    }
    private func refresh() {
        if let profile = scan?.native { missing = NativeStack.missing(profile, path: site.path) }
        revision = NativeDatabase.pending(paths, site.path)
    }

    @ViewBuilder private func services(_ native: NativeProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !missing.isEmpty {
                Text("Missing tools: " + missing.map(\.name).joined(separator: ", ")).font(.headline)
                if !plan.missingFormulas.isEmpty {
                    Text("brew install " + plan.missingFormulas.joined(separator: " ")).font(
                        .caption.monospaced())
                    Button(Action.install.rawValue) { confirm = .install }
                }
                if missing.contains(where: { $0.brewFormula == nil }) {
                    Text("Install the NSH CLI manually in ~/.local/bin, then check again.")
                }
                Button("Check again") { refresh() }
            }
            if native.postgres && site.env["DATABASE_URL"] == nil {
                let folder = NativeDatabase.directory(paths, site.path)
                if FileManager.default.fileExists(
                    atPath: NativeDatabase.legacy(site.path).appendingPathComponent("data/PG_VERSION").path),
                    !FileManager.default.fileExists(atPath: folder.appendingPathComponent("database").path)
                {
                    Button(Action.transfer.rawValue) { confirm = .transfer }
                }
                if let revision {
                    Text("Schema files · review before migration").font(.headline)
                    Text(
                        NativeDatabase.schema(site.path, native).map(\.lastPathComponent).joined(
                            separator: ", ")
                    ).font(.caption)
                    Text("Backup: " + folder.appendingPathComponent(revision + ".dump").path).textSelection(
                        .enabled)
                    Button(Action.approve.rawValue) { confirm = .approve }
                }
            }
            if working { ProgressView() }
        }.disabled(working)
    }

    private var plan: InstallPlan { DependencyInstaller.buildInstallPlan(from: missing) }
    private func details(_ action: Action) -> String {
        switch action {
        case .install: return "brew install " + plan.missingFormulas.joined(separator: " ")
        case .transfer:
            return
                "Stop the old server first. Copy and verify data from \(NativeDatabase.legacy(site.path).path) into a separate database for \(site.domain). The original will be preserved."
        case .approve:
            return
                "Allow the reviewed schema changes for \(site.domain) on the next start? A backup has been created."
        }
    }
    private func execute(_ action: Action) {
        let path = site.path
        let paths = paths
        let plan = plan
        let revision = revision
        working = true
        Task {
            do {
                try await Task.detached {
                    switch action {
                    case .install: try DependencyInstaller.installMissing(plan: plan)
                    case .transfer: try NativeStack.importLegacy(paths, path: path)
                    case .approve:
                        if let revision { try NativeDatabase.approve(paths, path, revision: revision) }
                    }
                }.value
                message = action.rawValue + " completed."
            } catch { message = error.localizedDescription }
            refresh()
            working = false
        }
    }
}
