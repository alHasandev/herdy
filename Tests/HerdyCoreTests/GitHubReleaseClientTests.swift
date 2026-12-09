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
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }

        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
