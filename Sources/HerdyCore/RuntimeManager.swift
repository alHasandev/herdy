import Foundation

public final class RuntimeManager {
    public let paths: HerdyPaths
    public let phpManager: PHPManager
    public var onLog: ((LogEntry) -> Void)?

    public init(paths: HerdyPaths = HerdyPaths(), phpManager: PHPManager? = nil) {
        self.paths = paths
        self.phpManager = phpManager ?? PHPManager(paths: paths)
    }

    // MARK: - Discovery

    public func discoverAll(phpInstallations: [PHPInstallation]? = nil) -> [ManagedRuntimeKind: [RuntimeInstallation]] {
        var result: [ManagedRuntimeKind: [RuntimeInstallation]] = [:]
        result[.php] = phpInstallationsAsRuntimes(phpInstallations ?? phpManager.discoverInstallations())
        result[.node] = discoverNodeInstallations()
        result[.bun] = discoverBunInstallations()
        result[.python] = discoverPythonInstallations()
        return result
    }

    public func discoverInstallations(for kind: ManagedRuntimeKind) -> [RuntimeInstallation] {
        switch kind {
        case .php:
            return phpInstallationsAsRuntimes(phpManager.discoverInstallations())
        case .node:
            return discoverNodeInstallations()
        case .bun:
            return discoverBunInstallations()
        case .python:
            return discoverPythonInstallations()
        }
    }

    public func phpInstallationsAsRuntimes(_ phps: [PHPInstallation]) -> [RuntimeInstallation] {
        phps.map { php in
            let binDir = (php.phpBinary as NSString).deletingLastPathComponent
            return RuntimeInstallation(
                kind: .php,
                version: php.version,
                fullVersion: php.fullVersion,
                binaryPath: php.phpBinary,
                binDir: binDir,
                source: php.source,
                extraInfo: "FPM: \(php.phpFpmBinary)"
            )
        }
    }

    private func discoverNodeInstallations() -> [RuntimeInstallation] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var candidates: [(path: String, source: String)] = []

        for root in ["/opt/homebrew/opt", "/usr/local/opt"] {
            if let entries = try? fm.contentsOfDirectory(atPath: root) {
                for entry in entries.sorted() where entry == "node" || entry.hasPrefix("node@") {
                    let bin = (root as NSString).appendingPathComponent("\(entry)/bin/node")
                    let source = entry == "node" ? "Homebrew" : "Homebrew (\(entry))"
                    candidates.append((bin, source))
                }
            }
        }
        candidates.append(("/opt/homebrew/bin/node", "Homebrew"))
        candidates.append(("/usr/local/bin/node", "Homebrew"))

        let versionedDirs: [(dir: String, suffix: String, source: String)] = [
            ("\(home)/.nvm/versions/node", "bin/node", "nvm"),
            ("\(home)/.local/share/fnm/node-versions", "installation/bin/node", "fnm"),
            ("\(home)/Library/Application Support/fnm/node-versions", "installation/bin/node", "fnm"),
            ("\(home)/.volta/tools/image/node", "bin/node", "Volta"),
            ("\(home)/.local/share/mise/installs/node", "bin/node", "mise"),
            ("\(home)/.asdf/installs/nodejs", "bin/node", "asdf"),
            ("\(home)/Library/Application Support/Herd/config/nvm/versions/node", "bin/node", "Herd (nvm)")
        ]
        for group in versionedDirs {
            if let entries = try? fm.contentsOfDirectory(atPath: group.dir) {
                for entry in entries.sorted() where !entry.hasPrefix(".") {
                    let bin = ((group.dir as NSString).appendingPathComponent(entry) as NSString).appendingPathComponent(group.suffix)
                    candidates.append((bin, group.source))
                }
            }
        }

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let bin = (String(dir) as NSString).appendingPathComponent("node")
                candidates.append((bin, "PATH"))
            }
        }

        return collectInstallations(kind: .node, candidates: candidates) { path, source in
            guard let output = runVersionCommand(executable: path, arguments: ["--version"]),
                  let parsed = Self.parseNodeVersion(output) else {
                return nil
            }
            let binDir = (path as NSString).deletingLastPathComponent
            let tools = ["npm", "npx", "corepack"].filter {
                fm.isExecutableFile(atPath: (binDir as NSString).appendingPathComponent($0))
            }
            let extra = tools.isEmpty ? nil : "Tools: \(tools.joined(separator: ", "))"
            return RuntimeInstallation(
                kind: .node,
                version: parsed.version,
                fullVersion: parsed.fullVersion,
                binaryPath: path,
                binDir: binDir,
                source: source,
                extraInfo: extra
            )
        }
    }

    private func discoverBunInstallations() -> [RuntimeInstallation] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var candidates: [(path: String, source: String)] = [
            ("\(home)/.bun/bin/bun", "Bun (~/.bun)"),
            ("/opt/homebrew/opt/bun/bin/bun", "Homebrew"),
            ("/opt/homebrew/bin/bun", "Homebrew"),
            ("/usr/local/opt/bun/bin/bun", "Homebrew"),
            ("/usr/local/bin/bun", "Homebrew"),
            (paths.binDir.appendingPathComponent("bun").path, "Herdy Bin")
        ]

        let versionedDirs: [(dir: String, source: String)] = [
            ("\(home)/.local/share/mise/installs/bun", "mise"),
            ("\(home)/.asdf/installs/bun", "asdf")
        ]
        for group in versionedDirs {
            if let entries = try? fm.contentsOfDirectory(atPath: group.dir) {
                for entry in entries.sorted() where !entry.hasPrefix(".") {
                    let bin = (group.dir as NSString).appendingPathComponent("\(entry)/bin/bun")
                    candidates.append((bin, group.source))
                }
            }
        }

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let bin = (String(dir) as NSString).appendingPathComponent("bun")
                candidates.append((bin, "PATH"))
            }
        }

        return collectInstallations(kind: .bun, candidates: candidates) { path, source in
            guard let output = runVersionCommand(executable: path, arguments: ["--version"]),
                  let parsed = Self.parseBunVersion(output) else {
                return nil
            }
            let binDir = (path as NSString).deletingLastPathComponent
            let hasBunx = fm.isExecutableFile(atPath: (binDir as NSString).appendingPathComponent("bunx"))
            return RuntimeInstallation(
                kind: .bun,
                version: parsed.version,
                fullVersion: parsed.fullVersion,
                binaryPath: path,
                binDir: binDir,
                source: source,
                extraInfo: hasBunx ? "Tools: bunx" : nil
            )
        }
    }

    private func discoverPythonInstallations() -> [RuntimeInstallation] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var candidates: [(path: String, source: String)] = []

        for root in ["/opt/homebrew/opt", "/usr/local/opt"] {
            if let entries = try? fm.contentsOfDirectory(atPath: root) {
                for entry in entries.sorted() where entry == "python" || entry.hasPrefix("python@") {
                    let bin = (root as NSString).appendingPathComponent("\(entry)/bin/python3")
                    let source = entry == "python" ? "Homebrew" : "Homebrew (\(entry))"
                    candidates.append((bin, source))
                }
            }
        }
        candidates.append(("/opt/homebrew/bin/python3", "Homebrew"))
        candidates.append(("/usr/local/bin/python3", "Homebrew"))

        let pyenvRoot = "\(home)/.pyenv/versions"
        if let entries = try? fm.contentsOfDirectory(atPath: pyenvRoot) {
            for entry in entries.sorted() where !entry.hasPrefix(".") && entry != "envs" {
                let bin = (pyenvRoot as NSString).appendingPathComponent("\(entry)/bin/python3")
                candidates.append((bin, "pyenv"))
            }
        }

        let versionedDirs: [(dir: String, source: String)] = [
            ("\(home)/.local/share/uv/python", "uv"),
            ("\(home)/.local/share/mise/installs/python", "mise"),
            ("\(home)/.asdf/installs/python", "asdf"),
            ("/Library/Frameworks/Python.framework/Versions", "Python.org Framework")
        ]
        for group in versionedDirs {
            if let entries = try? fm.contentsOfDirectory(atPath: group.dir) {
                for entry in entries.sorted() where !entry.hasPrefix(".") && entry != "Current" {
                    let bin = (group.dir as NSString).appendingPathComponent("\(entry)/bin/python3")
                    candidates.append((bin, group.source))
                }
            }
        }

        // Probe Xcode Command Line Tools directly rather than /usr/bin/python3 to avoid macOS CLT GUI prompt.
        candidates.append(("/Library/Developer/CommandLineTools/usr/bin/python3", "Xcode Command Line Tools"))

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let bin = (String(dir) as NSString).appendingPathComponent("python3")
                if bin == "/usr/bin/python3" { continue }
                candidates.append((bin, "PATH"))
            }
        }

        let uvAvailable = fm.isExecutableFile(atPath: "/opt/homebrew/bin/uv") ||
            fm.isExecutableFile(atPath: "\(home)/.local/bin/uv")

        return collectInstallations(kind: .python, candidates: candidates) { path, source in
            guard let output = runVersionCommand(executable: path, arguments: ["--version"]),
                  let parsed = Self.parsePythonVersion(output) else {
                return nil
            }
            let binDir = (path as NSString).deletingLastPathComponent
            var tools: [String] = []
            if fm.isExecutableFile(atPath: (binDir as NSString).appendingPathComponent("pip3")) {
                tools.append("pip3")
            } else if fm.isExecutableFile(atPath: (binDir as NSString).appendingPathComponent("pip")) {
                tools.append("pip")
            }
            if uvAvailable {
                tools.append("uv")
            }
            let extra = tools.isEmpty ? nil : "Tools: \(tools.joined(separator: ", "))"
            return RuntimeInstallation(
                kind: .python,
                version: parsed.version,
                fullVersion: parsed.fullVersion,
                binaryPath: path,
                binDir: binDir,
                source: source,
                extraInfo: extra
            )
        }
    }

    private func collectInstallations(
        kind: ManagedRuntimeKind,
        candidates: [(path: String, source: String)],
        build: (String, String) -> RuntimeInstallation?
    ) -> [RuntimeInstallation] {
        let fm = FileManager.default
        var seenResolvedPaths = Set<String>()
        var found: [RuntimeInstallation] = []

        for candidate in candidates {
            guard fm.isExecutableFile(atPath: candidate.path) else { continue }
            let resolved = URL(fileURLWithPath: candidate.path).resolvingSymlinksInPath().path
            if kind == .python && resolved == "/usr/bin/python3" {
                continue
            }
            guard seenResolvedPaths.insert(resolved).inserted else { continue }
            if let installation = build(candidate.path, candidate.source) {
                found.append(installation)
            }
        }

        return found.sorted { lhs, rhs in
            let cmp = Self.compareVersions(lhs.fullVersion, rhs.fullVersion)
            if cmp != 0 { return cmp > 0 }
            return lhs.source < rhs.source
        }
    }

    private func runVersionCommand(executable: String, arguments: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let outText = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !outText.isEmpty { return outText }
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return errText.isEmpty ? nil : errText
        } catch {
            return nil
        }
    }

    // MARK: - Version Parsing & Comparison

    public static func parseNodeVersion(_ output: String) -> (version: String, fullVersion: String)? {
        var trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard let line = trimmed.split(whereSeparator: { $0.isNewline }).first.map(String.init),
              !line.isEmpty else {
            return nil
        }
        let parts = line.split(separator: ".")
        guard let first = parts.first,
              let majorDigits = leadingDigits(of: first),
              !majorDigits.isEmpty else {
            return nil
        }
        return (majorDigits, line)
    }

    public static func parseBunVersion(_ output: String) -> (version: String, fullVersion: String)? {
        var trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard let line = trimmed.split(whereSeparator: { $0.isNewline }).first.map(String.init),
              !line.isEmpty else {
            return nil
        }
        let parts = line.split(separator: ".")
        guard parts.count >= 2,
              let major = leadingDigits(of: parts[0]),
              let minor = leadingDigits(of: parts[1]),
              !major.isEmpty, !minor.isEmpty else {
            return nil
        }
        return ("\(major).\(minor)", line)
    }

    public static func parsePythonVersion(_ output: String) -> (version: String, fullVersion: String)? {
        var trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("python ") {
            trimmed = String(trimmed.dropFirst("python ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let line = trimmed.split(whereSeparator: { $0.isNewline || $0.isWhitespace }).first.map(String.init),
              !line.isEmpty else {
            return nil
        }
        let parts = line.split(separator: ".")
        guard parts.count >= 2,
              let major = leadingDigits(of: parts[0]),
              let minor = leadingDigits(of: parts[1]),
              !major.isEmpty, !minor.isEmpty else {
            return nil
        }
        return ("\(major).\(minor)", line)
    }

    private static func leadingDigits(of slice: Substring) -> String? {
        let digits = slice.prefix { $0.isNumber }
        return digits.isEmpty ? nil : String(digits)
    }

    public static func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        let l = lhs.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        let r = rhs.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        let count = max(l.count, r.count)
        for i in 0..<count {
            let lv = i < l.count ? l[i] : 0
            let rv = i < r.count ? r[i] : 0
            if lv != rv {
                return lv < rv ? -1 : 1
            }
        }
        return 0
    }

    // MARK: - Recipes & Selection

    public static func installRecipes(for kind: ManagedRuntimeKind) -> [RuntimeInstallRecipe] {
        switch kind {
        case .php:
            return [
                RuntimeInstallRecipe(
                    id: "php",
                    kind: .php,
                    label: "PHP (Latest)",
                    matchVersion: nil,
                    method: .homebrew(formula: "php", tap: nil),
                    commandPreview: "brew install php"
                ),
                RuntimeInstallRecipe(
                    id: "php@8.4",
                    kind: .php,
                    label: "PHP 8.4",
                    matchVersion: "8.4",
                    method: .homebrew(formula: "php@8.4", tap: nil),
                    commandPreview: "brew install php@8.4"
                ),
                RuntimeInstallRecipe(
                    id: "php@8.3",
                    kind: .php,
                    label: "PHP 8.3",
                    matchVersion: "8.3",
                    method: .homebrew(formula: "php@8.3", tap: nil),
                    commandPreview: "brew install php@8.3"
                ),
                RuntimeInstallRecipe(
                    id: "php@8.2",
                    kind: .php,
                    label: "PHP 8.2",
                    matchVersion: "8.2",
                    method: .homebrew(formula: "php@8.2", tap: nil),
                    commandPreview: "brew install php@8.2"
                ),
                RuntimeInstallRecipe(
                    id: "php@8.1",
                    kind: .php,
                    label: "PHP 8.1",
                    matchVersion: "8.1",
                    method: .homebrew(formula: "php@8.1", tap: nil),
                    commandPreview: "brew install php@8.1"
                )
            ]

        case .node:
            return [
                RuntimeInstallRecipe(
                    id: "node",
                    kind: .node,
                    label: "Node.js (Latest)",
                    matchVersion: nil,
                    method: .homebrew(formula: "node", tap: nil),
                    commandPreview: "brew install node"
                ),
                RuntimeInstallRecipe(
                    id: "node@22",
                    kind: .node,
                    label: "Node.js 22 LTS",
                    matchVersion: "22",
                    method: .homebrew(formula: "node@22", tap: nil),
                    commandPreview: "brew install node@22"
                ),
                RuntimeInstallRecipe(
                    id: "node@20",
                    kind: .node,
                    label: "Node.js 20 LTS",
                    matchVersion: "20",
                    method: .homebrew(formula: "node@20", tap: nil),
                    commandPreview: "brew install node@20"
                ),
                RuntimeInstallRecipe(
                    id: "node@18",
                    kind: .node,
                    label: "Node.js 18",
                    matchVersion: "18",
                    method: .homebrew(formula: "node@18", tap: nil),
                    commandPreview: "brew install node@18"
                )
            ]

        case .bun:
            return [
                RuntimeInstallRecipe(
                    id: "bun-homebrew",
                    kind: .bun,
                    label: "Bun Latest (Homebrew)",
                    matchVersion: nil,
                    method: .homebrew(formula: "oven-sh/bun/bun", tap: "oven-sh/bun"),
                    commandPreview: "brew install oven-sh/bun/bun"
                ),
                RuntimeInstallRecipe(
                    id: "bun-official",
                    kind: .bun,
                    label: "Bun Latest (Official Installer)",
                    matchVersion: nil,
                    method: .shellScript(command: "curl -fsSL https://bun.sh/install | bash"),
                    commandPreview: "curl -fsSL https://bun.sh/install | bash"
                )
            ]

        case .python:
            return [
                RuntimeInstallRecipe(
                    id: "python@3.13",
                    kind: .python,
                    label: "Python 3.13",
                    matchVersion: "3.13",
                    method: .homebrew(formula: "python@3.13", tap: nil),
                    commandPreview: "brew install python@3.13"
                ),
                RuntimeInstallRecipe(
                    id: "python@3.12",
                    kind: .python,
                    label: "Python 3.12",
                    matchVersion: "3.12",
                    method: .homebrew(formula: "python@3.12", tap: nil),
                    commandPreview: "brew install python@3.12"
                ),
                RuntimeInstallRecipe(
                    id: "python@3.11",
                    kind: .python,
                    label: "Python 3.11",
                    matchVersion: "3.11",
                    method: .homebrew(formula: "python@3.11", tap: nil),
                    commandPreview: "brew install python@3.11"
                ),
                RuntimeInstallRecipe(
                    id: "python@3.10",
                    kind: .python,
                    label: "Python 3.10",
                    matchVersion: "3.10",
                    method: .homebrew(formula: "python@3.10", tap: nil),
                    commandPreview: "brew install python@3.10"
                )
            ]
        }
    }

    public static func isRecipeInstalled(
        _ recipe: RuntimeInstallRecipe,
        installations: [RuntimeInstallation]
    ) -> Bool {
        if let target = recipe.matchVersion {
            return installations.contains(where: { $0.version == target })
        }
        switch recipe.id {
        case "bun-homebrew":
            return installations.contains(where: { $0.source.localizedCaseInsensitiveContains("Homebrew") })
        case "bun-official":
            return installations.contains(where: { $0.source.localizedCaseInsensitiveContains("~/.bun") })
        default:
            return installations.contains(where: { $0.source == "Homebrew" })
        }
    }

    public static func resolvePreferredInstallation(
        for kind: ManagedRuntimeKind,
        config: HerdyConfig,
        installations: [RuntimeInstallation]
    ) -> RuntimeInstallation? {
        guard !installations.isEmpty else { return nil }
        if let requested = config.globalRuntimeVersion(for: kind), !requested.isEmpty {
            if let exact = installations.first(where: { $0.fullVersion == requested }) {
                return exact
            }
            if let short = installations.first(where: { $0.version == requested }) {
                return short
            }
        }
        return installations.first
    }

    // MARK: - Installation

    public func install(recipe: RuntimeInstallRecipe, onOutput: ((String) -> Void)? = nil) throws {
        let logOutput: (String) -> Void = { [weak self] line in
            self?.onLog?(LogEntry(source: "runtime-\(recipe.kind.rawValue)", stream: .system, message: line))
            onOutput?(line)
        }

        switch recipe.method {
        case .homebrew(let formula, let tap):
            guard let brew = DependencyInstaller.findHomebrewBinary() else {
                throw DependencyInstallerError.homebrewMissing
            }
            if let tap {
                logOutput("Ensuring Homebrew tap \(tap)...")
                _ = try? runStreaming(executable: brew, arguments: ["tap", tap], onOutput: logOutput)
            }
            logOutput("Installing \(recipe.label) via Homebrew (`brew install \(formula)`)...")
            let code = try runStreaming(
                executable: brew,
                arguments: ["install", formula],
                extraEnv: ["HOMEBREW_NO_AUTO_UPDATE": "1"],
                onOutput: logOutput
            )
            if code != 0 {
                throw DependencyInstallerError.commandFailed("brew install \(formula)", code)
            }
            logOutput("\(recipe.label) installed successfully.")

        case .shellScript(let command):
            logOutput("Running installer: \(command)")
            let code = try runStreaming(
                executable: "/bin/zsh",
                arguments: ["-lc", command],
                onOutput: logOutput
            )
            if code != 0 {
                throw DependencyInstallerError.commandFailed(command, code)
            }
            logOutput("\(recipe.label) installed successfully.")
        }
    }

    private func runStreaming(
        executable: String,
        arguments: [String],
        extraEnv: [String: String] = [:],
        onOutput: ((String) -> Void)?
    ) throws -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:\(home)/.bun/bin:\(home)/.local/bin:/usr/local/bin:\(basePath)"
        for (k, v) in extraEnv { env[k] = v }
        proc.environment = env

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else {
                handle.readabilityHandler = nil
                return
            }
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                onOutput?(String(line))
            }
        }
        try proc.run()
        proc.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        return proc.terminationStatus
    }
}
