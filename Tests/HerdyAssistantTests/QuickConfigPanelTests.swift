import HerdyCore
import SwiftUI
import XCTest

@testable import HerdyApp

final class QuickConfigPanelTests: XCTestCase {
    @MainActor
    func testPanelAndSaveDoNotStartSite() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let siteURL = root.appendingPathComponent("demo")
        try FileManager.default.createDirectory(at: siteURL, withIntermediateDirectories: true)
        try #"{"scripts":{"dev":"vite"}}"#.write(
            to: siteURL.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        let paths = HerdyPaths(rootDir: root.appendingPathComponent("data"))
        let engine = try HerdyEngine(paths: paths)
        try engine.updateConfig { $0.linkedSites = ["demo": siteURL.path] }
        let model = AppViewModel(engine: engine)
        let site = try XCTUnwrap(model.sites.first { $0.id == "demo" })
        let panel = QuickConfigPanel(
            model: model, site: site, previewVite: { XCTFail("Unexpected Vite edit") })
        let host = NSHostingView(rootView: panel)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 590, height: 640), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(host.fittingSize.width, 590, accuracy: 2)
        XCTAssertLessThanOrEqual(host.fittingSize.height, 642)
        XCTAssertFalse(engine.supervisor.ownsProcess(for: site.id))
        model.saveSiteCommand(site.id, command: "npm run dev", port: 9888, apiPort: nil)
        XCTAssertNil(model.lastError)
        let updated = try XCTUnwrap(model.sites.first { $0.id == site.id })
        XCTAssertEqual(updated.command, "npm run dev")
        XCTAssertEqual(updated.port, 9888)
        XCTAssertFalse(engine.supervisor.ownsProcess(for: site.id))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: siteURL.appendingPathComponent("herdy.toml").path))
    }
}
