import Foundation
import XCTest
@testable import HerdyCore

final class SiteStackDetectorTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("herdy-stack-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func write(_ path: String, _ content: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    func testCombinesLaravelFrontendAndNestedAPIWithoutChangingRuntime() throws {
        try write("artisan", "<?php")
        try write("composer.json", #"{"require":{"php":"^8.3","laravel/framework":"^12.0","livewire/livewire":"^3.0"}}"#)
        try write("package.json", #"{"dependencies":{"react":"^19","@inertiajs/react":"^2"},"devDependencies":{"tailwindcss":"^4","vite":"^6"}}"#)
        try write("apps/api/package.json", #"{"dependencies":{"elysia":"^1","drizzle-orm":"^0.40","postgres":"^3"},"packageManager":"bun@1.2.0"}"#)
        try write("apps/api/bun.lock", "")
        try write("apps/api/src/index.ts", "export {}")

        let scan = SiteStackDetector.scan(path: root.path)
        let names = Set(scan.technologies.map(\.name))
        XCTAssertTrue(names.isSuperset(of: ["PHP", "Laravel", "Livewire", "React", "Inertia.js", "Tailwind CSS", "Vite", "Elysia", "Drizzle", "PostgreSQL client", "Bun", "TypeScript"]))
        XCTAssertEqual(scan.technologies.filter { $0.name == "Bun" }.count, 1)
        XCTAssertTrue(try XCTUnwrap(scan.technologies.first { $0.name == "Elysia" }).evidence.contains("apps/api/package.json · dependencies: elysia ^1"))
        XCTAssertFalse(scan.isPartial)
        let site = ProjectDetector.detectProject(name: "mixed", path: root.path, config: HerdyConfig(), installedPHPs: [], assignedPort: 4100)
        XCTAssertEqual(site.runtime, .laravel)
    }

    func testIgnoresDependenciesBuildOutputsHiddenFilesAndSymlinks() throws {
        for directory in ["node_modules/dependency", "vendor/dependency", "dist", ".git", ".venv", "target", "build"] {
            try write("\(directory)/package.json", #"{"dependencies":{"next":"*"}}"#)
        }
        let outside = root.deletingLastPathComponent().appendingPathComponent("herdy-stack-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try #"{"dependencies":{"react":"*"}}"#.write(to: outside.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("external"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("package.json"), withDestinationURL: outside.appendingPathComponent("package.json"))
        let scan = SiteStackDetector.scan(path: root.path)
        XCTAssertTrue(scan.technologies.isEmpty)
        XCTAssertFalse(scan.isPartial)
    }

    func testDetectsPythonAndRustDeclarationsWithoutMatchingCommentsOrMetadata() throws {
        try write("api/pyproject.toml", """
        [project]
        name = "flask"
        dependencies = [
            "fastapi[standard]>=0.100",
            "sqlalchemy>=2",
        ]
        [project.optional-dependencies]
        test = ["pytest>=8"]
        [tool.poetry.group.dev.dependencies]
        redis = "^5"
        """)
        try write("worker/Cargo.toml", """
        [package]
        name = "rocket"
        # actix-web = "4"
        [dependencies]
        axum = "0.8"
        tokio = { version = "1", features = ["full"] }
        [dependencies.sqlx]
        version = "0.8"
        """)
        try write("legacy/requirements.txt", "# fastapi\nFlask==3.0\nnot-django==1\n")
        let names = Set(SiteStackDetector.scan(path: root.path).technologies.map(\.name))
        XCTAssertTrue(names.isSuperset(of: ["Python", "FastAPI", "Flask", "SQLAlchemy", "pytest", "Redis client", "Rust", "Axum", "Tokio", "SQLx"]))
        XCTAssertFalse(names.contains("Django"))
        XCTAssertFalse(names.contains("Rocket"))
        XCTAssertFalse(names.contains("Actix Web"))
    }

    func testReportsPartialScanForMalformedAndOversizedManifests() throws {
        try write("broken/package.json", "{")
        try write("huge/composer.json", String(repeating: " ", count: 524_289))
        try write("app/index.html", "<html></html>")
        let scan = SiteStackDetector.scan(path: root.path)
        XCTAssertTrue(scan.isPartial)
        XCTAssertEqual(scan.technologies.map(\.name), ["HTML"])
    }

    func testDetectsContainerServicesAndAdditionalEcosystems() throws {
        try write("compose.yaml", """
        services:
          db:
            image: postgres:17
          cache:
            image: 'redis:7'
          unrelated:
            image: mysql-exporter:latest
        # image: mongo:8
        """)
        try write("ruby/Gemfile", "gem 'rails', '~> 8.0'\n# gem 'sinatra'\n")
        try write("go/go.mod", "module example.com/app\nrequire (\n github.com/gin-gonic/gin v1.10.0\n gorm.io/gorm v1.25.0\n)\n")
        try write("package.json", #"{"engines":{"node":">=22"},"packageManager":"yarn@4.0.0"}"#)
        try write("yarn.lock", "")
        let scan = SiteStackDetector.scan(path: root.path)
        let names = Set(scan.technologies.map(\.name))
        XCTAssertTrue(names.isSuperset(of: ["Docker Compose", "PostgreSQL", "Redis", "Rails", "Ruby", "Go", "Gin", "GORM", "Node.js", "Yarn"]))
        XCTAssertFalse(names.contains("MongoDB"))
        XCTAssertFalse(names.contains("MySQL"))
        XCTAssertFalse(names.contains("Sinatra"))
        XCTAssertEqual(scan.technologies.filter { $0.name == "Yarn" }.count, 1)
    }

    func testSignalsDepthLimitAndSupportsSitesLinkedThroughSymlinks() throws {
        try write("package.json", #"{"dependencies":{"react":"^19"}}"#)
        try write("a/b/c/d/e/f/g/h/i/package.json", #"{"dependencies":{"next":"*"}}"#)
        let link = root.deletingLastPathComponent().appendingPathComponent("herdy-stack-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        defer { try? FileManager.default.removeItem(at: link) }
        let scan = SiteStackDetector.scan(path: link.path)
        XCTAssertTrue(scan.isPartial)
        XCTAssertTrue(scan.technologies.contains { $0.name == "React" })
        XCTAssertFalse(scan.technologies.contains { $0.name == "Next.js" })
        XCTAssertTrue(scan.technologies.first { $0.name == "React" }?.evidence.first?.hasPrefix("package.json ·") == true)
    }

    func testDeduplicatesEvidenceAndRefreshesAfterFilesChange() throws {
        try write("package.json", #"{"dependencies":{"react":"^19"},"devDependencies":{"react":"^19"},"scripts":{"dev":"echo next fastapi"}}"#)
        try write("z.ts", "")
        try write("a.ts", "")
        let scan = SiteStackDetector.scan(path: root.path)
        XCTAssertEqual(scan, SiteStackDetector.scan(path: root.path))
        XCTAssertEqual(scan.technologies.first { $0.name == "React" }?.evidence.count, 2)
        XCTAssertEqual(scan.technologies.first { $0.name == "TypeScript" }?.evidence, ["a.ts"])
        XCTAssertFalse(scan.technologies.contains { $0.name == "Next.js" })
        try write("package.json", #"{"dependencies":{"vue":"^3"}}"#)
        let updated = SiteStackDetector.scan(path: root.path)
        XCTAssertTrue(updated.technologies.contains { $0.name == "Vue" })
        XCTAssertFalse(updated.technologies.contains { $0.name == "React" })
    }

    func testRelationsUseDeclarationsInTheSameSubproject() throws {
        try write("web/package.json", #"{"dependencies":{"next":"*","react":"*","vue":"*","@inertiajs/react":"*"}}"#)
        try write("admin/package.json", #"{"dependencies":{"next":"*","react":"*"}}"#)
        try write("worker/package.json", #"{"dependencies":{"nuxt":"*"}}"#)
        try write("legacy/composer.json", #"{"require":{"laravel/framework":"*"}}"#)
        try write("legacy/package.json", #"{"devDependencies":{"laravel-vite-plugin":"*","vite":"*"}}"#)
        try write("api/requirements.txt", "fastapi>=1")
        try write("infra/compose.yml", "services:\n  db:\n    image: postgres:17")

        let relations = SiteStackDetector.scan(path: root.path).relations
        let links = relations.map { "\($0.source.name) → \($0.target.name)" }
        XCTAssertEqual(links, [
            "Docker Compose → PostgreSQL", "FastAPI → Python", "Inertia.js → React",
            "Laravel → PHP", "Laravel → Vite", "Next.js → React"
        ])
        let next = try XCTUnwrap(relations.last)
        XCTAssertEqual(next.kind, .builtOn)
        XCTAssertEqual(next.files, ["admin/package.json", "web/package.json"])

        try write("web/package.json", #"{"dependencies":{"next":"*","vue":"*"}}"#)
        let updated = SiteStackDetector.scan(path: root.path).relations
        XCTAssertFalse(updated.contains { $0.source.name == "Inertia.js" })
        XCTAssertEqual(updated.first { $0.source.name == "Next.js" }?.files, ["admin/package.json"])
    }

    func testDetectsViteRuntimesBunPackageManagementAndDockerImages() throws {
        try write("web/package.json", #"{"engines":{"node":">=22","bun":"*"},"devDependencies":{"vite":"*"},"scripts":{"dev":"vite --host","build":"bun run --bun vite build"}}"#)
        try write("web/bun.lock", "")
        try write("web/composer.json", #"{"require-dev":{"phpunit/phpunit":"*"}}"#)
        try write("Dockerfile", """
        FROM --platform=$BUILDPLATFORM docker.io/library/node:22 AS build
        from oven/bun:1 as assets
        FROM php:8.4-fpm
        FROM build AS reused
        """)
        let relations = SiteStackDetector.scan(path: root.path).relations
        func files(_ source: String, _ target: String, _ kind: SiteStackRelation.Kind) -> [String]? {
            relations.first { $0.source.name == source && $0.target.name == target && $0.kind == kind }?.files
        }
        XCTAssertEqual(files("Vite", "Node.js", .runsOn), ["web/package.json"])
        XCTAssertEqual(files("Vite", "Bun", .runsOn), ["web/package.json"])
        XCTAssertEqual(files("Bun", "Vite", .managesPackage), ["web/bun.lock", "web/package.json"])
        XCTAssertEqual(files("PHPUnit", "PHP", .runsOn), ["web/composer.json"])
        for target in ["Node.js", "Bun", "PHP"] {
            XCTAssertEqual(files("Docker", target, .usesImage), ["Dockerfile"])
        }
    }

    func testToolsAloneDoNotImplyViteRuntimeOrContainerImages() throws {
        try write("web/package.json", #"{"engines":{"node":">=22","bun":"*"},"packageManager":"npm@10.0.0","devDependencies":{"vite":"*"},"scripts":{"dev":"bun run vite","help":"echo vite"}}"#)
        try write("web/bun.lock", "")
        try write("worker/package.json", #"{"packageManager":"bun@1.2.0","devDependencies":{"vite":"*"}}"#)
        try write("Dockerfile", """
        # FROM oven/bun:1
        FROM alpine AS php
        FROM php AS reused
        FROM node:5000/custom
        RUN <<EOF
        FROM node:22
        EOF
        """)
        let relations = SiteStackDetector.scan(path: root.path).relations
        XCTAssertEqual(relations.map(\.kind), [.managesPackage])
        XCTAssertEqual(relations.first?.files, ["worker/package.json"])
    }
}
