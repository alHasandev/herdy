import Foundation
import XCTest
@testable import HerdyCore

final class ServiceUninstallTests: XCTestCase {
    private var root: URL!
    private var paths: HerdyPaths!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("herdy-uninstall-\(UUID().uuidString)")
        paths = HerdyPaths(rootDir: root.appendingPathComponent("Herdy"))
        try paths.ensureDirectories()
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func binary(_ path: String, version: String = "default") -> ServiceBinaryVersion {
        ServiceBinaryVersion(version: version, executablePath: path,
                             binDir: (path as NSString).deletingLastPathComponent, source: "Test")
    }

    private func write(_ contents: String, to url: URL, executable: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        if executable {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    func testPlansUseActualHomebrewFormulaAndRejectUnrecognizedInstallations() throws {
        let examples: [(ManagedServiceType, String, String)] = [
            (.mysql, "/opt/homebrew/opt/mysql@8.4/bin/mysqld", "mysql@8.4"),
            (.postgresql, "/usr/local/Cellar/postgresql@17/17.1/bin/postgres", "postgresql@17"),
            (.redis, "/opt/homebrew/opt/redis/bin/redis-server", "redis"),
            (.centrifugo, "/opt/homebrew/opt/centrifugo/bin/centrifugo", "centrifugo"),
            (.typesense, "/usr/local/Cellar/typesense-server/28.0/bin/typesense-server", "typesense-server"),
            (.meilisearch, "/opt/homebrew/opt/meilisearch/bin/meilisearch", "meilisearch"),
            (.minio, "/usr/local/opt/minio/bin/minio", "minio")
        ]
        for (type, path, formula) in examples {
            XCTAssertEqual(ServiceCatalog.uninstallPlan(for: type, binary: binary(path), paths: paths)?.method,
                           .homebrew(formula: formula, executable: path.hasPrefix("/opt/homebrew/") ? "/opt/homebrew/bin/brew" : "/usr/local/bin/brew"))
        }
        XCTAssertNil(ServiceCatalog.uninstallPlan(for: .remoteS3, paths: paths))
        XCTAssertNil(ServiceCatalog.uninstallPlan(for: .rustfs, binary: binary("/usr/local/bin/rustfs"), paths: paths))
        XCTAssertNil(ServiceCatalog.uninstallPlan(for: .mysql, binary: binary("/opt/homebrew/opt/unrelated/bin/mysqld"), paths: paths))
        XCTAssertNil(ServiceCatalog.uninstallPlan(for: .mysql, binary: binary("/opt/homebrew/opt/mysql/bin/other"), paths: paths))

        // A dangling PATH symlink is not treated as a supported installation.
        let link = root.appendingPathComponent("postgres")
        try FileManager.default.createSymbolicLink(atPath: link.path,
                                                  withDestinationPath: "/opt/homebrew/Cellar/postgresql@18/18.0/bin/postgres")
        XCTAssertNil(ServiceCatalog.uninstallPlan(for: .postgresql, binary: binary(link.path), paths: paths))
    }

    func testUninstallStopsServiceAndPreservesDataAndConfiguration() throws {
        let executable = paths.binDir.appendingPathComponent("rustfs")
        try write("#!/bin/sh\nexec /bin/sleep 60\n", to: executable, executable: true)
        let engine = try HerdyEngine(paths: paths)
        defer { engine.serviceManager.stopAll() }
        let instance = ServiceCatalog.makeInstance(type: .rustfs, port: 0, autoStart: true)
        let other = ServiceCatalog.makeInstance(type: .redis, autoStart: true)
        try engine.addManagedService(instance)
        try engine.addManagedService(other)
        let data = paths.serviceDataDir(for: instance.id).appendingPathComponent("keep.txt")
        let config = paths.serviceConfigDir(for: instance.id).appendingPathComponent("keep.json")
        try write("bucket contents", to: data)
        try write("credentials", to: config)
        try engine.startManagedService(instance.id)
        let state = engine.serviceManager.state(for: instance.id)
        XCTAssertTrue(state.isRunning)

        let plan = try XCTUnwrap(ServiceCatalog.uninstallPlan(for: .rustfs, binary: binary(executable.path), paths: paths))
        try engine.prepareForManagedServiceUninstall(plan)
        var output: [String] = []
        try engine.serviceManager.uninstall(plan: plan) { output.append($0) }

        XCTAssertFalse(FileManager.default.fileExists(atPath: executable.path))
        XCTAssertFalse(engine.serviceManager.state(for: instance.id).isRunning)
        if case .running(let pid) = state { XCTAssertEqual(kill(pid, 0), -1) }
        XCTAssertEqual(try String(contentsOf: data, encoding: .utf8), "bucket contents")
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), "credentials")
        let persisted = try ConfigStore(paths: paths).load()
        XCTAssertEqual(persisted.managedServices.count, 2)
        XCTAssertEqual(persisted.managedServices.first { $0.id == instance.id }?.autoStart, false)
        XCTAssertEqual(persisted.managedServices.first { $0.id == other.id }?.autoStart, true)
        XCTAssertTrue(output.contains { $0.contains("uninstalled") })
    }

    func testStandaloneReverbUninstallKeepsPHPProjectAndInstanceData() throws {
        try write("<?php", to: paths.reverbRuntimeDir.appendingPathComponent("artisan"))
        let php = root.appendingPathComponent("php")
        let project = root.appendingPathComponent("project/artisan")
        let phpContents = "#!/bin/sh\nexec /bin/sleep 60\n"
        try write(phpContents, to: php, executable: true)
        try write("Project Reverb", to: project)
        let standalone = ServiceCatalog.makeInstance(type: .reverb, name: "standalone", port: 0, autoStart: true, reverbMode: "standalone")
        let linked = ServiceCatalog.makeInstance(type: .reverb, name: "linked", port: 0, autoStart: true, linkedSiteID: "project", reverbMode: "project")
        let data = paths.serviceDataDir(for: standalone.id).appendingPathComponent("keep")
        try write("data", to: data)
        let engine = try HerdyEngine(paths: paths)
        defer { engine.serviceManager.stopAll() }
        try engine.addManagedService(standalone)
        try engine.addManagedService(linked)
        let site = DetectedSite(id: "project", name: "project", domain: "project.test",
                                path: project.deletingLastPathComponent().path, runtime: .laravel,
                                documentRoot: "public", phpVersion: "8.4")
        let phps = [PHPInstallation(version: "8.4", fullVersion: "8.4", phpBinary: php.path, phpFpmBinary: php.path, source: "Test")]
        try engine.serviceManager.start(instance: standalone, sites: [site], phpInstallations: phps)
        try engine.serviceManager.start(instance: linked, sites: [site], phpInstallations: phps)
        let plan = try XCTUnwrap(ServiceCatalog.uninstallPlan(for: .reverb, binary: binary(php.path), paths: paths))
        try engine.prepareForManagedServiceUninstall(plan)
        try engine.serviceManager.uninstall(plan: plan)
        XCTAssertFalse(engine.serviceManager.state(for: standalone.id).isRunning)
        XCTAssertTrue(engine.serviceManager.state(for: linked.id).isRunning)
        XCTAssertFalse(engine.serviceManager.isStandaloneReverbProvisioned())
        XCTAssertEqual(try String(contentsOf: php, encoding: .utf8), phpContents)
        XCTAssertEqual(try String(contentsOf: project, encoding: .utf8), "Project Reverb")
        XCTAssertEqual(try String(contentsOf: data, encoding: .utf8), "data")
        XCTAssertEqual(engine.config.managedServices.first { $0.id == standalone.id }?.autoStart, false)
        XCTAssertEqual(engine.config.managedServices.first { $0.id == linked.id }?.autoStart, true)
        XCTAssertNil(ServiceCatalog.uninstallPlan(for: .reverb, paths: paths))
    }

    func testUninstallRejectsChangedOrForgedTargetsAndOnlyRemovesOwnedSymlink() throws {
        let external = root.appendingPathComponent("external-rustfs")
        try write("keep external binary", to: external, executable: true)
        let local = paths.binDir.appendingPathComponent("rustfs")
        try FileManager.default.createSymbolicLink(at: local, withDestinationURL: external)
        let plan = try XCTUnwrap(ServiceCatalog.uninstallPlan(for: .rustfs, binary: binary(local.path), paths: paths))
        let manager = ManagedServiceManager(paths: paths)
        let forged = ServiceUninstallPlan(type: .rustfs, binary: binary(local.path), method: .removeBinary(path: external.path))
        XCTAssertThrowsError(try manager.uninstall(plan: forged))
        let differentManager = ManagedServiceManager(paths: HerdyPaths(rootDir: root.appendingPathComponent("other")))
        XCTAssertThrowsError(try differentManager.uninstall(plan: plan))
        try manager.uninstall(plan: plan)
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path))
        XCTAssertEqual(try String(contentsOf: external, encoding: .utf8), "keep external binary")
    }
}
