import XCTest
@testable import HerdyCore

final class SiteHealthCheckerTests: XCTestCase {
    func testDefaultHealthCheckFallsBackToRootWhenUpIsMissing() async throws {
        let server = Process()
        let output = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
        server.arguments = ["-rsocket", "-e", """
            server = TCPServer.new('127.0.0.1', 0)
            STDOUT.syswrite(server.addr[1].to_s)
            loop do
              client = server.accept
              begin
                path = client.gets.split[1]
                headers = []
                while (line = client.gets) && line != "\\r\\n"
                  headers << line
                end
                status = if !headers.any? { |header| header.strip.match?(/\\AAccept:\\s*application\\/json\\z/i) }
                  '406 Not Acceptable'
                elsif path == '/'
                  '204 No Content'
                else
                  '404 Not Found'
                end
                client.write("HTTP/1.1 #{status}\\r\\nContent-Length: 0\\r\\nConnection: close\\r\\n\\r\\n")
              ensure
                client.close
              end
            end
            """]
        server.standardOutput = output
        try server.run()
        defer {
            if server.isRunning { server.terminate() }
            server.waitUntilExit()
        }
        let port = try XCTUnwrap(Int(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)))
        func check(route: String?) async -> SiteHealthStatus {
            let site = DetectedSite(id: "app", name: "app", domain: "127.0.0.1", path: "/tmp",
                                    runtime: .staticSite, documentRoot: ".", https: false, healthRoute: route)
            return await SiteHealthChecker.check(site: site, httpPort: port, httpsPort: 443)
        }

        let automatic = await check(route: nil)
        let explicit = await check(route: "/up")
        let disabled = await check(route: "")
        XCTAssertEqual(automatic, .healthy)
        XCTAssertEqual(explicit, .unhealthy("HTTP 404"))
        XCTAssertEqual(disabled, .unavailable("Health checks disabled"))
    }

    func testHealthStatusDistinguishesMissingDefaultFromConfiguredFailure() {
        for code in [200, 204, 299] {
            XCTAssertEqual(SiteHealthChecker.status(for: code, explicitlyConfigured: false), .healthy)
        }
        for code in [404, 410] {
            XCTAssertEqual(SiteHealthChecker.status(for: code, explicitlyConfigured: false), .unavailable("No health route at /up"))
            XCTAssertEqual(SiteHealthChecker.status(for: code, explicitlyConfigured: true), .unhealthy("HTTP \(code)"))
        }
        for code in [301, 302, 401, 500, 503] {
            XCTAssertEqual(SiteHealthChecker.status(for: code, explicitlyConfigured: false), .unhealthy("HTTP \(code)"))
        }
    }

    func testRouteUsesSiteSchemeAndConfiguredPorts() {
        let https = DetectedSite(id: "app", name: "app", domain: "app.test", path: "/tmp", runtime: .staticSite, documentRoot: ".")
        XCTAssertEqual(SiteHealthChecker.url(for: https, httpPort: 8080, httpsPort: 8443)?.absoluteString, "https://app.test:8443/up")
        let http = DetectedSite(id: "app", name: "app", domain: "app.test", path: "/tmp", runtime: .staticSite, documentRoot: ".", https: false, healthRoute: "/health?ready=1")
        XCTAssertEqual(SiteHealthChecker.url(for: http, httpPort: 8080, httpsPort: 8443)?.absoluteString, "http://app.test:8080/health?ready=1")
        for route in ["https://other.test/up", "//other.test/up", "/up#fragment", "/up\n", "/a\\b"] {
            XCTAssertFalse(SiteHealthChecker.isValidRoute(route), route)
        }
        XCTAssertTrue(SiteHealthChecker.isValidRoute(""))
    }

    func testHealthRoutePersistenceDetectionAndLocalPrecedence() throws {
        let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: project) }
        func detect(_ override: SiteOverride? = nil) -> DetectedSite {
            ProjectDetector.detectProject(name: "app", path: project.path,
                config: HerdyConfig(siteOverrides: override.map { ["app": $0] } ?? [:]), installedPHPs: [], assignedPort: 4100)
        }
        XCTAssertNil(detect().healthRoute)
        let file = try SiteConfigFile(projectPath: project.path)
        let saved = try file.save(SiteOverride(healthRoute: "/health"))
        XCTAssertEqual(saved.settings.healthRoute, "/health")
        XCTAssertEqual(detect().healthRoute, "/health")
        XCTAssertEqual(detect(SiteOverride(healthRoute: "/ready")).healthRoute, "/ready")
        let disabled = try saved.save(SiteOverride(healthRoute: ""))
        XCTAssertEqual(detect().healthRoute, "")
        XCTAssertNil(SiteHealthChecker.url(for: detect(), httpPort: 80, httpsPort: 443))
        XCTAssertThrowsError(try disabled.save(SiteOverride(healthRoute: "https://other.test")))
        let removed = try disabled.save(SiteOverride())
        XCTAssertNil(removed.settings.healthRoute)
        XCTAssertEqual(HerdyTomlParser.parse("healthRoute = '/ready'").healthRoute, "/ready")
        let data = try JSONEncoder().encode(SiteOverride(healthRoute: "/ready"))
        XCTAssertEqual(try JSONDecoder().decode(SiteOverride.self, from: data).healthRoute, "/ready")
        XCTAssertNil(try JSONDecoder().decode(SiteOverride.self, from: Data("{}".utf8)).healthRoute)
    }
}
