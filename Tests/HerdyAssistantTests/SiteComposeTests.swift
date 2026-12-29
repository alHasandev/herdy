import XCTest
import HerdyCore
@testable import HerdyApp

final class SiteComposeTests: XCTestCase {
    @MainActor
    func testSiteTracksComposeChangesWithoutOpeningDockerTab() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "services: {}".write(to: root.appendingPathComponent("compose.yaml"), atomically: true, encoding: .utf8)
        let model = DockerViewModel(engine: try HerdyEngine(paths: HerdyPaths(rootDir: root)))
        let site = DetectedSite(id: "portal", name: "portal", domain: "portal.test", path: root.path,
                                runtime: .custom, documentRoot: ".")
        model.updateSites([site])
        let profile = ColimaProfileStatus(name: model.activeProfileName, status: .running, arch: "aarch64",
                                          cpus: 2, memoryBytes: 0, diskBytes: 0, runtime: "docker")
        for active in [1, 6, 0, 6] {
            let rows = (0..<7).map { index in
                let state = index < active ? "running" : "exited"
                return #"{"ID":"c\#(index)","State":"\#(state)","Labels":"com.docker.compose.project=portal,com.docker.compose.service=s\#(index)"}"#
            }
            let snapshot = DockerOutputParser.parseContainersNDJSON(rows.joined(separator: "\n"))
            model.applySiteContainers(snapshot, profiles: [profile])
            let stack = try XCTUnwrap(model.composeStack(for: site))
            XCTAssertEqual(stack.runningCount, active)
            XCTAssertEqual(stack.totalCount, 7)
            XCTAssertEqual(stack.isRunning, active > 0)
        }
        model.composeStacks[0].activeServices = Set((0..<6).map { "s\($0)" })
        model.updateSites([site])
        XCTAssertEqual(model.composeStack(for: site)?.displayStatus, "6/6 services running")
        XCTAssertEqual(model.containers.count, 7)
        model.applySiteContainers([], profiles: [])
        XCTAssertFalse(model.isActiveProfileRunning)
        XCTAssertEqual(model.composeStack(for: site)?.totalCount, 0)
    }
}
