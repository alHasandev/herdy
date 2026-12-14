import CryptoKit
import Foundation

public enum ReleaseRepository {
    public static let defaultSlug = "alHasandev/herdy"

    public static func parse(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var candidate = trimmed
        let prefixes = [
            "https://github.com/",
            "http://github.com/",
            "ssh://git@github.com/",
            "git@github.com:"
        ]
        for prefix in prefixes where candidate.hasPrefix(prefix) {
            candidate = String(candidate.dropFirst(prefix.count))
            break
        }

        while candidate.hasSuffix("/") {
            candidate.removeLast()
        }
        if candidate.hasSuffix(".git") {
            candidate = String(candidate.dropLast(4))
        }
        while candidate.hasSuffix("/") {
            candidate.removeLast()
        }

        let parts = candidate.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let owner = String(parts[0])
        let repo = String(parts[1])
        guard isValidSegment(owner), isValidSegment(repo) else { return nil }
        return "\(owner)/\(repo)"
    }

    private static func isValidSegment(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != ".." else { return false }
        return value.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil
    }
}

public struct InstalledBuild: Equatable, Sendable {
    public let version: String
    public let buildNumber: Int?
    public let commit: String?
    public let arch: String

    public static var currentArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    public init(
        version: String,
        buildNumber: Int? = nil,
        commit: String? = nil,
        arch: String = InstalledBuild.currentArchitecture
    ) {
        self.version = version
        self.buildNumber = buildNumber
        self.commit = commit?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.arch = arch
    }
}

public struct ReleaseBuild: Equatable, Sendable {
    public let version: String
    public let buildNumber: Int?
    public let commit: String?
    public let tagName: String
    public let arch: String?
    public let assetName: String
    public let downloadURL: URL
    public let downloadAPIURL: URL?
    public let checksumURL: URL?
    public let checksumAPIURL: URL?
    public let sha256: String?
    public let releasePageURL: URL?

    public init(
        version: String,
        buildNumber: Int?,
        commit: String?,
        tagName: String,
        arch: String?,
        assetName: String,
        downloadURL: URL,
        downloadAPIURL: URL? = nil,
        checksumURL: URL?,
        checksumAPIURL: URL? = nil,
        sha256: String?,
        releasePageURL: URL?
    ) {
        self.version = version
        self.buildNumber = buildNumber
        self.commit = commit
        self.tagName = tagName
        self.arch = arch
        self.assetName = assetName
        self.downloadURL = downloadURL
        self.downloadAPIURL = downloadAPIURL
        self.checksumURL = checksumURL
        self.checksumAPIURL = checksumAPIURL
        self.sha256 = sha256
        self.releasePageURL = releasePageURL
    }

    public var label: String {
        buildNumber.map { "\(version) (build \($0))" } ?? version
    }
}

public enum ReleaseUpdateError: LocalizedError, Equatable, Sendable {
    case invalidRepository(String)
    case noPublishedReleases(String)
    case rateLimited
    case requestTimedOut(String)
    case httpError(Int, String)
    case invalidReleaseData(String)
    case incompatibleArchitecture(expected: String, actual: String)
    case missingChecksum
    case checksumMismatch(expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case .invalidRepository(let value):
            return "Invalid GitHub repository identifier: \(value)"
        case .noPublishedReleases(let repo):
            return "No published GitHub Releases found for \(repo) (if this repository is private, run 'gh auth login')."
        case .rateLimited:
            return "GitHub API rate limit exceeded. Please try again later or sign in via 'gh auth login'."
        case .requestTimedOut(let host):
            return "The update check timed out while contacting \(host). Check your connection to GitHub and try again."
        case .httpError(let status, let message):
            return message.isEmpty ? "GitHub API returned HTTP \(status)." : "GitHub API error (\(status)): \(message)"
        case .invalidReleaseData(let reason):
            return "Invalid release metadata: \(reason)"
        case .incompatibleArchitecture(let expected, let actual):
            return "The latest release (\(expected)) is not compatible with this Mac (\(actual))."
        case .missingChecksum:
            return "The release does not provide a SHA-256 checksum for verification."
        case .checksumMismatch(let expected, let actual):
            return "SHA-256 verification failed (expected \(expected), got \(actual))."
        }
    }
}

public enum ReleaseUpdateComparator {
    public static func compareSemanticVersions(_ lhs: String, _ rhs: String) -> ComparisonResult? {
        guard let left = parseVersion(lhs), let right = parseVersion(rhs) else {
            return nil
        }
        for (l, r) in zip(left, right) {
            if l < r { return .orderedAscending }
            if l > r { return .orderedDescending }
        }
        return .orderedSame
    }

    public static func isUpdateAvailable(installed: InstalledBuild, available: ReleaseBuild) -> Bool {
        if let installedCommit = installed.commit?.lowercased(),
           let availableCommit = available.commit?.lowercased(),
           !installedCommit.isEmpty,
           installedCommit == availableCommit {
            return false
        }

        if let cmp = compareSemanticVersions(available.version, installed.version) {
            if cmp == .orderedDescending { return true }
            if cmp == .orderedAscending { return false }
        }

        if let installedBuild = installed.buildNumber, let availableBuild = available.buildNumber {
            if availableBuild > installedBuild { return true }
            if availableBuild < installedBuild { return false }
            if let installedCommit = installed.commit?.lowercased(),
               let availableCommit = available.commit?.lowercased(),
               !installedCommit.isEmpty, !availableCommit.isEmpty {
                return installedCommit != availableCommit
            }
            return false
        }

        if let installedCommit = installed.commit?.lowercased(),
           let availableCommit = available.commit?.lowercased(),
           !installedCommit.isEmpty, !availableCommit.isEmpty {
            return installedCommit != availableCommit
        }

        return false
    }

    public static func isArchitectureCompatible(installedArch: String, releaseArch: String?) -> Bool {
        guard let releaseArch = releaseArch?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !releaseArch.isEmpty else {
            return true
        }
        if releaseArch == "universal" {
            return true
        }
        return releaseArch == installedArch.lowercased()
    }

    private static func parseVersion(_ raw: String) -> [Int]? {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(3)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isNumber), let value = Int(part) else {
                return nil
            }
            nums.append(value)
        }
        return nums
    }
}

public enum ReleaseFeedParser {
    public struct Asset: Equatable, Sendable {
        public let name: String
        public let downloadURL: URL
        public let apiURL: URL?
        public let sha256Digest: String?

        public init(name: String, downloadURL: URL, apiURL: URL? = nil, sha256Digest: String? = nil) {
            self.name = name
            self.downloadURL = downloadURL
            self.apiURL = apiURL
            self.sha256Digest = sha256Digest
        }
    }

    public struct ParsedGitHubRelease: Equatable, Sendable {
        public let tagName: String
        public let htmlURL: URL?
        public let assets: [Asset]
        public let manifestAssetURL: URL?
        public let manifestAssetAPIURL: URL?

        public init(
            tagName: String,
            htmlURL: URL?,
            assets: [Asset],
            manifestAssetURL: URL?,
            manifestAssetAPIURL: URL? = nil
        ) {
            self.tagName = tagName
            self.htmlURL = htmlURL
            self.assets = assets
            self.manifestAssetURL = manifestAssetURL
            self.manifestAssetAPIURL = manifestAssetAPIURL
        }
    }

    private struct RawGitHubRelease: Decodable {
        let tagName: String
        let draft: Bool?
        let htmlURL: String?
        let assets: [RawAsset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft
            case htmlURL = "html_url"
            case assets
        }
    }

    private struct RawAsset: Decodable {
        let name: String
        let browserDownloadURL: String
        let url: String?
        let digest: String?

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case url
            case digest
        }
    }

    private struct RawManifest: Decodable {
        let version: String
        let build: FlexibleInt
        let commit: String?
        let arch: String?
        let asset: String
        let sha256: String?
    }

    private enum FlexibleInt: Decodable {
        case int(Int)
        case string(String)

        var intValue: Int? {
            switch self {
            case .int(let value):
                return value
            case .string(let raw):
                return Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let intVal = try? container.decode(Int.self) {
                self = .int(intVal)
            } else if let strVal = try? container.decode(String.self) {
                self = .string(strVal)
            } else {
                throw DecodingError.typeMismatch(
                    Int.self,
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected Int or String for build")
                )
            }
        }
    }

    public static func isAllowedDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        let allowedExactHosts = [
            "github.com",
            "api.github.com",
            "objects.githubusercontent.com",
            "release-assets.githubusercontent.com"
        ]
        if allowedExactHosts.contains(host) {
            return true
        }
        return host.hasSuffix(".githubusercontent.com")
    }

    public static func parseGitHubReleaseJSON(_ data: Data) throws -> ParsedGitHubRelease {
        let raw: RawGitHubRelease
        do {
            raw = try JSONDecoder().decode(RawGitHubRelease.self, from: data)
        } catch {
            throw ReleaseUpdateError.invalidReleaseData("Could not decode GitHub Release payload.")
        }

        if raw.draft == true {
            throw ReleaseUpdateError.invalidReleaseData("Latest release is marked as draft.")
        }

        let tagName = raw.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tagName.isEmpty else {
            throw ReleaseUpdateError.invalidReleaseData("Release tag_name is empty.")
        }

        let htmlURL = raw.htmlURL.flatMap(URL.init(string:)).flatMap { isAllowedDownloadURL($0) ? $0 : nil }

        var parsedAssets: [Asset] = []
        var manifestURL: URL?
        var manifestAPIURL: URL?

        for item in raw.assets {
            guard let downloadURL = URL(string: item.browserDownloadURL), isAllowedDownloadURL(downloadURL) else {
                throw ReleaseUpdateError.invalidReleaseData("Asset \(item.name) uses a disallowed URL.")
            }
            var apiURL: URL?
            if let rawAPI = item.url?.trimmingCharacters(in: .whitespacesAndNewlines), !rawAPI.isEmpty {
                guard let parsedAPI = URL(string: rawAPI), isAllowedDownloadURL(parsedAPI) else {
                    throw ReleaseUpdateError.invalidReleaseData("Asset \(item.name) uses a disallowed API URL.")
                }
                apiURL = parsedAPI
            }
            let digest = parseAPIDigest(item.digest)
            let asset = Asset(name: item.name, downloadURL: downloadURL, apiURL: apiURL, sha256Digest: digest)
            parsedAssets.append(asset)
            if item.name == "herdy-release.json" {
                manifestURL = downloadURL
                manifestAPIURL = apiURL
            }
        }

        return ParsedGitHubRelease(
            tagName: tagName,
            htmlURL: htmlURL,
            assets: parsedAssets,
            manifestAssetURL: manifestURL,
            manifestAssetAPIURL: manifestAPIURL
        )
    }

    private struct ValidatedManifest {
        let version: String
        let buildNumber: Int
        let commit: String?
        let arch: String?
        let asset: String
        let sha256: String?
    }

    private static func decodeValidatedManifest(_ data: Data) throws -> ValidatedManifest {
        let manifest: RawManifest
        do {
            manifest = try JSONDecoder().decode(RawManifest.self, from: data)
        } catch {
            throw ReleaseUpdateError.invalidReleaseData("Could not decode herdy-release.json.")
        }

        let version = manifest.version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else {
            throw ReleaseUpdateError.invalidReleaseData("Manifest version '\(version)' is not major.minor.patch.")
        }
        guard let buildNumber = manifest.build.intValue, buildNumber > 0 else {
            throw ReleaseUpdateError.invalidReleaseData("Manifest build number must be a positive integer.")
        }
        let commit = manifest.commit?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if let commit, commit.range(of: #"^([0-9a-fA-F]{40}|[0-9a-fA-F]{64})$"#, options: .regularExpression) == nil {
            throw ReleaseUpdateError.invalidReleaseData("Manifest commit hash is invalid.")
        }

        let asset = manifest.asset.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asset.isEmpty else {
            throw ReleaseUpdateError.invalidReleaseData("Manifest asset filename is empty.")
        }

        var resolvedSHA: String?
        if let manifestSHA = manifest.sha256?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
            guard manifestSHA.range(of: #"^[0-9a-fA-F]{64}$"#, options: .regularExpression) != nil else {
                throw ReleaseUpdateError.invalidReleaseData("Manifest SHA-256 value is invalid.")
            }
            resolvedSHA = manifestSHA.lowercased()
        }

        return ValidatedManifest(
            version: version,
            buildNumber: buildNumber,
            commit: commit?.lowercased(),
            arch: manifest.arch?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            asset: asset,
            sha256: resolvedSHA
        )
    }

    public static func resolveRelease(from release: ParsedGitHubRelease, manifestData: Data?) throws -> ReleaseBuild {
        if let manifestData {
            let manifest = try decodeValidatedManifest(manifestData)

            guard let matchedAsset = release.assets.first(where: { $0.name == manifest.asset }) else {
                throw ReleaseUpdateError.invalidReleaseData("Release asset '\(manifest.asset)' listed in manifest was not found.")
            }

            let resolvedSHA = manifest.sha256 ?? matchedAsset.sha256Digest
            let checksumAsset = release.assets.first(where: { $0.name == "\(matchedAsset.name).sha256" })

            return ReleaseBuild(
                version: manifest.version,
                buildNumber: manifest.buildNumber,
                commit: manifest.commit,
                tagName: release.tagName,
                arch: manifest.arch,
                assetName: matchedAsset.name,
                downloadURL: matchedAsset.downloadURL,
                downloadAPIURL: matchedAsset.apiURL,
                checksumURL: checksumAsset?.downloadURL,
                checksumAPIURL: checksumAsset?.apiURL,
                sha256: resolvedSHA,
                releasePageURL: release.htmlURL
            )
        }

        let (version, buildNumber) = try parseTagVersion(release.tagName)
        let preferredName = "Herdy-\(version).dmg"
        let dmgAsset = release.assets.first(where: { $0.name == preferredName })
            ?? release.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })

        guard let dmgAsset else {
            throw ReleaseUpdateError.invalidReleaseData("No .dmg asset found in release \(release.tagName).")
        }

        let checksumAsset = release.assets.first(where: { $0.name == "\(dmgAsset.name).sha256" })

        return ReleaseBuild(
            version: version,
            buildNumber: buildNumber,
            commit: nil,
            tagName: release.tagName,
            arch: nil,
            assetName: dmgAsset.name,
            downloadURL: dmgAsset.downloadURL,
            downloadAPIURL: dmgAsset.apiURL,
            checksumURL: checksumAsset?.downloadURL,
            checksumAPIURL: checksumAsset?.apiURL,
            sha256: dmgAsset.sha256Digest,
            releasePageURL: release.htmlURL
        )
    }

    public static func resolveRelease(
        fromManifestData manifestData: Data,
        repository: String,
        tagName: String? = nil
    ) throws -> ReleaseBuild {
        guard let slug = ReleaseRepository.parse(repository) else {
            throw ReleaseUpdateError.invalidRepository(repository)
        }

        let manifest = try decodeValidatedManifest(manifestData)
        guard manifest.asset != ".",
              manifest.asset != "..",
              manifest.asset.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil else {
            throw ReleaseUpdateError.invalidReleaseData("Manifest asset filename '\(manifest.asset)' is invalid.")
        }

        let trimmedTag = tagName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeTag: String?
        if let trimmedTag,
           !trimmedTag.isEmpty,
           trimmedTag != ".",
           trimmedTag != "..",
           trimmedTag.range(of: #"^[A-Za-z0-9._+-]+$"#, options: .regularExpression) != nil {
            safeTag = trimmedTag
        } else {
            safeTag = nil
        }

        let resolvedTag = safeTag ?? "v\(manifest.version)-build.\(manifest.buildNumber)"
        let baseURLString: String
        let pageURLString: String
        if let safeTag {
            baseURLString = "https://github.com/\(slug)/releases/download/\(safeTag)"
            pageURLString = "https://github.com/\(slug)/releases/tag/\(safeTag)"
        } else {
            baseURLString = "https://github.com/\(slug)/releases/latest/download"
            pageURLString = "https://github.com/\(slug)/releases/latest"
        }

        guard let downloadURL = URL(string: "\(baseURLString)/\(manifest.asset)"),
              let checksumURL = URL(string: "\(baseURLString)/\(manifest.asset).sha256"),
              let releasePageURL = URL(string: pageURLString),
              isAllowedDownloadURL(downloadURL),
              isAllowedDownloadURL(checksumURL),
              isAllowedDownloadURL(releasePageURL) else {
            throw ReleaseUpdateError.invalidReleaseData("Could not construct valid GitHub download URLs for \(slug).")
        }

        return ReleaseBuild(
            version: manifest.version,
            buildNumber: manifest.buildNumber,
            commit: manifest.commit,
            tagName: resolvedTag,
            arch: manifest.arch,
            assetName: manifest.asset,
            downloadURL: downloadURL,
            downloadAPIURL: nil,
            checksumURL: checksumURL,
            checksumAPIURL: nil,
            sha256: manifest.sha256,
            releasePageURL: releasePageURL
        )
    }

    public static func parseSHA256Checksum(_ text: String, expectedFilename: String? = nil) throws -> String {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else {
            throw ReleaseUpdateError.invalidReleaseData("Checksum file is empty.")
        }

        let parts = first.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard let hashPart = parts.first else {
            throw ReleaseUpdateError.invalidReleaseData("Checksum entry is missing hash.")
        }
        let hash = String(hashPart)
        guard hash.range(of: #"^[0-9a-fA-F]{64}$"#, options: .regularExpression) != nil else {
            throw ReleaseUpdateError.invalidReleaseData("Checksum is not a valid 64-character SHA-256 hex digest.")
        }

        if let expectedFilename, parts.count == 2 {
            var actualName = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if actualName.hasPrefix("*") {
                actualName.removeFirst()
            }
            let normalizedActual = (actualName as NSString).lastPathComponent
            let normalizedExpected = (expectedFilename as NSString).lastPathComponent
            if normalizedActual != normalizedExpected {
                throw ReleaseUpdateError.invalidReleaseData("Checksum filename '\(normalizedActual)' does not match '\(normalizedExpected)'.")
            }
        }

        return hash.lowercased()
    }

    private static func parseAPIDigest(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.lowercased().hasPrefix("sha256:") else {
            return nil
        }
        let hex = String(raw.dropFirst("sha256:".count))
        guard hex.range(of: #"^[0-9a-fA-F]{64}$"#, options: .regularExpression) != nil else {
            return nil
        }
        return hex.lowercased()
    }

    private static func parseTagVersion(_ tag: String) throws -> (String, Int?) {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
        if let range = body.range(of: #"^([0-9]+\.[0-9]+\.[0-9]+)(?:-build\.([0-9]+))?$"#, options: .regularExpression) {
            let matched = String(body[range])
            let components = matched.components(separatedBy: "-build.")
            let version = components[0]
            let buildNumber = components.count == 2 ? Int(components[1]) : nil
            return (version, buildNumber)
        }
        throw ReleaseUpdateError.invalidReleaseData("Release tag '\(tag)' does not contain a valid semantic version.")
    }
}

public enum ReleaseChecksum {
    public static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty {
                break
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

private final class GitHubRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let expectedSlug: String?
    private let lock = NSLock()
    private var _observedReleaseTag: String?

    init(expectedSlug: String? = nil) {
        self.expectedSlug = expectedSlug
    }

    var observedReleaseTag: String? {
        lock.lock()
        defer { lock.unlock() }
        return _observedReleaseTag
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url, ReleaseFeedParser.isAllowedDownloadURL(url) else {
            completionHandler(nil)
            return
        }
        if url.host?.lowercased() == "github.com" {
            let parts = url.pathComponents
            if parts.count == 7,
               parts[3] == "releases",
               parts[4] == "download",
               parts[6] == "herdy-release.json",
               !parts[5].isEmpty {
                let matchesSlug = expectedSlug.map { "\($0)".caseInsensitiveCompare("\(parts[1])/\(parts[2])") == .orderedSame } ?? true
                if matchesSlug {
                    lock.lock()
                    _observedReleaseTag = parts[5]
                    lock.unlock()
                }
            }
        }
        var nextRequest = request
        if url.host?.lowercased() != "api.github.com" {
            nextRequest.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(nextRequest)
    }
}

public enum GitHubReleaseClient {
    public static func resolveAuthToken(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        for key in ["HERDY_GITHUB_TOKEN", "GH_TOKEN", "GITHUB_TOKEN"] {
            if let value = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }

        let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["auth", "token"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !token.isEmpty {
                        return token
                    }
                }
            } catch {
                continue
            }
        }
        return nil
    }

    public static func makeAssetRequest(
        downloadURL: URL,
        apiURL: URL?,
        token: String?,
        timeout: TimeInterval = 20
    ) throws -> URLRequest {
        let trimmedToken = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedToken, !trimmedToken.isEmpty, let apiURL {
            guard ReleaseFeedParser.isAllowedDownloadURL(apiURL) else {
                throw ReleaseUpdateError.invalidReleaseData("Asset API URL is not on an allowed GitHub host.")
            }
            var request = URLRequest(url: apiURL)
            request.timeoutInterval = timeout
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
            request.setValue("Herdy", forHTTPHeaderField: "User-Agent")
            return request
        }

        guard ReleaseFeedParser.isAllowedDownloadURL(downloadURL) else {
            throw ReleaseUpdateError.invalidReleaseData("Asset URL is not on an allowed GitHub host.")
        }
        var request = URLRequest(url: downloadURL)
        request.timeoutInterval = timeout
        request.setValue("Herdy", forHTTPHeaderField: "User-Agent")
        return request
    }

    public static func fetchLatestRelease(
        repository: String,
        token: String? = GitHubReleaseClient.resolveAuthToken(),
        session: URLSession? = nil
    ) async throws -> ReleaseBuild {
        guard let slug = ReleaseRepository.parse(repository) else {
            throw ReleaseUpdateError.invalidRepository(repository)
        }
        guard let apiURL = URL(string: "https://api.github.com/repos/\(slug)/releases/latest") else {
            throw ReleaseUpdateError.invalidRepository(repository)
        }

        let redirectDelegate = session == nil ? GitHubRedirectDelegate(expectedSlug: slug) : nil
        let ownedSession = redirectDelegate.map { makeEphemeralSession(delegate: $0) }
        defer { ownedSession?.finishTasksAndInvalidate() }
        let activeSession = session ?? ownedSession!

        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Herdy", forHTTPHeaderField: "User-Agent")
        if let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await performReleaseCheckRequest(request, session: activeSession)
        if response.statusCode == 404 {
            throw ReleaseUpdateError.noPublishedReleases(slug)
        }
        do {
            try validateHTTPResponse(response, data: data)
        } catch ReleaseUpdateError.rateLimited {
            return try await fetchLatestPublicReleaseManifest(
                slug: slug,
                redirectDelegate: redirectDelegate,
                session: activeSession
            )
        }

        let parsed = try ReleaseFeedParser.parseGitHubReleaseJSON(data)
        let manifestData: Data?
        if let manifestURL = parsed.manifestAssetURL {
            let manifestRequest = try makeAssetRequest(
                downloadURL: manifestURL,
                apiURL: parsed.manifestAssetAPIURL,
                token: token,
                timeout: 20
            )
            let (rawManifest, manifestResp) = try await performReleaseCheckRequest(manifestRequest, session: activeSession)
            try validateHTTPResponse(manifestResp, data: rawManifest)
            manifestData = rawManifest
        } else {
            manifestData = nil
        }

        return try ReleaseFeedParser.resolveRelease(from: parsed, manifestData: manifestData)
    }

    public static func fetchChecksum(
        from url: URL,
        apiURL: URL? = nil,
        expectedFilename: String,
        token: String? = GitHubReleaseClient.resolveAuthToken(),
        session: URLSession? = nil
    ) async throws -> String {
        let ownedSession = session == nil ? makeEphemeralSession() : nil
        defer { ownedSession?.finishTasksAndInvalidate() }
        let activeSession = session ?? ownedSession!

        let request = try makeAssetRequest(downloadURL: url, apiURL: apiURL, token: token, timeout: 20)
        let (data, response) = try await performDataRequest(request, session: activeSession)
        try validateHTTPResponse(response, data: data)
        let text = String(decoding: data, as: UTF8.self)
        return try ReleaseFeedParser.parseSHA256Checksum(text, expectedFilename: expectedFilename)
    }

    public static func downloadAsset(
        downloadURL: URL,
        apiURL: URL? = nil,
        token: String? = GitHubReleaseClient.resolveAuthToken(),
        to destination: URL,
        session: URLSession? = nil
    ) async throws {
        let ownedSession = session == nil ? makeEphemeralSession() : nil
        defer { ownedSession?.finishTasksAndInvalidate() }
        let activeSession = session ?? ownedSession!

        let request = try makeAssetRequest(downloadURL: downloadURL, apiURL: apiURL, token: token, timeout: 120)
        let (tempURL, response) = try await activeSession.download(for: request)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        guard let http = response as? HTTPURLResponse else {
            throw ReleaseUpdateError.invalidReleaseData("Unexpected response while downloading update.")
        }
        guard (200...299).contains(http.statusCode) else {
            throw ReleaseUpdateError.httpError(http.statusCode, "Failed to download \(downloadURL.lastPathComponent).")
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: tempURL, to: destination)
    }

    private static func makeEphemeralSession(delegate: GitHubRedirectDelegate = GitHubRedirectDelegate()) -> URLSession {
        URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
    }

    private static func fetchLatestPublicReleaseManifest(
        slug: String,
        redirectDelegate: GitHubRedirectDelegate?,
        session: URLSession
    ) async throws -> ReleaseBuild {
        guard let manifestURL = URL(string: "https://github.com/\(slug)/releases/latest/download/herdy-release.json") else {
            throw ReleaseUpdateError.rateLimited
        }

        var manifestRequest = URLRequest(url: manifestURL)
        manifestRequest.timeoutInterval = 20
        manifestRequest.setValue("Herdy", forHTTPHeaderField: "User-Agent")

        let rawManifest: Data
        let manifestResp: HTTPURLResponse
        do {
            (rawManifest, manifestResp) = try await performReleaseCheckRequest(manifestRequest, session: session)
        } catch {
            throw ReleaseUpdateError.rateLimited
        }
        guard (200...299).contains(manifestResp.statusCode) else {
            throw ReleaseUpdateError.rateLimited
        }

        return try ReleaseFeedParser.resolveRelease(
            fromManifestData: rawManifest,
            repository: slug,
            tagName: redirectDelegate?.observedReleaseTag
        )
    }

    private static func performReleaseCheckRequest(
        _ request: URLRequest,
        session: URLSession
    ) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await performDataRequest(request, session: session)
        } catch let error as URLError where error.code == .timedOut {
            try Task.checkCancellation()
            // Keep the additional wait short if GitHub is still unreachable.
            var retry = request
            retry.timeoutInterval = 10
            do {
                return try await performDataRequest(retry, session: session)
            } catch let retryError as URLError where retryError.code == .timedOut {
                let host = retryError.failingURL?.host ?? request.url?.host ?? "GitHub"
                throw ReleaseUpdateError.requestTimedOut(host)
            }
        }
    }

    private static func performDataRequest(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ReleaseUpdateError.invalidReleaseData("Unexpected non-HTTP response from GitHub.")
        }
        return (data, http)
    }

    private static func validateHTTPResponse(_ response: HTTPURLResponse, data: Data) throws {
        if (200...299).contains(response.statusCode) {
            return
        }
        let remaining = response.value(forHTTPHeaderField: "X-RateLimit-Remaining")
        let bodyText = String(decoding: data, as: UTF8.self)
        if response.statusCode == 429 || (response.statusCode == 403 && (remaining == "0" || bodyText.localizedCaseInsensitiveContains("rate limit"))) {
            throw ReleaseUpdateError.rateLimited
        }
        let apiMessage = extractGitHubErrorMessage(from: data) ?? ""
        throw ReleaseUpdateError.httpError(response.statusCode, apiMessage)
    }

    private static func extractGitHubErrorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? String else {
            return nil
        }
        return message
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
