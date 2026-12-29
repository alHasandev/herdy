import AppKit
import HerdyCore
import XCTest
@testable import HerdyApp

final class DashboardLaunchTests: XCTestCase {
    @MainActor
    func testReopenWithAnotherWindowStillRequestsDashboard() async {
        let delegate = HerdyAppDelegate()
        var requests = 0
        delegate.connectDashboard(show: { requests += 1 }, startServices: {})
        XCTAssertEqual(requests, 1)
        requests = 0
        let handledBySystem = delegate.applicationShouldHandleReopen(
            NSApplication.shared, hasVisibleWindows: true)
        XCTAssertFalse(handledBySystem)
        XCTAssertEqual(requests, 1)
    }

    @MainActor
    func testActivationAndReopenDoNotStartServicesTwice() async {
        let delegate = HerdyAppDelegate()
        var windows = 0
        var starts = 0
        for _ in 0..<3 {
            delegate.connectDashboard(show: { windows += 1 }, startServices: { starts += 1 })
        }
        XCTAssertEqual(windows, 1)
        XCTAssertFalse(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false))
        XCTAssertEqual(windows, 2)
        XCTAssertEqual(starts, 1)
    }

    @MainActor
    func testLaunchRequiresExplicitSitePreferenceAndSurvivesReload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = HerdyPaths(rootDir: root.appendingPathComponent("data"))
        let engine = try HerdyEngine(paths: paths)
        let names = ["first", "second", "other"]
        for name in names {
            let site = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
            try #"{"scripts":{"dev":"vite"}}"#.write(
                to: site.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
            try "auto_start = true".write(to: site.appendingPathComponent("herdy.toml"),
                                          atomically: true, encoding: .utf8)
        }
        try engine.updateConfig { config in
            for name in names { config.linkedSites[name] = root.appendingPathComponent(name).path }
        }
        XCTAssertTrue(engine.launchSiteIDs.isEmpty)
        try engine.startCoreServices(onLaunch: true)
        XCTAssertFalse(engine.dnsServer.isRunning)
        for name in names.prefix(2) {
            try engine.updateSiteOverride(siteName: name) { $0.autoStart = true }
        }
        let reopened = try HerdyEngine(paths: paths)
        XCTAssertEqual(reopened.launchSiteIDs, ["first", "second"])
        try reopened.updateSiteOverride(siteName: "first") { $0.autoStart = false }
        XCTAssertEqual(reopened.launchSiteIDs, ["second"])
    }
}
