import Foundation

public struct Varlock: Sendable {
    public let executable: URL?
    public let schema: URL
    let secretsEnabled: Bool
    let environment: [String: String]
    private let supported: Bool

    public init(site: DetectedSite, extraPathDirs: [String] = []) {
        self.init(site: site, environment: ProcessSupervisor.launchEnvironment(site: site, extraPathDirs: extraPathDirs))
    }

    init(site: DetectedSite, environment: [String: String]) {
        secretsEnabled = site.varlockSecrets
        self.environment = environment
        supported = site.runtime.usesReverseProxy && site.nativeProfile == nil && !site.isLocalPilot
        let root = URL(fileURLWithPath: site.path, isDirectory: true)
        schema = root.appendingPathComponent(".env.schema")
        let paths = (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }
        let bins = [root.appendingPathComponent("node_modules/.bin")] + paths.map { URL(fileURLWithPath: String($0)) }
        executable = bins.map { $0.appendingPathComponent("varlock") }.first {
            FileManager.default.isExecutableFile(atPath: $0.path) && !$0.hasDirectoryPath
        }
    }

    public var hasSchema: Bool {
        (try? schema.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    public var issue: String? {
        guard supported else { return "Varlock requires a standard reverse-proxy dev server." }
        guard hasSchema else { return "Varlock requires .env.schema in the project root." }
        guard executable != nil else { return "Install Varlock in this project or on Herdy’s PATH." }
        return nil
    }

    public struct Report: Sendable {
        public let valid: Bool
        public let summary: String
        public let keys: [String]
        public let invalid: Set<String>
        public let sensitiveKeys: [String]
        let reasons: [String: VarlockDiagnosis.Reason]
    }

    public func validate() -> Report {
        func failure(_ reason: String) -> Report {
            Report(valid: false, summary: reason, keys: [], invalid: [], sensitiveKeys: [], reasons: [:])
        }
        guard issue == nil, let executable else { return failure(issue ?? "Varlock unavailable.") }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["load", "--agent", "--format", "json-full"]
        process.environment = environment
        process.currentDirectoryURL = schema.deletingLastPathComponent()
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { return failure("Could not launch Varlock.") }
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
        defer { timeout.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // Never retain values or raw error messages, which can include secrets.
        struct Output: Decodable {
            struct Item: Decodable { let isSensitive: Bool? }
            struct Errors: Decodable { let configItems: [String: String]? }
            let config: [String: Item]
            let errors: Errors?
        }
        guard let output = try? JSONDecoder().decode(Output.self, from: data) else {
            return failure("Validation failed. Check the schema and Varlock CLI version.")
        }
        let invalid = Set((output.errors?.configItems ?? [:]).keys)
        let valid = process.terminationStatus == 0 && invalid.isEmpty
        return Report(valid: valid, summary: valid ? "Validation passed" : "Validation failed",
                      keys: Set(output.config.keys).union(invalid).sorted(), invalid: invalid,
                      sensitiveKeys: output.config.compactMap { key, item in
                          item.isSensitive == true && Self.isSecretKey(key) ? key : nil
                      }.sorted(),
                      reasons: (output.errors?.configItems ?? [:]).mapValues(VarlockDiagnosis.Reason.classify))
    }
}

/// Collect only sanitized diagnostics from the initial Varlock stderr block.
/// A child server can also exit nonzero, so require Varlock's own failure footer.
final class VarlockStartupDiagnostics: @unchecked Sendable {
    private let lock = NSLock()
    private let finished = DispatchSemaphore(value: 0)
    private var pending = Data()
    private var active = false
    private var done = false
    private var current: String?
    private var reasons: [String: String] = [:]
    private var message: String?

    func receive(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        pending.append(data)
        while let end = pending.firstIndex(of: 10) {
            consume(String(decoding: pending[..<end], as: UTF8.self))
            pending.removeSubrange(...end)
            if done { break }
        }
        if data.isEmpty || pending.count > 16384 || reasons.count > 256 {
            if data.isEmpty && !done { consume(String(decoding: pending, as: UTF8.self)) }
            done = true
        }
        if done {
            pending.removeAll()
            finished.signal()
        }
    }

    func failure() -> String? {
        // Termination may arrive before the final pipe callback. A descendant
        // can keep stderr open, so never wait indefinitely for EOF.
        _ = finished.wait(timeout: .now() + .milliseconds(200))
        lock.lock()
        defer { lock.unlock() }
        return message
    }

    private func consume(_ line: String) {
        let text = line.replacingOccurrences(of: #"\x1B\[[0-9;]*m"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !active {
            active = text.contains("Configuration is currently invalid")
            done = !active
            return
        }
        if let footer = text.range(of: "[varlock] Invalid env vars:") {
            done = true
            let keys = text[footer.upperBound...].split(separator: ",").compactMap { part in
                part.split(whereSeparator: \.isWhitespace).first.map(String.init)
            }
            let details = keys.compactMap { key in reasons[key].map { "\(key) — \($0)" } }
            if !details.isEmpty { message = "Varlock validation failed\n" + details.joined(separator: "\n") }
            return
        }
        if let match = text.firstMatch(of: #/^(?:❓|🛑|❌)\s+([A-Za-z_][A-Za-z0-9_]*)\*?(?:\s|$)/#) {
            let name = String(match.1)
            current = name
            reasons[name] = "Invalid value"
        } else if let current, text.hasPrefix("- ") {
            // Never copy a value or arbitrary resolver output into the registry.
            let reason = VarlockDiagnosis.Reason.classify(text)
            if reason != .invalid { reasons[current] = reason.label }
        }
    }
}
