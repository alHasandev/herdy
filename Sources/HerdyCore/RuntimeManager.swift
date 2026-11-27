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

    public static func phpInstallationAsRuntime(_ php: PHPInstallation) -> RuntimeInstallation {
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

    public func phpInstallationsAsRuntimes(_ phps: [PHPInstallation]) -> [RuntimeInstallation] {
        phps.map(Self.phpInstallationAsRuntime)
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

    public static func matchingInstallation(
        for recipe: RuntimeInstallRecipe,
        installations: [RuntimeInstallation]
    ) -> RuntimeInstallation? {
        switch recipe.method {
        case .homebrew(let formula, _):
            let targetFormula: String
            if formula.contains("/") {
                targetFormula = String(formula.split(separator: "/").last ?? Substring(formula))
            } else {
                targetFormula = formula
            }
            let homebrewInstalls = installations.filter { isHomebrewSource($0.source) }
            if let exact = homebrewInstalls.first(where: { extractHomebrewFormula(for: $0) == targetFormula }) {
                return exact
            }
            if let targetVersion = recipe.matchVersion {
                return homebrewInstalls.first(where: { $0.version == targetVersion })
            }
            return nil

        case .shellScript:
            if recipe.id == "bun-official" {
                return installations.first(where: { $0.source == "Bun (~/.bun)" })
            }
            return nil
        }
    }

    private static func isHomebrewSource(_ source: String) -> Bool {
        source == "Homebrew" || source.hasPrefix("Homebrew (")
    }

    private static func isValidHomebrewFormula(_ formula: String) -> Bool {
        guard !formula.isEmpty, !formula.contains("..") else { return false }
        return formula.allSatisfy { ch in
            ch.isLetter || ch.isNumber || "@_./+-".contains(ch)
        }
    }

    private static func isSafeIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, !value.contains("..") else { return false }
        return value.allSatisfy { ch in
            ch.isLetter || ch.isNumber || "._+-".contains(ch)
        }
    }

    public static func extractHomebrewFormula(for installation: RuntimeInstallation) -> String? {
        guard isHomebrewSource(installation.source) else { return nil }

        if installation.source.hasPrefix("Homebrew ("), installation.source.hasSuffix(")") {
            let start = installation.source.index(installation.source.startIndex, offsetBy: "Homebrew (".count)
            let end = installation.source.index(before: installation.source.endIndex)
            let formula = String(installation.source[start..<end])
            if isValidHomebrewFormula(formula) {
                return formula
            }
        }

        let candidatePaths = [
            installation.binaryPath,
            URL(fileURLWithPath: installation.binaryPath).resolvingSymlinksInPath().path
        ]
        let prefixes = [
            "/opt/homebrew/opt/",
            "/usr/local/opt/",
            "/opt/homebrew/Cellar/",
            "/usr/local/Cellar/"
        ]
        for path in candidatePaths {
            for prefix in prefixes where path.hasPrefix(prefix) {
                let remainder = String(path.dropFirst(prefix.count))
                if let formula = remainder.split(separator: "/").first.map(String.init),
                   isValidHomebrewFormula(formula) {
                    return formula
                }
            }
        }

        let fallback: String
        switch installation.kind {
        case .php: fallback = "php"
        case .node: fallback = "node"
        case .bun: fallback = "bun"
        case .python: fallback = "python@\(installation.version)"
        }
        return isValidHomebrewFormula(fallback) ? fallback : nil
    }

    public static func uninstallPlan(
        for installation: RuntimeInstallation,
        homeDirectory: String = NSHomeDirectory(),
        herdyBinDir: String? = nil
    ) -> RuntimeUninstallPlan? {
        let cleanHome = (homeDirectory as NSString).standardizingPath

        if isHomebrewSource(installation.source) {
            guard let formula = extractHomebrewFormula(for: installation) else {
                return nil
            }
            return RuntimeUninstallPlan(
                installation: installation,
                label: "\(installation.kind.displayName) \(installation.fullVersion) (\(formula))",
                method: .homebrew(formula: formula),
                commandPreview: "brew uninstall \(formula)"
            )
        }

        if installation.kind == .bun && installation.source == "Bun (~/.bun)" {
            let bunDir = (cleanHome as NSString).appendingPathComponent(".bun")
            guard installation.binaryPath.hasPrefix(bunDir + "/") else { return nil }
            return RuntimeUninstallPlan(
                installation: installation,
                label: "Bun \(installation.fullVersion) (~/.bun)",
                method: .removeDirectory(path: bunDir),
                commandPreview: "rm -rf ~/.bun"
            )
        }

        if installation.source == "Herdy Bin" {
            let resolvedBinDir = ((herdyBinDir ?? HerdyPaths().binDir.path) as NSString).standardizingPath
            guard installation.binaryPath.hasPrefix(resolvedBinDir + "/") else { return nil }
            var paths = [installation.binaryPath]
            if installation.kind == .bun {
                let bunxPath = (installation.binDir as NSString).appendingPathComponent("bunx")
                paths.append(bunxPath)
            }
            return RuntimeUninstallPlan(
                installation: installation,
                label: "\(installation.kind.displayName) \(installation.fullVersion) (Herdy Bin)",
                method: .removeFiles(paths: paths),
                commandPreview: "rm -f \(installation.binaryPath)"
            )
        }

        switch installation.source {
        case "pyenv":
            let prefix = "\(cleanHome)/.pyenv/versions/"
            guard let entry = firstPathComponent(after: prefix, in: installation.binaryPath),
                  isSafeIdentifier(entry) else {
                return nil
            }
            return RuntimeUninstallPlan(
                installation: installation,
                label: "\(installation.kind.displayName) \(installation.fullVersion) (pyenv)",
                method: .command(executable: "pyenv", arguments: ["uninstall", "-f", entry]),
                commandPreview: "pyenv uninstall -f \(entry)"
            )

        case "uv":
            let prefix = "\(cleanHome)/.local/share/uv/python/"
            guard installation.binaryPath.hasPrefix(prefix),
                  isSafeIdentifier(installation.fullVersion) else {
                return nil
            }
            return RuntimeUninstallPlan(
                installation: installation,
                label: "Python \(installation.fullVersion) (uv)",
                method: .command(executable: "uv", arguments: ["python", "uninstall", installation.fullVersion]),
                commandPreview: "uv python uninstall \(installation.fullVersion)"
            )

        case "fnm":
            let marker = "/fnm/node-versions/"
            guard installation.binaryPath.hasPrefix(cleanHome + "/"),
                  let range = installation.binaryPath.range(of: marker) else {
                return nil
            }
            let remainder = String(installation.binaryPath[range.upperBound...])
            guard let entry = remainder.split(separator: "/").first.map(String.init),
                  isSafeIdentifier(entry) else {
                return nil
            }
            return RuntimeUninstallPlan(
                installation: installation,
                label: "Node.js \(installation.fullVersion) (fnm)",
                method: .command(executable: "fnm", arguments: ["uninstall", entry]),
                commandPreview: "fnm uninstall \(entry)"
            )

        case "mise":
            let prefix = "\(cleanHome)/.local/share/mise/installs/"
            guard let pair = twoPathComponents(after: prefix, in: installation.binaryPath),
                  isSafeIdentifier(pair.first),
                  isSafeIdentifier(pair.second) else {
                return nil
            }
            let spec = "\(pair.first)@\(pair.second)"
            return RuntimeUninstallPlan(
                installation: installation,
                label: "\(installation.kind.displayName) \(installation.fullVersion) (mise)",
                method: .command(executable: "mise", arguments: ["uninstall", spec]),
                commandPreview: "mise uninstall \(spec)"
            )

        case "asdf":
            let prefix = "\(cleanHome)/.asdf/installs/"
            guard let pair = twoPathComponents(after: prefix, in: installation.binaryPath),
                  isSafeIdentifier(pair.first),
                  isSafeIdentifier(pair.second) else {
                return nil
            }
            return RuntimeUninstallPlan(
                installation: installation,
                label: "\(installation.kind.displayName) \(installation.fullVersion) (asdf)",
                method: .command(executable: "asdf", arguments: ["uninstall", pair.first, pair.second]),
                commandPreview: "asdf uninstall \(pair.first) \(pair.second)"
            )

        case "nvm":
            let prefix = "\(cleanHome)/.nvm/versions/node/"
            guard let entry = firstPathComponent(after: prefix, in: installation.binaryPath),
                  isSafeIdentifier(entry) else {
                return nil
            }
            let script = "export NVM_DIR=\"$HOME/.nvm\"; [ -s \"$NVM_DIR/nvm.sh\" ] && . \"$NVM_DIR/nvm.sh\" && nvm deactivate >/dev/null 2>&1 || true; nvm uninstall \(entry)"
            return RuntimeUninstallPlan(
                installation: installation,
                label: "Node.js \(installation.fullVersion) (nvm)",
                method: .shellScript(command: script),
                commandPreview: "nvm uninstall \(entry)"
            )

        default:
            return nil
        }
    }

    private static func firstPathComponent(after prefix: String, in path: String) -> String? {
        guard path.hasPrefix(prefix) else { return nil }
        let remainder = path.dropFirst(prefix.count)
        return remainder.split(separator: "/").first.map(String.init)
    }

    private static func twoPathComponents(after prefix: String, in path: String) -> (first: String, second: String)? {
        guard path.hasPrefix(prefix) else { return nil }
        let parts = path.dropFirst(prefix.count).split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        return (parts[0], parts[1])
    }

    public static func shouldClearGlobalVersion(
        configured: String?,
        removed: RuntimeInstallation,
        remaining: [RuntimeInstallation]
    ) -> Bool {
        guard let configured, !configured.isEmpty else { return false }
        guard configured == removed.version || configured == removed.fullVersion else {
            return false
        }
        return !remaining.contains(where: { $0.version == configured || $0.fullVersion == configured })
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

    // MARK: - Installation & Uninstallation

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

    public func uninstall(plan: RuntimeUninstallPlan, onOutput: ((String) -> Void)? = nil) throws {
        let logOutput: (String) -> Void = { [weak self] line in
            self?.onLog?(LogEntry(source: "runtime-\(plan.installation.kind.rawValue)", stream: .system, message: line))
            onOutput?(line)
        }

        if plan.installation.kind == .php && phpManager.isPoolRunning(version: plan.installation.version) {
            logOutput("Stopping active PHP-FPM \(plan.installation.version) pool before uninstalling...")
            phpManager.stopPool(version: plan.installation.version)
        }

        let fm = FileManager.default
        let realHome = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path

        switch plan.method {
        case .homebrew(let formula):
            guard let brew = DependencyInstaller.findHomebrewBinary() else {
                throw DependencyInstallerError.homebrewMissing
            }
            logOutput("Uninstalling \(plan.label) via Homebrew (`brew uninstall \(formula)`)...")
            let code = try runStreaming(
                executable: brew,
                arguments: ["uninstall", formula],
                extraEnv: ["HOMEBREW_NO_AUTO_UPDATE": "1"],
                onOutput: logOutput
            )
            if code != 0 {
                throw DependencyInstallerError.commandFailed("brew uninstall \(formula)", code)
            }

        case .removeDirectory(let path):
            let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
            guard path.hasPrefix("/"),
                  standardized != "/",
                  standardized != realHome,
                  URL(fileURLWithPath: standardized).lastPathComponent == ".bun" else {
                throw RuntimeManagerError.unsafeRemovalPath(path)
            }
            logOutput("Removing directory \(standardized)...")
            if fm.fileExists(atPath: standardized) {
                try fm.removeItem(atPath: standardized)
            }

        case .removeFiles(let filePaths):
            let allowedBinDir = paths.binDir.standardizedFileURL.path
            let standardizedPaths = try filePaths.map { filePath -> String in
                let standardized = URL(fileURLWithPath: filePath).standardizedFileURL.path
                guard filePath.hasPrefix("/"),
                      standardized != "/",
                      standardized != realHome,
                      standardized.hasPrefix(allowedBinDir + "/") else {
                    throw RuntimeManagerError.unsafeRemovalPath(filePath)
                }
                return standardized
            }
            for filePath in standardizedPaths {
                logOutput("Removing \(filePath)...")
                if fm.fileExists(atPath: filePath) {
                    try fm.removeItem(atPath: filePath)
                }
            }

        case .command(let executable, let arguments):
            guard let toolPath = findToolBinary(executable) else {
                throw RuntimeManagerError.toolMissing(executable)
            }
            let cmdDesc = ([executable] + arguments).joined(separator: " ")
            logOutput("Running uninstaller (`\(cmdDesc)`)...")
            let code = try runStreaming(
                executable: toolPath,
                arguments: arguments,
                onOutput: logOutput
            )
            if code != 0 {
                throw DependencyInstallerError.commandFailed(cmdDesc, code)
            }

        case .shellScript(let command):
            logOutput("Running uninstaller: \(plan.commandPreview)")
            let code = try runStreaming(
                executable: "/bin/zsh",
                arguments: ["-lc", command],
                onOutput: logOutput
            )
            if code != 0 {
                throw DependencyInstallerError.commandFailed(plan.commandPreview, code)
            }
        }

        logOutput("\(plan.label) uninstalled successfully.")
    }

    private func findToolBinary(_ name: String) -> String? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "\(home)/.local/bin/\(name)",
            "\(home)/.pyenv/shims/\(name)",
            "\(home)/.pyenv/bin/\(name)",
            "\(home)/.asdf/shims/\(name)",
            "\(home)/.asdf/bin/\(name)",
            "\(home)/.local/share/mise/shims/\(name)",
            paths.binDir.appendingPathComponent(name).path
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append((String(dir) as NSString).appendingPathComponent(name))
            }
        }
        for candidate in candidates where fm.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return nil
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
