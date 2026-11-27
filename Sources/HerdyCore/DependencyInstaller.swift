import Foundation

public struct RequirementStatus: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let installed: Bool
    public let installedPath: String?
    public let brewFormula: String?
    public let isRequired: Bool

    public init(
        id: String,
        name: String,
        installed: Bool,
        installedPath: String? = nil,
        brewFormula: String? = nil,
        isRequired: Bool = true
    ) {
        self.id = id
        self.name = name
        self.installed = installed
        self.installedPath = installedPath
        self.brewFormula = brewFormula
        self.isRequired = isRequired
    }
}

public struct InstallPlan: Equatable, Sendable {
    public let missingFormulas: [String]
    public let skippedNames: [String]
    public let homebrewPath: String?

    public var isComplete: Bool {
        missingFormulas.isEmpty
    }

    public init(missingFormulas: [String], skippedNames: [String], homebrewPath: String?) {
        self.missingFormulas = missingFormulas
        self.skippedNames = skippedNames
        self.homebrewPath = homebrewPath
    }
}

public enum DependencyInstallerError: LocalizedError {
    case homebrewMissing
    case commandFailed(String, Int32)

    public var errorDescription: String? {
        switch self {
        case .homebrewMissing:
            return "Homebrew is required to auto-install dependencies. Install it from https://brew.sh"
        case .commandFailed(let cmd, let code):
            return "`\(cmd)` failed with exit status \(code)."
        }
    }
}

public enum DependencyInstaller {
    public static func findHomebrewBinary() -> String? {
        let fm = FileManager.default
        let candidates = [
            "/opt/homebrew/bin/brew",
            "/usr/local/bin/brew"
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = (String(dir) as NSString).appendingPathComponent("brew")
                if fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    public static func checkRequirements(
        config: HerdyConfig,
        caddyManager: CaddyManager,
        phpManager: PHPManager
    ) -> [RequirementStatus] {
        let brewPath = findHomebrewBinary()
        let caddyPath = caddyManager.findCaddyBinary(overridePath: config.caddyBinaryPath)
        let phps = phpManager.discoverInstallations()

        return [
            RequirementStatus(
                id: "homebrew",
                name: "Homebrew",
                installed: brewPath != nil,
                installedPath: brewPath,
                brewFormula: nil,
                isRequired: false
            ),
            RequirementStatus(
                id: "caddy",
                name: "Caddy",
                installed: caddyPath != nil,
                installedPath: caddyPath,
                brewFormula: "caddy",
                isRequired: true
            ),
            RequirementStatus(
                id: "php",
                name: "PHP (PHP-FPM)",
                installed: !phps.isEmpty,
                installedPath: phps.first?.phpBinary,
                brewFormula: "php",
                isRequired: false
            )
        ]
    }

    public static func buildInstallPlan(from statuses: [RequirementStatus]) -> InstallPlan {
        let brewPath = statuses.first(where: { $0.id == "homebrew" })?.installedPath ?? findHomebrewBinary()
        var missingFormulas: [String] = []
        var skippedNames: [String] = []

        for item in statuses {
            if item.installed {
                if item.brewFormula != nil {
                    skippedNames.append(item.name)
                }
            } else if let formula = item.brewFormula {
                missingFormulas.append(formula)
            }
        }

        return InstallPlan(
            missingFormulas: missingFormulas,
            skippedNames: skippedNames,
            homebrewPath: brewPath
        )
    }

    public static func installMissing(
        plan: InstallPlan,
        onOutput: ((String) -> Void)? = nil
    ) throws {
        if plan.missingFormulas.isEmpty {
            onOutput?("All requirements are already installed — nothing to install.")
            return
        }

        guard let brewPath = plan.homebrewPath else {
            throw DependencyInstallerError.homebrewMissing
        }

        for skipped in plan.skippedNames {
            onOutput?("[SKIP] \(skipped) is already installed.")
        }
        onOutput?("Running: \(brewPath) install \(plan.missingFormulas.joined(separator: " "))")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: brewPath)
        proc.arguments = ["install"] + plan.missingFormulas

        var env = ProcessInfo.processInfo.environment
        let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:\(basePath)"
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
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

        if proc.terminationStatus != 0 {
            throw DependencyInstallerError.commandFailed(
                "brew install \(plan.missingFormulas.joined(separator: " "))",
                proc.terminationStatus
            )
        }

        onOutput?("Installation completed successfully.")
    }

    public static func buildResolverShellCommand(tld: String, dnsPort: Int) -> String {
        let cleanTld = tld.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return "mkdir -p /etc/resolver && printf 'nameserver 127.0.0.1\\nport \(dnsPort)\\n' > /etc/resolver/\(cleanTld)"
    }

    public static func buildTrustCAShellCommand(paths: HerdyPaths, caddyPath: String) -> String {
        let dataDir = shellSingleQuote(paths.caddyDataDir.path)
        let configDir = shellSingleQuote(paths.caddyConfigDir.path)
        let caddyBin = shellSingleQuote(caddyPath)
        return "XDG_DATA_HOME=\(dataDir) XDG_CONFIG_HOME=\(configDir) \(caddyBin) trust"
    }

    public static func trustCaddyCA(
        paths: HerdyPaths,
        caddyPath: String,
        onOutput: ((String) -> Void)? = nil
    ) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: caddyPath)
        proc.arguments = ["trust"]

        var env = ProcessInfo.processInfo.environment
        env["XDG_DATA_HOME"] = paths.caddyDataDir.path
        env["XDG_CONFIG_HOME"] = paths.caddyConfigDir.path
        proc.environment = env

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        try proc.run()
        proc.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        if let text = String(data: data, encoding: .utf8), !text.isEmpty {
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                onOutput?(String(line))
            }
        }

        if proc.terminationStatus != 0 {
            throw DependencyInstallerError.commandFailed("caddy trust", proc.terminationStatus)
        }
    }

    @discardableResult
    public static func runWithAdminPrivileges(shellCommand: String) throws -> String {
        let escapedForAppleScript = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escapedForAppleScript)\" with administrator privileges"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()
        proc.waitUntilExit()

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let stdout = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stderr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if proc.terminationStatus != 0 {
            let msg = stderr.isEmpty ? "osascript exited with status \(proc.terminationStatus)" : stderr
            throw NSError(domain: "HerdyAdminExec", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: msg])
        }
        return stdout
    }

    private static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
