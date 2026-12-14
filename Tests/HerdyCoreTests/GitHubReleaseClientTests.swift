import Foundation
import XCTest
@testable import HerdyCore

final class GitHubReleaseClientTests: XCTestCase {
    func testReleaseCheckRetriesTimedOutMetadataAndManifestRequests() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }

        let release = try await GitHubReleaseClient.fetchLatestRelease(
            repository: "test/recovered",
            token: nil,
            session: session
        )

        XCTAssertEqual(release.version, "0.3.1")
        XCTAssertEqual(release.buildNumber, 81)
        XCTAssertEqual(release.arch, "arm64")
    }

    func testPersistentTimeoutIdentifiesGitHubAPI() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }

        do {
            _ = try await GitHubReleaseClient.fetchLatestRelease(
                repository: "test/unreachable",
                token: nil,
                session: session
            )
            XCTFail("Expected a timeout")
        } catch {
            XCTAssertEqual(error as? ReleaseUpdateError, .requestTimedOut("api.github.com"))
        }
    }

    func testRateLimitedAPIFallsBackToPublicReleaseManifest() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }

        let release = try await GitHubReleaseClient.fetchLatestRelease(
            repository: "test/ratelimited",
            token: nil,
            session: session
        )

        XCTAssertEqual(release.version, "0.3.5")
        XCTAssertEqual(release.buildNumber, 96)
        XCTAssertEqual(release.commit, "7720a33d36e5490bd2b5834ea5827d61bd7fb8bc")
        XCTAssertEqual(release.arch, "arm64")
        XCTAssertEqual(release.assetName, "Herdy-0.3.5.dmg")
        XCTAssertEqual(
            release.downloadURL.absoluteString,
            "https://github.com/test/ratelimited/releases/latest/download/Herdy-0.3.5.dmg"
        )
        XCTAssertNil(release.downloadAPIURL)
        XCTAssertEqual(
            release.checksumURL?.absoluteString,
            "https://github.com/test/ratelimited/releases/latest/download/Herdy-0.3.5.dmg.sha256"
        )
        XCTAssertNil(release.checksumAPIURL)
        XCTAssertEqual(release.sha256, String(repeating: "a", count: 64))
    }

    func testRateLimitedAPIRethrowsRateLimitedWhenPublicManifestIsUnavailable() async throws {
        let session = makeSession()
        defer { session.invalidateAndCancel() }

        do {
            _ = try await GitHubReleaseClient.fetchLatestRelease(
                repository: "test/private-ratelimited",
                token: nil,
                session: session
            )
            XCTFail("Expected rateLimited error")
        } catch {
            XCTAssertEqual(error as? ReleaseUpdateError, .rateLimited)
        }
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReleaseURLProtocol.self]
        return URLSession(configuration: config)
    }
}

private final class ReleaseURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        var statusCode = 200
        var headers: [String: String]? = nil
        switch url.path {
        case "/repos/test/recovered/releases/latest" where request.timeoutInterval == 10:
            body = """
            {"tag_name":"v0.3.1-build.81","assets":[
                {"name":"herdy-release.json","browser_download_url":"https://github.com/test/recovered/releases/download/v0.3.1-build.81/herdy-release.json"},
                {"name":"Herdy-0.3.1.dmg","browser_download_url":"https://github.com/test/recovered/releases/download/v0.3.1-build.81/Herdy-0.3.1.dmg"}
            ]}
            """
        case "/test/recovered/releases/download/v0.3.1-build.81/herdy-release.json" where request.timeoutInterval == 10:
            body = #"{"version":"0.3.1","build":81,"arch":"arm64","asset":"Herdy-0.3.1.dmg"}"#
        case "/repos/test/ratelimited/releases/latest", "/repos/test/private-ratelimited/releases/latest":
            statusCode = 403
            headers = ["X-RateLimit-Remaining": "0"]
            body = #"{"message":"API rate limit exceeded"}"#
        case "/test/ratelimited/releases/latest/download/herdy-release.json":
            let shaHex = String(repeating: "a", count: 64)
            body = """
            {"version":"0.3.5","build":96,"commit":"7720a33d36e5490bd2b5834ea5827d61bd7fb8bc","arch":"arm64","asset":"Herdy-0.3.5.dmg","sha256":"\(shaHex)"}
            """
        case "/test/private-ratelimited/releases/latest/download/herdy-release.json":
            statusCode = 404
            body = "Not Found"
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }

        let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
