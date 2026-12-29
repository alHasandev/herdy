import XCTest
@testable import HerdyCore

final class ServerQuickConfigTests: XCTestCase {
    private func options(_ files: [String: String]) throws -> [ServerQuickConfig] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, contents) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
        return ServerQuickConfig.options(projectPath: root.path)
    }

    func testPortalStack() throws {
        let choices = try options(["frontend/nsh.json": "{}", "backend/Cargo.toml": "[package]",
            "docker-compose.yml": """
            services:
              backend:
                ports:
                  - "8000:8000"
              caddy:
                ports:
                  - "8080:80"
                volumes:
                  - "./frontend/.nsh/out/Batamu:/srv/www:ro"
            """])
        XCTAssertEqual(choices.count, 3)
        XCTAssertEqual(choices.first?.port, 8080)
        XCTAssertEqual(choices.first?.command, "(cd frontend && nsh package --target web) && docker compose up --build")
        XCTAssertTrue(choices.contains { $0.command == "cd frontend && nsh run --target web --port $HERDY_UPSTREAM_PORT" })
        XCTAssertTrue(choices.contains { $0.command.hasPrefix("cd backend && SERVER_HOST=") && $0.command.hasSuffix("cargo run") })
    }

    func testComposeDoesNotGuessVariablePortsOrUseOtherLists() throws {
        let choices = try options(["compose.yaml": """
        services:
          web:
            ports:
              - "${PORT:-8080}:80"
              - "70000:80"
              - "8081:80/udp"
            volumes:
              - "8082:80"
        """])
        XCTAssertEqual(choices.count, 1)
        XCTAssertNil(choices.first?.port)
        XCTAssertEqual(choices.first?.command, "docker compose up --build")
    }

    func testSeparateWorkspaceTargetsAndStandaloneProjects() throws {
        XCTAssertEqual(try options(["apps/client/nsh.json": "", "apps/api/Cargo.toml": ""]).count, 2)
        XCTAssertEqual(try options(["nsh.json": ""]).first?.command, "nsh run --target web --port $HERDY_UPSTREAM_PORT")
        XCTAssertTrue(try options(["Cargo.toml": "", "Trunk.toml": ""]).first?.command.hasPrefix("trunk serve") == true)
        XCTAssertTrue(try options(["package.json": "{}"]).isEmpty)
        XCTAssertEqual(try options(["compose.yml": "ports:\n  - '127.0.0.1:4321:3000/tcp'"]).first?.port, 4321)
    }
}
