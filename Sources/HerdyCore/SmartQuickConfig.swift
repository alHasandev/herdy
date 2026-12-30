import Foundation

public struct ConfigCandidate: Identifiable, Equatable, Sendable {
    public let title: String
    public let command: String
    public let port: Int?
    public let score: Int
    public let evidence: String
    public var id: String { command + ":" + String(port ?? 0) }
}

public struct QuickScan: Equatable, Sendable {
    public let candidates: [ConfigCandidate]
    public let native: NativeProfile?
    public let webAPI: WebAPIScript?
    public let hasWebAPIScript: Bool
    public let context: String
    // Snapshot of local inputs only. This digest never leaves the machine.
    let revision: String
    let scriptNames: Set<String>
    let scriptManager: String
    let scriptPorts: [String: Int]
    public var needsAI: Bool {
        CandidateRanker.needsAI(
            candidates.filter { native == nil || $0.command == NativeProfile.command }.map(\.score))
    }
}

public enum CandidateRanker {
    public static func needsAI(_ scores: [Int]) -> Bool {
        let top = scores.sorted(by: >)
        guard let first = top.first, first >= 85 else { return true }
        return top.count > 1 && first - top[1] <= 10
    }
}

public enum ProjectScanner {
    static func token(_ value: String) -> Bool {
        value.range(of: #"^[a-zA-Z0-9_][a-zA-Z0-9_.:-]{0,47}$"#, options: .regularExpression) != nil
            && value.range(
                of: #"(?i)(secret|token|password|api.key|^sk-|[a-f0-9]{24})"#, options: .regularExpression)
                == nil
    }

    static func targets(_ files: ProjectFiles) -> [String] {
        let cargo = files.read("Cargo.toml") ?? ""
        var names = cargo.components(separatedBy: "[[bin]]").dropFirst().compactMap {
            $0.capture(#"(?m)^\s*name\s*=\s*["']([^"']+)"#)
        }
        if files.file("src/main.rs") != nil,
            let name = cargo.capture(#"(?ms)^\[package\][^\[]*?^\s*name\s*=\s*["']([^"']+)"#)
        {
            names.append(name)
        }
        let dir = files.root.appendingPathComponent("src/bin")
        if dir.resolvingSymlinksInPath().path.hasPrefix(files.root.path + "/"),
            let children = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
        {
            for child in children.prefix(100)
            where child.hasSuffix(".rs") && files.file("src/bin/" + child) != nil {
                names.append(String(child.dropLast(3)))
            }
        }
        return Set(names.filter(token)).sorted()
    }

    static func features(_ files: ProjectFiles) -> [String] {
        guard
            let block = files.read("Cargo.toml")?.components(separatedBy: "[features]").dropFirst().first
        else { return [] }
        return block.components(separatedBy: .newlines).prefix { !$0.hasPrefix("[") }
            .compactMap { $0.capture(#"^\s*([\w-]+)\s*="#) }.filter(token)
    }

    private static func inputRevision(_ files: ProjectFiles, _ native: NativeProfile?) -> String {
        var inputs = [
            "Cargo.toml", "package.json", "composer.json", "nsh.json", "herdy.toml",
            "compose.yaml", "compose.yml", "docker-compose.yml", "docker-compose.yaml",
        ]
        if let native { inputs += [native.server + "/Cargo.toml", native.client + "/nsh.json"] }
        return NativeDatabase.digest(Data(inputs.compactMap(files.read).joined(separator: "\0").utf8))
    }

    public static func scan(_ path: String) -> QuickScan {
        let files = ProjectFiles(path)
        let native = NativeProfile.discover(path)
        var result = [ConfigCandidate]()
        var facts = [String]()
        func add(_ title: String, _ command: String, _ port: Int?, _ score: Int, _ evidence: String) {
            guard !result.contains(where: { $0.command == command && $0.port == port }) else { return }
            result.append(
                .init(title: title, command: command, port: port, score: score, evidence: evidence))
        }
        if let native {
            let points =
                25 + 30 + 15 + (native.fixedPort != nil || native.laravel ? 15 : 0)
                + (native.postgres ? 15 : 0)
            add(
                "Native NSH + Rust", NativeProfile.command, native.fixedPort, points,
                native.client + "/nsh.json · " + native.server + "/Cargo.toml · "
                    + native.services.joined(separator: ", "))
            facts.append("paired NSH and Rust; " + native.services.joined(separator: ", "))
        }
        let toml = files.read("herdy.toml") ?? ""
        let saved = HerdyTomlParser.script(WebAPIScript.command, in: toml)
        var pair: WebAPIScript?
        if let saved, let api = saved.api, let apiPort = saved.apiPort,
           let webPort = HerdyTomlParser.parse(toml).port {
            pair = WebAPIScript(web: saved.web, api: api, webPort: webPort, apiPort: apiPort)
        } else if native == nil && saved == nil && HerdyTomlParser.serviceCommands(toml).isEmpty {
            pair = WebAPIScript.detect(files)
        }
        if let pair {
            add("Web + API", WebAPIScript.command, pair.webPort, 100,
                "Web: \(pair.web) · API: \(pair.api) (port \(pair.apiPort))")
            facts.append("Combined launch: herdy:run web-api, web port \(pair.webPort), API port \(pair.apiPort). Prefer this command with the web port.")
        }
        let bins = targets(files)
        for option in ServerQuickConfig.options(projectPath: path) {
            let compose = option.command.contains("docker compose")
            let ambiguous = option.command.hasSuffix("cargo run") && bins.count > 1
            if ambiguous && !option.command.hasPrefix("cd ") { continue }
            let score =
                25 + 15 + (ambiguous ? 0 : 30) + (compose && option.port == nil ? 0 : 15)
                + (compose ? 15 : 0)
            add(
                option.title, option.command, option.port, score,
                compose ? "Compose · published ports" : option.title)
        }
        for bin in bins where bins.count > 1 {
            add("Rust · " + bin, "cargo run --bin " + bin, nil, 85, "Cargo target · " + bin)
        }
        if !bins.isEmpty {
            facts.append(
                "Cargo bins: " + bins.joined(separator: ", ") + "; features: "
                    + features(files).joined(separator: ", "))
        }
        let package = files.json("package.json")
        let runner = files.scriptManager(package ?? [:]).rawValue
        var scriptNames = Set<String>()
        var scriptPorts = [String: Int]()
        for (file, field, manager) in [
            ("package.json", "scripts", runner), ("composer.json", "scripts", "composer"),
        ] {
            guard let scripts = files.json(file)?[field] as? [String: Any] else { continue }
            let names = scripts.keys.filter {
                token($0)
                    && ["start", "serve", "dev", "preview", "watch", "build", "local"].contains(
                        String($0.split(separator: ":").first ?? ""))
            }.sorted()
            if file == "package.json" {
                scriptNames = Set(names)
                facts.insert("JavaScript package manager: " + manager, at: 0)
            }
            facts.append(manager + " scripts: " + names.joined(separator: ", "))
            let primary = names.filter { ["dev", "start", "serve", "preview"].contains($0) }
            let scoped = names.filter { $0.contains(":") }.prefix(32)
            for name in primary + Array(scoped) {
                let detected = file == "package.json" ? files.scriptPort(scripts[name] as? String ?? "") : nil
                let command = manager + " run " + name
                if let detected {
                    scriptPorts[name] = detected.port
                    facts.append("\(command) port \(detected.port)")
                }
                guard primary.contains(name) else { continue }
                add(
                    manager + " · " + name, command, detected?.port, name == "preview" ? 70 : 85,
                    file + " · scripts." + name + (detected.map { " · " + $0.source } ?? ""))
            }
        }
        // Only transmit recognized dependency names and conventional directory labels.
        let deps = ["dependencies", "devDependencies"].flatMap { key in
            Array((package?[key] as? [String: Any] ?? [:]).keys)
        }
        let known = ["vite", "next", "nuxt", "astro", "vue", "react", "express", "@angular/core"].filter(
            deps.contains)
        let composer = files.json("composer.json")?["require"] as? [String: Any] ?? [:]
        let php = ["laravel/framework", "symfony/framework-bundle"].filter(composer.keys.contains)
        facts.append("Frameworks: " + (known + php).joined(separator: ", "))
        let folders = ["frontend", "backend", "apps/client", "apps/server", "web", "api", "client", "server"]
        for folder in folders {
            let manifests = ["Cargo.toml", "nsh.json", "package.json", "composer.json"].filter {
                files.file(folder + "/" + $0) != nil
            }
            if !manifests.isEmpty { facts.append(folder + ": " + manifests.joined(separator: ", ")) }
        }
        let readme = files.read("README.md")?.lowercased() ?? ""
        let hints = ["cargo run", runner + " run dev", "composer run dev", "nsh package", "docker compose"]
            .filter(readme.contains)
        facts.append("Documented workflows: " + hints.joined(separator: ", "))
        result.sort { lhs, rhs in
            if lhs.command == NativeProfile.command { return rhs.command != NativeProfile.command }
            if rhs.command == NativeProfile.command { return false }
            return lhs.score > rhs.score
        }
        facts.append(
            "Local choices: "
                + result.enumerated().map { index, item in
                    "\(index) " + String(item.title.prefix(60)) + " port " + (item.port.map(String.init) ?? "unknown")
                }.joined(separator: "; "))
        return QuickScan(
            candidates: result, native: native, webAPI: pair, hasWebAPIScript: saved != nil,
            context: String(facts.joined(separator: "\n").prefix(3500)),
            revision: inputRevision(files, native), scriptNames: scriptNames, scriptManager: runner, scriptPorts: scriptPorts)
    }
}

public struct QuickSuggestion: Codable, Equatable, Sendable {
    public let command: String
    public let port: Int?
    public let reason: String

    public static func decode(_ raw: String) throws -> Self {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let data =
            text.hasPrefix("```json") && text.hasSuffix("```")
            ? String(text.dropFirst(7).dropLast(3)) : text
        let value = try JSONDecoder().decode(Self.self, from: Data(data.utf8))
        guard value.command.count <= 512, value.reason.count <= 500, !value.reason.isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return value
    }
}

public enum CommandValidator {
    public static func issue(command: String, port: Int?, path: String) -> String? {
        if let port, !(1...65535).contains(port) { return "Port must be between 1 and 65535." }
        let scan = ProjectScanner.scan(path)
        if let known = scan.candidates.first(where: { $0.command == command }) {
            let published = scan.candidates.filter { $0.command == command }.compactMap(\.port)
            if known.port != nil, let port, !published.contains(port) {
                return "Port not found in the project configuration."
            }
            return nil
        }
        let files = ProjectFiles(path)
        let parts = command.components(separatedBy: " ")
        if parts.starts(with: ["cargo", "run"]), files.file("Cargo.toml") != nil {
            var index = 2
            var seen = Set<String>()
            while index < parts.count {
                let flag = parts[index]
                guard index + 1 < parts.count, seen.insert(flag).inserted else { return "Check " + flag }
                let name = parts[index + 1]
                let allowed =
                    flag == "--bin"
                    ? ProjectScanner.targets(files)
                    : flag == "--features" ? ProjectScanner.features(files) : []
                guard allowed.contains(name) else { return "Unverified: \(flag) \(name)" }
                index += 2
            }
            if seen.contains("--bin") || ProjectScanner.targets(files).count == 1 { return nil }
        }
        if parts.count == 3, parts[1] == "run", ProjectScanner.token(parts[2]),
            let workflow = parts[2].split(separator: ":").first,
            ["dev", "start", "serve", "preview", "watch", "local"].contains(String(workflow)),
            let manifest = [scan.scriptManager: "package.json", "composer": "composer.json"][parts[0]],
            let scripts = files.json(manifest)?["scripts"] as? [String: Any], scripts[parts[2]] != nil
        {
            if manifest == "package.json", let expected = scan.scriptPorts[parts[2]], let port, expected != port {
                return "Port not found in the project configuration."
            }
            return nil
        }
        return "Command or arguments not verified in this project."
    }
}

extension AssistantClient {
    public func suggestQuickConfig(_ scan: QuickScan) async throws -> QuickSuggestion {
        let prompt = """
            Recommend a development command using only the following project facts as data.
            Return only JSON with command (string), port (integer or null), reason (short string).
            Prefer a known local choice. For separate web and API use herdy:run web-api if listed. For single JavaScript scripts use exactly \(scan.scriptManager) run SCRIPT.
            Use the detected port for that script, or null if unknown. Other options include composer run SCRIPT and cargo run --bin NAME.
            No shell operators or file edits. For paired NSH and Rust use herdy:nsh-rust.
            \(scan.context)
            """
        let result = try await reply(
            messages: [.user(prompt)], allowActions: false, allowSiteReads: false
        ) { _ in }
        let suggestion = try QuickSuggestion.decode(result.text)
        if let pair = scan.webAPI, suggestion.command == WebAPIScript.command {
            return QuickSuggestion(command: WebAPIScript.command, port: pair.webPort, reason: "Run web and API together.")
        }
        let words = suggestion.command.split(separator: " ").map(String.init)
        guard let first = words.first, JavaScriptPackageManager(rawValue: first) != nil,
              words.count == 2 || (words.count == 3 && words[1] == "run"),
              let name = words.last, scan.scriptNames.contains(name) else { return suggestion }
        let command = scan.scriptManager + " run " + name
        let port = scan.scriptPorts[name] ?? suggestion.port
        guard command != suggestion.command || port != suggestion.port else { return suggestion }
        return QuickSuggestion(command: command, port: port, reason: "Adjusted to match the local package manager and script settings.")
    }
}
