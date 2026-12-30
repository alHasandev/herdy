import Foundation

public struct Varlock: Sendable {
    public let executable: URL?
    public let schema: URL
    private let environment: [String: String]
    private let supported: Bool

    public init(site: DetectedSite, extraPathDirs: [String] = []) {
        self.init(site: site, environment: ProcessSupervisor.launchEnvironment(site: site, extraPathDirs: extraPathDirs))
    }

    init(site: DetectedSite, environment: [String: String]) {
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
    }

    public func validate() -> Report {
        func failure(_ reason: String) -> Report {
            Report(valid: false, summary: reason, keys: [], invalid: [])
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
            struct Item: Decodable {}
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
                      keys: Set(output.config.keys).union(invalid).sorted(), invalid: invalid)
    }
}
