import HerdyCore
import SwiftUI

struct SiteConfigView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: AppViewModel
    let site: DetectedSite

    @State private var file: SiteConfigFile?
    @State private var draft = SiteOverride()
    @State private var webPort = ""
    @State private var apiPort = ""
    @State private var detectedAPIPort: Int?
    @State private var logPaths = ""
    @State private var variables: [Variable] = []
    @State private var status: String?
    @State private var error: String?

    private struct Variable: Identifiable {
        let id = UUID()
        var name: String
        var value: String
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Config Site — \(site.name)")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(file?.url.path ?? "\(site.path)/herdy.toml")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            Divider()
            Form {
                routing
                healthCheck
                process
                logs
                environment
                localOverrides
            }
            .formStyle(.grouped)
            .disabled(file == nil)
            Divider()
            footer
        }
        .frame(minWidth: 560, minHeight: 470)
        .onAppear { if file == nil { load() } }
    }

    private var routing: some View {
        Section("Routing & Security") {
            TextField("Domain", text: optional($draft.domain), prompt: Text(site.domain))
            boolPicker("HTTPS", value: $draft.https)
            TextField(
                "Document Root", text: optional($draft.documentRoot),
                prompt: Text(site.documentRoot)
            )
            TextField("PHP Version", text: optional($draft.phpVersion), prompt: Text(site.phpVersion ?? "Automatic"))
        }
    }

    private var healthCheck: some View {
        Section("Health Check") {
            TextField("Route", text: Binding(
                get: { draft.healthRoute ?? "/up" },
                set: { draft.healthRoute = $0 }
            ))
            .font(.body.monospaced())
            Text("By default, Herdy checks /up, then / if /up returns 404 or 410. Clear the field to disable checks. HTTP 2xx is healthy.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var process: some View {
        Section("Process") {
            Picker("Package Manager", selection: $draft.packageManager) {
                Text("Automatic").tag(JavaScriptPackageManager?.none)
                Text("npm").tag(JavaScriptPackageManager?.some(.npm))
                Text("pnpm").tag(JavaScriptPackageManager?.some(.pnpm))
                Text("Yarn").tag(JavaScriptPackageManager?.some(.yarn))
                Text("Bun").tag(JavaScriptPackageManager?.some(.bun))
            }
            .pickerStyle(.menu)
            Text("Used for package.json scripts and automatic server commands. Custom commands stay unchanged.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Command", text: optional($draft.command), prompt: Text("Automatic"))
                .font(.body.monospaced())
            TextField("Web Port", text: $webPort, prompt: Text(site.port.map(String.init) ?? "Automatic"))
                .monospacedDigit()
            if detectedAPIPort != nil {
                TextField("API Port", text: $apiPort)
                    .monospacedDigit()
                    .help("Updates APP_PORT and API_BASE_URL in this file.")
            }
            boolPicker("Auto-start", value: $draft.autoStart)
        }
    }

    private var logs: some View {
        Section("Logs") {
            TextField("Log Files", text: $logPaths, prompt: Text("One path per line"), axis: .vertical)
                .lineLimit(1...5)
                .font(.body.monospaced())
        }
    }

    private var environment: some View {
        Section("Environment Variables") {
            ForEach($variables) { $variable in
                HStack {
                    TextField("Name", text: $variable.name)
                        .accessibilityLabel("Variable name")
                        .frame(minWidth: 110, idealWidth: 160, maxWidth: 200)
                    TextField("Value", text: $variable.value)
                        .accessibilityLabel("Variable value")
                    Button(role: .destructive) {
                        let id = variable.id
                        variables.removeAll { $0.id == id }
                    } label: {
                        Label("Remove Variable", systemImage: "minus.circle")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                }
                .font(.body.monospaced())
            }
            Button {
                variables.append(Variable(name: "", value: ""))
            } label: {
                Label("Add Variable", systemImage: "plus")
            }
        }
    }

    @ViewBuilder private var localOverrides: some View {
        if let override = viewModel.config.siteOverrides[site.id], !override.isEmpty {
            Section("Effective Values from Local Overrides") {
                if override.healthRoute != nil { LabeledContent("Health Route", value: site.healthRoute ?? "/up") }
                if override.domain != nil { LabeledContent("Domain", value: site.domain) }
                if override.https != nil { LabeledContent("HTTPS", value: site.https ? "On" : "Off") }
                if override.documentRoot != nil { LabeledContent("Document Root", value: site.documentRoot) }
                if override.phpVersion != nil, let version = site.phpVersion {
                    LabeledContent("PHP Version", value: version)
                }
                if override.command != nil, let command = site.command { LabeledContent("Command", value: command) }
                if override.port != nil, let port = site.port { LabeledContent("Web Port", value: String(port)) }
                if override.apiPort != nil, let port = site.apiPort { LabeledContent("API Port", value: String(port)) }
                if override.autoStart != nil { LabeledContent("Auto-start", value: site.autoStart ? "On" : "Off") }
                if override.logFiles != nil { LabeledContent("Log Files", value: site.logFiles.joined(separator: ", ")) }
                if let keys = override.env?.keys.sorted() {
                    DisclosureGroup("Overridden Environment Variables") {
                        ForEach(keys, id: \.self) { key in
                            LabeledContent(key, value: site.env[key] ?? "")
                        }
                    }
                }
            }
            .textSelection(.enabled)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("site-config-error")
            } else if let status {
                Text(status)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("site-config-status")
            }
            HStack {
                Button("Reload File") { load() }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(file == nil)
            }
        }
        .padding()
    }

    private func optional(_ value: Binding<String?>) -> Binding<String> {
        Binding(get: { value.wrappedValue ?? "" }, set: { value.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    private func boolPicker(_ label: String, value: Binding<Bool?>) -> some View {
        Picker(label, selection: value) {
            Text("Use Default").tag(nil as Bool?)
            Text("On").tag(Optional(true))
            Text("Off").tag(Optional(false))
        }
    }

    private func load() {
        status = nil
        error = nil
        do {
            populate(try SiteConfigFile(projectPath: site.path))
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func populate(_ loaded: SiteConfigFile) {
        file = loaded
        draft = loaded.settings
        webPort = draft.port.map(String.init) ?? ""
        logPaths = draft.logFiles?.joined(separator: "\n") ?? ""
        variables = (draft.env ?? [:]).sorted(by: { $0.key < $1.key }).map {
            Variable(name: $0.key, value: $0.value)
        }
        detectedAPIPort = apiEndpoint(in: loaded, settings: draft)?.port
        apiPort = detectedAPIPort.map(String.init) ?? ""
    }

    private func apiEndpoint(in file: SiteConfigFile, settings: SiteOverride) -> URLComponents? {
        guard let port = settings.port ?? site.port else { return nil }
        return file.apiEndpoint(
            command: settings.command ?? site.command, webPort: port, environment: settings.env ?? [:]
        )
    }

    private func editedSettings(in file: SiteConfigFile) throws -> SiteOverride {
        var updated = draft
        if updated.domain != file.settings.domain, let domain = updated.domain,
           domain.range(of: #"^[\p{L}\p{N}_-]+(?:\.[\p{L}\p{N}_-]+)*\.?$"#, options: .regularExpression) == nil {
            throw InputError.message("Enter a domain name without a scheme, path, or port.")
        }
        let port = webPort.trimmingCharacters(in: .whitespaces)
        if port != (file.settings.port.map(String.init) ?? "") {
            updated.port = port.isEmpty ? nil : try validPort(port, label: "web")
        }
        if logPaths != (file.settings.logFiles?.joined(separator: "\n") ?? "") {
            let paths = logPaths.split(whereSeparator: \.isNewline).map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
            updated.logFiles = paths.isEmpty ? nil : paths
        }
        var env: [String: String] = [:]
        for variable in variables {
            if variable.name.isEmpty && variable.value.isEmpty { continue }
            guard !variable.name.isEmpty, env[variable.name] == nil else {
                throw InputError.message("Give each environment variable a unique name.")
            }
            env[variable.name] = variable.value
        }
        updated.env = env.isEmpty ? nil : env

        let api = apiPort.trimmingCharacters(in: .whitespaces)
        let apiWasEdited = detectedAPIPort.map(String.init).map { api != $0 } ?? false
        var endpoint = apiEndpoint(in: file, settings: updated)
        if apiWasEdited {
            let port = try validPort(api, label: "API")
            guard endpoint != nil else {
                throw InputError.message("API Port requires a matching local APP_PORT and API_BASE_URL.")
            }
            endpoint?.port = port
            updated.env = env
            updated.env?["APP_PORT"] = String(port)
            updated.env?["API_BASE_URL"] = endpoint?.string
        }
        let effectiveWebPort = viewModel.config.siteOverrides[site.id]?.port ?? updated.port ?? site.port
        if let port = endpoint?.port,
           updated.port == port || effectiveWebPort == port,
           apiWasEdited || updated.port != file.settings.port || updated.env != file.settings.env {
            throw InputError.message("Web and API ports must be different.")
        }
        return updated
    }

    private func save() {
        guard let file else { return }
        status = nil
        error = nil
        do {
            let updated = try editedSettings(in: file)
            guard updated != file.settings else {
                status = "No changes to save."
                return
            }
            let saved = try file.save(updated)
            populate(saved)
        } catch {
            self.error = error.localizedDescription
            return
        }
        do {
            try viewModel.reloadSiteConfiguration()
            status = site.runtime.usesReverseProxy && viewModel.siteStates[site.id]?.isRunning == true
                ? "Saved herdy.toml. Restart the site to apply process changes."
                : "Saved herdy.toml."
        } catch {
            self.error = "Saved herdy.toml. Herdy could not reload routing. \(error.localizedDescription)"
        }
    }

    private func validPort(_ value: String, label: String) throws -> Int {
        guard let port = Int(value), (1...65535).contains(port) else {
            throw InputError.message("Enter a \(label) port between 1 and 65535.")
        }
        return port
    }

    private enum InputError: LocalizedError {
        case message(String)

        var errorDescription: String? {
            switch self {
            case let .message(text): return text
            }
        }
    }
}
