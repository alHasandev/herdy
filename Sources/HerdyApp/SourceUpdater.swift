import AppKit
import Combine
import Darwin
import Foundation
import HerdyCore
import Security

@MainActor
final class SourceUpdater: ObservableObject {
    enum Status {
        case idle
        case checking
        case current
        case available(ReleaseBuild)
        case installing(ReleaseBuild, String)
        case failed(String)
    }

    @Published private(set) var status: Status = .idle

    let installedBuildLabel: String
    let logURL: URL
    private let updatesDirectory: URL
    private let installedBuild: InstalledBuild
    private let repository: String
    private let targetAppURL: URL?

    init(logDirectory: URL, updatesDirectory: URL) {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
        targetAppURL = (app.lastPathComponent == "Herdy.app" && app.pathExtension == "app") ? app : nil

        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let buildString = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let buildNumber = buildString.flatMap(Int.init)
        let commit = (Bundle.main.object(forInfoDictionaryKey: "HerdySourceCommit") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        installedBuild = InstalledBuild(
            version: (version?.isEmpty == false ? version! : "0.0.0"),
            buildNumber: buildNumber,
            commit: commit
        )

        if let version, !version.isEmpty, let buildString, !buildString.isEmpty {
            installedBuildLabel = "\(version) (build \(buildString))"
        } else {
            installedBuildLabel = "Development build"
        }

        let rawRepo = (Bundle.main.object(forInfoDictionaryKey: "HerdyReleaseRepository") as? String)
            ?? ReleaseRepository.defaultSlug
        repository = ReleaseRepository.parse(rawRepo) ?? ReleaseRepository.defaultSlug

        self.updatesDirectory = updatesDirectory
        logURL = logDirectory.appendingPathComponent("herdy-update.log")
    }

    var canCheck: Bool {
        guard targetAppURL != nil else { return false }
        switch status {
        case .checking, .installing:
            return false
        default:
            return true
        }
    }

    var canInstall: Bool {
        if case .available = status { return true }
        return false
    }

    var message: String {
        switch status {
        case .idle:
            return targetAppURL == nil
                ? "App updates are available when running Herdy.app."
                : "Check GitHub Releases (\(repository)) for a newer build."
        case .checking:
            return "Checking GitHub Releases for updates…"
        case .current:
            return "Herdy is up to date."
        case .available(let release):
            let commitSuffix = release.commit.map { " · \($0.prefix(7))" } ?? ""
            return "Available: \(release.label)\(commitSuffix). Herdy will download, verify, stop services, and reopen."
        case .installing(_, let detail):
            return detail
        case .failed(let message):
            return message
        }
    }

    func check() {
        guard canCheck else { return }
        status = .checking
        let repo = repository
        let installed = installedBuild
        Task {
            do {
                let release = try await GitHubReleaseClient.fetchLatestRelease(repository: repo)
                guard ReleaseUpdateComparator.isArchitectureCompatible(installedArch: installed.arch, releaseArch: release.arch) else {
                    throw ReleaseUpdateError.incompatibleArchitecture(
                        expected: release.arch ?? "unknown",
                        actual: installed.arch
                    )
                }
                if ReleaseUpdateComparator.isUpdateAvailable(installed: installed, available: release) {
                    status = .available(release)
                } else {
                    status = .current
                }
            } catch {
                status = .failed(error.localizedDescription)
            }
        }
    }

    func install() {
        guard case .available(let release) = status else { return }
        guard let targetAppURL else {
            status = .failed("App updates are available when running Herdy.app.")
            return
        }

        let fm = FileManager.default
        let parentDir = targetAppURL.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: targetAppURL.path), fm.isWritableFile(atPath: parentDir.path) else {
            status = .failed("Herdy does not have write permission to update \(targetAppURL.path).")
            return
        }

        guard let bundledHelper = Bundle.main.resourceURL?.appendingPathComponent("apply-release-update.sh"),
              fm.isExecutableFile(atPath: bundledHelper.path) else {
            status = .failed("This Herdy bundle does not include the release update helper.")
            return
        }

        status = .installing(release, "Preparing update…")
        let logURL = logURL
        let updatesDir = updatesDirectory
        let currentPID = ProcessInfo.processInfo.processIdentifier

        Task { [weak self] in
            do {
                let exitCode = try await Self.performInstall(
                    release: release,
                    targetAppURL: targetAppURL,
                    bundledHelperURL: bundledHelper,
                    updatesDirectory: updatesDir,
                    logURL: logURL,
                    requesterPID: currentPID,
                    onStage: { detail in
                        Task { @MainActor in
                            self?.status = .installing(release, detail)
                        }
                    }
                )
                self?.status = exitCode == 0
                    ? .idle
                    : .failed("Update failed. See the update log and check again before retrying.")
            } catch {
                self?.status = .failed(error.localizedDescription)
            }
        }
    }

    private nonisolated static func performInstall(
        release: ReleaseBuild,
        targetAppURL: URL,
        bundledHelperURL: URL,
        updatesDirectory: URL,
        logURL: URL,
        requesterPID: Int32,
        onStage: @escaping @Sendable (String) -> Void
    ) async throws -> Int32 {
        let fm = FileManager.default
        try fm.createDirectory(at: updatesDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        try Data().write(to: logURL, options: .atomic)
        let logHandle = try FileHandle(forWritingTo: logURL)
        defer { try? logHandle.close() }

        func appendLog(_ line: String) {
            let entry = "[\(ISO8601DateFormatter().string(from: Date()))] \(line)\n"
            try? logHandle.write(contentsOf: Data(entry.utf8))
        }

        let lockDir = updatesDirectory.appendingPathComponent(".update.lock", isDirectory: true)
        if Darwin.mkdir(lockDir.path, 0o700) != 0 {
            let reason = String(cString: strerror(errno))
            let msg = "Could not acquire update lock at \(lockDir.path) (\(reason))."
            appendLog("ERROR: \(msg)")
            throw UpdateInstallError.message(msg)
        }

        let stagingDir = updatesDirectory.appendingPathComponent("staging-\(UUID().uuidString)", isDirectory: true)
        var handedOffToHelper = false
        defer {
            if !handedOffToHelper {
                try? fm.removeItem(at: stagingDir)
                try? fm.removeItem(at: lockDir)
            }
        }

        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let token = GitHubReleaseClient.resolveAuthToken()
            appendLog("Starting Herdy update to \(release.label) from \(release.downloadURL.absoluteString)")

            onStage("Downloading \(release.assetName)…")
            let dmgURL = stagingDir.appendingPathComponent(release.assetName, isDirectory: false)
            try await GitHubReleaseClient.downloadAsset(
                downloadURL: release.downloadURL,
                apiURL: release.downloadAPIURL,
                token: token,
                to: dmgURL
            )
            appendLog("Downloaded \(release.assetName)")

            onStage("Verifying SHA-256 checksum…")
            let expectedSHA: String
            if let sha = release.sha256 {
                expectedSHA = sha
            } else if let checksumURL = release.checksumURL {
                expectedSHA = try await GitHubReleaseClient.fetchChecksum(
                    from: checksumURL,
                    apiURL: release.checksumAPIURL,
                    expectedFilename: release.assetName,
                    token: token
                )
            } else {
                throw ReleaseUpdateError.missingChecksum
            }

            let actualSHA = try ReleaseChecksum.sha256Hex(ofFileAt: dmgURL)
            guard actualSHA.caseInsensitiveCompare(expectedSHA) == .orderedSame else {
                throw ReleaseUpdateError.checksumMismatch(expected: expectedSHA.lowercased(), actual: actualSHA)
            }
            appendLog("Verified SHA-256: \(actualSHA)")

            onStage("Extracting and verifying Herdy.app…")
            let stagedApp = stagingDir.appendingPathComponent("Herdy.app", isDirectory: true)
            try extractAndVerifyApp(
                dmgURL: dmgURL,
                stagingDir: stagingDir,
                stagedAppURL: stagedApp,
                release: release,
                appendLog: appendLog
            )

            let stagedHelper = stagingDir.appendingPathComponent("apply-release-update.sh", isDirectory: false)
            try fm.copyItem(at: bundledHelperURL, to: stagedHelper)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stagedHelper.path)

            onStage("Installing \(release.label) and reopening Herdy…")
            appendLog("Handing off atomic swap to \(stagedHelper.path)")

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [
                stagedHelper.path,
                targetAppURL.path,
                stagedApp.path,
                String(requesterPID),
                stagingDir.path,
                lockDir.path
            ]
            let restartRequest = Pipe()
            process.standardOutput = restartRequest
            process.standardError = logHandle
            process.standardInput = FileHandle.nullDevice

            try process.run()
            handedOffToHelper = true

            if restartRequest.fileHandleForReading.availableData == Data("ready\n".utf8) {
                await quitForUpdate()
            }
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            appendLog("ERROR: \(error.localizedDescription)")
            throw error
        }
    }

    private nonisolated static func extractAndVerifyApp(
        dmgURL: URL,
        stagingDir: URL,
        stagedAppURL: URL,
        release: ReleaseBuild,
        appendLog: (String) -> Void
    ) throws {
        let fm = FileManager.default
        let mountDir = stagingDir.appendingPathComponent("mnt", isDirectory: true)
        try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)

        let attach = try runProcess(
            executable: "/usr/bin/hdiutil",
            arguments: ["attach", "-nobrowse", "-readonly", "-mountpoint", mountDir.path, dmgURL.path]
        )
        guard attach.exitCode == 0 else {
            throw UpdateInstallError.message("Could not mount downloaded DMG: \(attach.output)")
        }
        defer {
            _ = try? runProcess(executable: "/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-force"])
        }

        let mountedApp = mountDir.appendingPathComponent("Herdy.app", isDirectory: true)
        guard fm.fileExists(atPath: mountedApp.path) else {
            throw ReleaseUpdateError.invalidReleaseData("Mounted DMG does not contain Herdy.app.")
        }

        let copyResult = try runProcess(
            executable: "/usr/bin/ditto",
            arguments: [mountedApp.path, stagedAppURL.path]
        )
        guard copyResult.exitCode == 0 else {
            throw UpdateInstallError.message("Could not extract Herdy.app from DMG: \(copyResult.output)")
        }

        _ = try? runProcess(
            executable: "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", stagedAppURL.path]
        )

        let codesignResult = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", stagedAppURL.path]
        )
        guard codesignResult.exitCode == 0 else {
            throw UpdateInstallError.message("Code signature verification failed: \(codesignResult.output)")
        }
        appendLog("Verified code signature on staged Herdy.app")

        let infoPlistURL = stagedAppURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        guard let info = NSDictionary(contentsOf: infoPlistURL) as? [String: Any] else {
            throw ReleaseUpdateError.invalidReleaseData("Staged Herdy.app is missing Info.plist.")
        }

        guard (info["CFBundleIdentifier"] as? String) == "dev.herdy.app" else {
            throw ReleaseUpdateError.invalidReleaseData("Staged bundle does not have CFBundleIdentifier dev.herdy.app.")
        }
        if let helper = CredentialHelper.bundled {
            guard (info["HerdyHelperSigner"] as? String) == helper.publicKey,
                  try helper.verify(stagedAppURL).helper == helper.verify(Bundle.main.bundleURL).helper else {
                throw UpdateInstallError.message("The update changes the trusted Keychain helper. Install the new version manually after verifying its source.")
            }
        }
        if Bundle.main.object(forInfoDictionaryKey: "HerdyUsesDataProtectionKeychain") as? Bool == true {
            // Keep access to the same private Keychain group across DMG updates.
            var current: SecStaticCode?
            var staged: SecStaticCode?
            var requirement: SecRequirement?
            let flags = SecCSFlags(rawValue: 0)
            guard info["HerdyUsesDataProtectionKeychain"] as? Bool == true,
                  SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, flags, &current) == errSecSuccess,
                  let current,
                  SecCodeCopyDesignatedRequirement(current, flags, &requirement) == errSecSuccess,
                  let requirement,
                  SecStaticCodeCreateWithPath(stagedAppURL as CFURL, flags, &staged) == errSecSuccess,
                  let staged,
                  SecStaticCodeCheckValidity(staged, flags, requirement) == errSecSuccess else {
                throw UpdateInstallError.message("This update cannot preserve Herdy's Keychain access. Install a signed build from the same team with Data Protection Keychain enabled.")
            }
        }
        guard (info["CFBundleShortVersionString"] as? String) == release.version else {
            throw ReleaseUpdateError.invalidReleaseData("Staged bundle version does not match \(release.version).")
        }
        if let expectedBuild = release.buildNumber {
            let actualBuild = (info["CFBundleVersion"] as? String).flatMap(Int.init)
            guard actualBuild == expectedBuild else {
                throw ReleaseUpdateError.invalidReleaseData("Staged bundle build does not match \(expectedBuild).")
            }
        }
        if let expectedCommit = release.commit {
            let actualCommit = (info["HerdySourceCommit"] as? String)?.lowercased()
            guard actualCommit == expectedCommit.lowercased() else {
                throw ReleaseUpdateError.invalidReleaseData("Staged bundle commit does not match \(expectedCommit).")
            }
        }
        appendLog("Verified staged bundle Info.plist metadata")
    }

    private nonisolated static func runProcess(
        executable: String,
        arguments: [String]
    ) throws -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, output)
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

    private enum UpdateInstallError: LocalizedError {
        case message(String)

        var errorDescription: String? {
            switch self {
            case .message(let value): return value
            }
        }
    }
}
