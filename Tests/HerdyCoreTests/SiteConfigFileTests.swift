import Foundation
import XCTest
@testable import HerdyCore

final class SiteConfigFileTests: XCTestCase {
    func testSavingEditsPreservesCommentsAliasesAndUnknownSettings() throws {
        let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: project) }
        let url = project.appendingPathComponent("herdy.toml")
        let original = [
            "# Local setup",
            "cmd = 'bun run dev'  # startup",
            "port = 4100 # web listener",
            "runtime = 'custom'",
            "[env]",
            "KEEP = 'hello # world'",
            "REMOVE = 'old' # optional",
            "[other]",
            "value = 'leave alone'"
        ].joined(separator: "\r\n")
        try Data(original.utf8).write(to: url)

        let file = try SiteConfigFile(projectPath: project.path)
        var settings = file.settings
        settings.command = #"echo "it's running # locally""#
        settings.port = nil
        settings.https = false
        settings.logFiles = ["logs/web,local.log", "logs/api.log"]
        settings.env?["REMOVE"] = nil
        settings.env?["API_BASE_URL"] = "http://127.0.0.1:3001"
        let saved = try file.save(settings)
        XCTAssertEqual(saved.settings, settings)

        let output = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(output.contains("# Local setup\r\ncmd = "))
        XCTAssertTrue(output.contains("  # startup\r\n# web listener\r\nruntime = 'custom'\r\n"))
        XCTAssertTrue(output.contains("KEEP = 'hello # world'\r\n# optional\r\n"))
        XCTAssertTrue(output.contains("API_BASE_URL = \"http://127.0.0.1:3001\"\r\n[other]\r\nvalue = 'leave alone'"))
        XCTAssertThrowsError(try file.save(settings)) { error in
            XCTAssertTrue(error.localizedDescription.contains("changed on disk"))
        }
    }

    func testSavingCanCreateAFileAndLeavesUneditedMultilineContentIntact() throws {
        let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: project) }
        let file = try SiteConfigFile(projectPath: project.path)
        _ = try file.save(file.settings)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
        let newFile = try file.save(SiteOverride(port: 4100, env: ["APP_HOST": "127.0.0.1"]))
        XCTAssertEqual(newFile.settings.env, ["APP_HOST": "127.0.0.1"])

        let multiline = "log_files = [\n  'first.log', # keep this\n  'second.log',\n]\n"
        try Data(multiline.utf8).write(to: file.url)
        let existing = try SiteConfigFile(projectPath: project.path)
        var settings = existing.settings
        XCTAssertEqual(settings.logFiles, ["first.log", "second.log"])
        settings.domain = "local.test"
        let saved = try existing.save(settings)
        XCTAssertTrue(try String(contentsOf: saved.url, encoding: .utf8).hasPrefix(multiline))
        settings.logFiles = ["third.log"]
        let replaced = try saved.save(settings)
        XCTAssertEqual(replaced.settings.logFiles, ["third.log"])
        XCTAssertTrue(try String(contentsOf: replaced.url, encoding: .utf8).contains("# keep this"))
    }
}
