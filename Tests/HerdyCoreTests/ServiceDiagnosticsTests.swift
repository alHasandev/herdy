import XCTest

@testable import HerdyCore

final class ServiceDiagnosticsTests: XCTestCase {
  func testEndpointsGroupedWithoutDuplicateSockets() {
    let fields = ServiceDiagnostics.fields(
      "p42\nf1\nn*:9000\nf2\nn*:9000\nn*:9001\np55\nn/tmp/one two")
    XCTAssertEqual(fields, [42: ["*:9000", "*:9001"], 55: ["/tmp/one two"]])
  }

  func testTemporaryScope() {
    XCTAssertTrue(ServiceDiagnostics.temporaryDB("/private/tmp/lms-support.c0jCgq/db"))
    for path in [
      "/private/tmp/lms-support.c0jCgq/db/other", "/private/tmp/other/db",
      "/opt/homebrew/var/postgresql@18",
    ] {
      XCTAssertFalse(ServiceDiagnostics.temporaryDB(path))
    }
  }

  func testLiveScan() throws {
    guard ProcessInfo.processInfo.environment["HERDY_TEST_DIAGNOSTICS"] == "1" else {
      throw XCTSkip("Optional local scan")
    }
    let scanner = ServiceDiagnostics(paths: HerdyPaths(), services: [], states: [:])
    let rows = try scanner.scan()
    print(
      "Diagnostics:",
      rows.filter { ["postgres", "local.herdy.native-minio"].contains($0.name) }.map {
        ($0.name, $0.owner, $0.endpoints, $0.actions)
      })
    XCTAssertEqual(rows.count, Set(rows.map(\.id)).count)
    XCTAssertTrue(rows.allSatisfy { $0.review || $0.actions.isEmpty })
  }
}

extension ServiceDiagnosticsTests {
  func testRegistryRejectsReusedPIDAndDoesNotSaveSecrets() throws {
    let paths = HerdyPaths(
      rootDir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    try paths.ensureDirectories()
    defer { try? FileManager.default.removeItem(at: paths.rootDir) }
    let service = ManagedServiceInstance(
      id: "demo", type: .minio, name: "Demo", port: 9000,
      linkedSiteID: "project", settings: ["password": "never-record-this"])
    let pid = getpid()
    try ManagedServiceRecord.save(paths, pid: pid, instance: service, directory: paths.rootDir.path)
    let file = ManagedServiceRecord.url(paths, pid)
    XCTAssertEqual(ManagedServiceRecord.active(paths, pid)?.site, "project")
    XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("never-record-this"))
    let stale = ManagedServiceRecord(pid: pid, start: 1, service: "demo", site: nil, directory: "/")
    try JSONEncoder().encode(stale).write(to: file)
    XCTAssertNil(ManagedServiceRecord.active(paths, pid))
  }

  func testCleanupRejectsLinksAndConfiguredData() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(
      UUID().uuidString)
    let paths = HerdyPaths(rootDir: root)
    try paths.ensureDirectories()
    defer { try? fm.removeItem(at: root) }
    let link = root.appendingPathComponent("link")
    try fm.createSymbolicLink(at: link, withDestinationURL: paths.logsDir)
    let service = ManagedServiceInstance(
      id: "demo", type: .minio, name: "Demo", port: 9000, customDataDirectory: paths.runDir.path)
    let scanner = ServiceDiagnostics(paths: paths, services: [service], states: [:])
    XCTAssertTrue(scanner.safeDirectory(paths.logsDir.path))
    XCTAssertFalse(scanner.safeDirectory(root.path))
    XCTAssertFalse(scanner.safeDirectory(paths.runDir.path))
    XCTAssertFalse(scanner.safeDirectory(link.path))
  }
}

extension ServiceDiagnosticsTests {
  func testSocketOnlyTemporaryServer() throws {
    guard ProcessInfo.processInfo.environment["HERDY_TEST_DIAGNOSTICS"] == "1",
      let bin = NativeStack.pgDirs.first(where: {
        FileManager.default.isExecutableFile(atPath: $0 + "/pg_ctl")
      })
    else { throw XCTSkip("Requires local PostgreSQL binaries") }
    let fm = FileManager.default
    let root = "/private/tmp/lms-support." + UUID().uuidString.prefix(6)
    try fm.createDirectory(
      atPath: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let db = root + "/db"
    func run(_ command: String, _ args: [String]) throws {
      let task = Process()
      task.executableURL = URL(fileURLWithPath: bin + "/" + command)
      task.arguments = ["-D", db] + args
      task.standardOutput = FileHandle.nullDevice
      try task.run()
      task.waitUntilExit()
      if task.terminationStatus != 0 { throw ServiceDiagnostics.Failure(command + " failed") }
    }
    defer {
      if fm.fileExists(atPath: db + "/postmaster.pid") {
        try? run("pg_ctl", ["-m", "fast", "-w", "stop"])
      }
      if !fm.fileExists(atPath: db + "/postmaster.pid") { try? fm.removeItem(atPath: root) }
    }
    try run("initdb", ["--locale=C", "--auth-local=trust", "--auth-host=reject"])
    try run("pg_ctl", ["-l", root + "/log", "-o", "-h '' -k " + root + " -p 56689", "-w", "start"])
    let scanner = ServiceDiagnostics(
      paths: HerdyPaths(rootDir: URL(fileURLWithPath: root)), services: [], states: [:])
    let item = try XCTUnwrap(scanner.scan().first { $0.path == db })
    XCTAssertEqual(item.endpoints, ["Unix socket · 56689"])
    XCTAssertEqual(item.actions, [.stop])
    XCTAssertThrowsError(try scanner.perform(.delete, on: item))
    try scanner.perform(.stop, on: item)
    for _ in 0..<50 where fm.fileExists(atPath: db + "/postmaster.pid") { usleep(100_000) }
    let stopped = try XCTUnwrap(scanner.scan().first { $0.path == db })
    XCTAssertEqual(stopped.actions, [.delete])
    XCTAssertThrowsError(try scanner.perform(.stop, on: item))
  }
}
