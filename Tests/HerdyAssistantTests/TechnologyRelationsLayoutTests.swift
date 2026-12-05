import HerdyCore
import XCTest
@testable import HerdyApp

final class TechnologyRelationsLayoutTests: XCTestCase {
    func testReciprocalBunAndViteLinksHaveDistinctLabels() throws {
        let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }
        try #"{"packageManager":"bun@1.2.0","devDependencies":{"vite":"*"},"scripts":{"dev":"bun run --bun vite"}}"#
            .write(to: project.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)

        let scan = SiteStackDetector.scan(path: project.path)
        let component = try XCTUnwrap(TechnologyRelationsLayout(relations: scan.relations).components.first)
        let manages = try XCTUnwrap(component.links.first { $0.relation.kind == .managesPackage })
        let runsOn = try XCTUnwrap(component.links.first { $0.relation.kind == .runsOn })
        XCTAssertLessThan(manages.start.x, manages.end.x)
        XCTAssertGreaterThan(runsOn.start.x, runsOn.end.x)
        XCTAssertGreaterThanOrEqual(abs(manages.label.y - runsOn.label.y), 24)
    }

    func testSharedTechnologiesAndArrowsInBothDirections() throws {
        let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }
        try #"{"devDependencies":{"daisyui":"*","tailwindcss":"*","@tailwindcss/vite":"*","vite":"*","laravel-vite-plugin":"*"}}"#
            .write(to: project.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try #"{"require":{"php":"*","laravel/framework":"*","livewire/livewire":"*"}}"#
            .write(to: project.appendingPathComponent("composer.json"), atomically: true, encoding: .utf8)
        try "services:\n  db:\n    image: postgres:17\n"
            .write(to: project.appendingPathComponent("compose.yaml"), atomically: true, encoding: .utf8)

        let scan = SiteStackDetector.scan(path: project.path)
        let layout = TechnologyRelationsLayout(relations: scan.relations)
        XCTAssertEqual(layout.components.count, 2)
        let web = try XCTUnwrap(layout.components.first { $0.nodes.contains { $0.technology.name == "Vite" } })
        let frames = Dictionary(uniqueKeysWithValues: web.nodes.map { ($0.technology.name, $0.frame) })
        XCTAssertEqual(Set(frames.keys), ["DaisyUI", "Tailwind CSS", "Vite", "Laravel", "PHP", "Livewire"])
        XCTAssertEqual(web.links.count, 6)

        let tailwind = try XCTUnwrap(web.links.first { $0.relation.source.name == "Tailwind CSS" })
        let laravel = try XCTUnwrap(web.links.first { $0.relation.source.name == "Laravel" && $0.relation.target.name == "Vite" })
        let viteFrame = try XCTUnwrap(frames["Vite"])
        XCTAssertLessThan(tailwind.start.x, tailwind.end.x)
        XCTAssertEqual(tailwind.end.x, viteFrame.minX - 1)
        XCTAssertEqual(tailwind.arrow.boundingRect.maxX, tailwind.end.x)
        XCTAssertGreaterThan(laravel.start.x, laravel.end.x)
        XCTAssertEqual(laravel.end.x, viteFrame.maxX + 1)
        XCTAssertEqual(laravel.arrow.boundingRect.minX, laravel.end.x)
        XCTAssertEqual(laravel.relation.files, ["package.json"])

        let runtime = try XCTUnwrap(web.links.first { $0.relation.source.name == "Livewire" && $0.relation.target.name == "PHP" })
        XCTAssertEqual(runtime.start.x, runtime.end.x)
        XCTAssertLessThan(runtime.start.y, runtime.end.y)
        XCTAssertEqual(runtime.arrow.boundingRect.maxY, runtime.end.y)
    }
}
