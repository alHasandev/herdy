import AppKit
import Combine
import Foundation

@MainActor
final class SourceUpdater: ObservableObject {
    struct Build: Sendable {
        let version: String
        let number: String
        let commit: String

        var label: String { "\(version) (build \(number))" }
    }

    enum Status {
        case idle, checking, current, available(Build), installing(Build), failed(String)
    }

    @Published private(set) var status: Status = .idle

    let installedBuildLabel: String
    let logURL: URL
    private let installedCommit: String?
    private let scriptURL: URL?

    init(logDirectory: URL) {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let dist = app.deletingLastPathComponent()
        let script = dist.deletingLastPathComponent().appendingPathComponent("scripts/quick-update.sh")
        scriptURL = app.lastPathComponent == "Herdy.app"
            && dist.lastPathComponent == "dist"
            && FileManager.default.isExecutableFile(atPath: script.path) ? script : nil
        installedCommit = (Bundle.main.object(forInfoDictionaryKey: "HerdySourceCommit") as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           let number = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            installedBuildLabel = "\(version) (build \(number))"
        } else {
            installedBuildLabel = "Development build"
        }
        logURL = logDirectory.appendingPathComponent("herdy-update.log")
    }

    var canCheck: Bool {
        guard scriptURL != nil else { return false }
        switch status {
        case .checking, .installing: return false
        default: return true
        }
    }

    var canInstall: Bool {
        if case .available = status { return true }
        return false
    }

    var message: String {
        switch status {
        case .idle:
            return scriptURL == nil
                ? "Source updates are available when running dist/Herdy.app from a Herdy checkout."
                : "Check the default branch on GitHub for a newer build."
        case .checking:
            return "Checking for updates…"
        case .current:
            return "Herdy is up to date."
        case .available(let build):
            return "Available: \(build.label) · \(build.commit.prefix(7)). Herdy will stop its services and reopen after the build."
        case .installing(let build):
            return "Building Herdy \(build.label). Herdy will reopen when it’s ready."
        case .failed(let message):
            return message
        }
    }

    func check() {
        guard canCheck, let scriptURL else { return }
        status = .checking
        Task {
            do {
                let build = try await Task.detached(priority: .utility) {
                    try Self.remoteBuild(using: scriptURL)
                }.value
                status = build.commit == installedCommit ? .current : .available(build)
            } catch {
                status = .failed(error.localizedDescription)
            }
        }
    }

    func install() {
        guard case .available(let build) = status, let scriptURL else { return }
        status = .installing(build)
        let logURL = logURL
        Task {
            do {
                let exitCode = try await Task.detached(priority: .utility) {
                    try Data().write(to: logURL, options: .atomic)
                    let log = try FileHandle(forWritingTo: logURL)
                    defer { try? log.close() }
                    let process = Self.updaterProcess(
                        scriptURL: scriptURL,
                        arguments: ["--install-from-app", build.commit, String(ProcessInfo.processInfo.processIdentifier)]
                    )
                    let restartRequest = Pipe()
                    process.standardOutput = restartRequest
                    // Keep output writable when the updater quits Herdy to replace the bundle.
                    process.standardError = log
                    try process.run()
                    if restartRequest.fileHandleForReading.availableData == Data("ready\n".utf8) {
                        await Self.quitForUpdate()
                    }
                    process.waitUntilExit()
                    return process.terminationStatus
                }.value
                status = exitCode == 0
                    ? .idle
                    : .failed("Update failed. See the update log and check again before retrying.")
            } catch {
                status = .failed(error.localizedDescription)
            }
        }
    }

    private static func quitForUpdate() {
        let app = NSApplication.shared
        for window in app.windows {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet, returnCode: .cancel)
            }
        }
        DispatchQueue.main.async {
            app.terminate(nil)
        }
    }

    private nonisolated static func remoteBuild(using scriptURL: URL) throws -> Build {
        let output = Pipe()
        let process = updaterProcess(scriptURL: scriptURL, arguments: ["--check-details"])
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        let fields = lines.last?.split(separator: "\t") ?? []
        if process.terminationStatus == 0,
           fields.count == 3,
           fields[0].range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
           let number = Int(fields[1]), number > 0,
           fields[2].range(of: "^([0-9a-f]{40}|[0-9a-f]{64})$", options: .regularExpression) != nil {
            return Build(version: String(fields[0]), number: String(number), commit: String(fields[2]))
        }
        let detail = process.terminationStatus == 0 ? nil : lines.last.map(String.init)
        throw CheckError(message: detail ?? "Git did not report a valid build version.")
    }

    private nonisolated static func updaterProcess(scriptURL: URL, arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = scriptURL
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        return process
    }

    private struct CheckError: LocalizedError {
        let message: String

        var errorDescription: String? { "Could not check for updates. \(message)" }
    }
}
