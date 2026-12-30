import Foundation

public struct ServiceFinding: Identifiable, Equatable, Sendable {
  public enum Action: String, Sendable {
    case stop = "Stop"
    case disable = "Disable Auto-start"
    case delete = "Delete Data"
    case remove = "Remove LaunchAgent"
  }
  public let name: String
  public let owner: String
  public var pid: Int32?
  public var endpoints: [String] = []
  public var path: String?
  public var review = false
  public var actions: [Action] = []
  public var managedID: String?
  var identity = ""
  var signalStart: UInt64?
  public var id: String { "\(name):\(pid ?? 0):\(path ?? ""):\(managedID ?? "")" }
}

public struct ServiceDiagnostics: Sendable {
  let paths: HerdyPaths
  let services: [ManagedServiceInstance]
  let states: [String: ProcessState]
  private var fm: FileManager { .default }
  static let label = "local.herdy.native-minio"
  var domain: String { "gui/\(getuid())" }

  public init(paths: HerdyPaths, services: [ManagedServiceInstance], states: [String: ProcessState])
  {
    self.paths = paths
    self.services = services
    self.states = states
  }

  struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }

  private func run(_ executable: String, _ args: [String], allowEmpty: Bool = false) throws
    -> String
  {
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: executable)
    task.arguments = args
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    try task.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0 || (allowEmpty && task.terminationStatus == 1) else {
      throw Failure(
        "Could not run \(task.executableURL!.lastPathComponent) (status \(task.terminationStatus)). Refresh and try again."
      )
    }
    return String(decoding: data, as: UTF8.self)
  }

  static func fields(_ output: String) -> [Int32: [String]] {
    var result: [Int32: [String]] = [:]
    var pid: Int32?
    for line in output.split(separator: "\n") {
      if line.first == "p" { pid = Int32(line.dropFirst()) }
      if line.first == "n", let pid {
        let value = String(line.dropFirst())
        if result[pid]?.contains(value) != true { result[pid, default: []].append(value) }
      }
    }
    return result
  }

  static func temporaryDB(_ path: String) -> Bool {
    path.range(of: #"^/private/tmp/lms-support\.[a-zA-Z0-9]{6}/db$"#, options: .regularExpression)
      != nil
  }

  // Foundation may shorten /private/tmp to /tmp even for an unlinked directory.
  private func canonicalPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  func safeDirectory(_ path: String) -> Bool {
    guard canonicalPath(path) == path,
      let attrs = try? fm.attributesOfItem(atPath: path),
      attrs[.type] as? FileAttributeType == .typeDirectory,
      attrs[.ownerAccountID] as? UInt32 == getuid()
    else { return false }
    return !services.filter { !$0.isRemote }.contains {
      let configured = ServiceCatalog.resolveDataDirectory(for: $0, paths: paths)
      let other = canonicalPath(configured) ?? configured
      return (other + "/").hasPrefix(path + "/") || (path + "/").hasPrefix(other + "/")
    }
  }

  private func fileIdentity(_ path: String) throws -> String {
    let attrs = try fm.attributesOfItem(atPath: path)
    guard let inode = attrs[.systemFileNumber] as? NSNumber,
      let date = attrs[.modificationDate] as? Date
    else {
      throw Failure("Could not verify file identity.")
    }
    return "\(inode)-\(date.timeIntervalSince1970)"
  }

  public func scan() throws -> [ServiceFinding] {
    let ps = try run("/bin/ps", ["-U", NSUserName(), "-o", "pid=,ppid=,lstart=,comm="])
    let ports = Self.fields(
      try run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpn"], allowEmpty: true))
    let jobs = try run("/bin/launchctl", ["list"]).split(separator: "\n").map {
      $0.split(separator: "\t")
    }
    let job = jobs.first { $0.last.map(String.init) == Self.label }
    let disabled = try run("/bin/launchctl", ["print-disabled", domain]).contains(
      "\"\(Self.label)\" => disabled")
    var result: [ServiceFinding] = []
    let tracked = Set(
      ((try? fm.contentsOfDirectory(atPath: paths.runDir.path)) ?? []).compactMap {
        file -> Int32? in
        guard file.hasPrefix("managed-"), file.hasSuffix(".json") else { return nil }
        return Int32(file.dropFirst(8).dropLast(5))
      })
    var candidates: [Int32: (String, String, String)] = [:]
    for line in ps.split(separator: "\n") {
      let parts = line.split(maxSplits: 7, whereSeparator: { $0.isWhitespace })
      guard parts.count == 8, let pid = Int32(parts[0]) else { continue }
      let binary = String(parts[7]).trimmingCharacters(in: .whitespaces)
      let name =
        binary.hasPrefix("php-fpm: master") ? "php-fpm" : (binary as NSString).lastPathComponent
      guard
        tracked.contains(pid) || ports[pid] != nil
          || [
            "postgres", "minio", "php-fpm", "redis-server", "mysqld", "mailpit", "caddy", "rustfs",
          ].contains(name)
      else { continue }
      candidates[pid] = (name, String(parts[1]), String(line))
    }
    let ids = candidates.keys.map(String.init).joined(separator: ",")
    let dirs =
      ids.isEmpty
      ? [:]
      : Self.fields(
        try run("/usr/sbin/lsof", ["-nP", "-a", "-p", ids, "-d", "cwd", "-Fpn"], allowEmpty: true))
    var hasMinio = false
    for (pid, (name, parent, identity)) in candidates {
      let cwd = dirs[pid]?.first
      let managed = services.first { states[$0.id] == .running(pid: pid) }
      let agent = jobs.first { $0.first.map(String.init) == String(pid) }?.last.map(String.init)
      var owner = agent ?? (parent == String(getpid()) ? "Herdy" : "External")
      var actions: [ServiceFinding.Action] = []
      var review = false
      var endpoints = ports[pid] ?? []
      var path = cwd
      if name == "minio" { hasMinio = true }
      if let managed {
        owner = "Managed · " + (managed.linkedSiteID ?? managed.name)
        path = ServiceCatalog.resolveDataDirectory(for: managed, paths: paths)
        actions = managed.autoStart ? [.stop, .disable] : [.stop]
      } else if agent == Self.label {
        owner = "Legacy Herdy LaunchAgent"
        actions = [.stop]
        review = true
      } else if tracked.contains(pid), let record = ManagedServiceRecord.active(paths, pid) {
        owner = "Previous Herdy session · " + (record.site ?? record.service)
        path = record.directory
        review = true
        if parent == "1", agent == nil { actions = [.stop] }
      } else if let cwd, cwd.hasPrefix(paths.rootDir.path + "/") {
        owner = "Herdy runtime"
        if cwd == paths.rootDir.appendingPathComponent("native-postgres/data").path {
          owner = "Herdy · Shared native PostgreSQL"
        }
        review = cwd.hasPrefix(paths.rootDir.path + "/services/") && parent == "1"
      }
      if name == "postgres", let cwd,
        let info = try? String(contentsOfFile: cwd + "/postmaster.pid", encoding: .utf8)
      {
        let lines = info.components(separatedBy: "\n")
        if lines.count > 5, lines[0] == String(pid) {
          if endpoints.isEmpty { endpoints = ["Unix socket · " + lines[3]] }
          if managed == nil && cwd.hasPrefix("/private/tmp/") {
            owner = "Temporary database · check clients"
            review = true
            if Self.temporaryDB(cwd), safeDirectory(cwd), agent == nil, parent == "1" {
              actions = [.stop]
            }
          }
        }
      }
      let signal = actions.contains(.stop) && managed == nil && agent != Self.label
      let start = signal ? ManagedServiceRecord.startTime(pid) : nil
      if signal && start == nil { actions.removeAll() }
      result.append(
        ServiceFinding(
          name: name, owner: owner, pid: pid, endpoints: endpoints.sorted(),
          path: path, review: review, actions: actions, managedID: managed?.id, identity: identity,
          signalStart: start))
    }
    for service in services
    where !service.isRemote && service.autoStart && states[service.id]?.isRunning != true {
      result.append(
        ServiceFinding(
          name: service.name, owner: "Managed · Auto-start enabled",
          path: ServiceCatalog.resolveDataDirectory(for: service, paths: paths),
          actions: [.disable], managedID: service.id))
    }
    let agents = NSHomeDirectory() + "/Library/LaunchAgents"
    let files = (try? fm.contentsOfDirectory(atPath: agents)) ?? []
    let labels = Set(files.filter { $0.hasSuffix(".plist") }.map { String($0.dropLast(6)) })
      .union(jobs.compactMap { $0.last.map(String.init) })
    for label in labels where label.hasPrefix("local.herdy.") && label != Self.label {
      let entry = jobs.first { $0.last.map(String.init) == label }
      let file = agents + "/" + label + ".plist"
      result.append(
        ServiceFinding(
          name: label, owner: entry == nil ? "Unloaded LaunchAgent" : "Loaded LaunchAgent",
          pid: entry?.first.flatMap { Int32($0) },
          path: files.contains(label + ".plist") ? file : nil, review: true))
    }
    let plist = NSHomeDirectory() + "/Library/LaunchAgents/" + Self.label + ".plist"
    if fm.fileExists(atPath: plist) || job != nil {
      let loaded = job != nil
      let status =
        (loaded ? "Loaded" : "Unloaded")
        + (disabled ? " · Auto-start disabled" : " · Auto-start enabled")
      var actions: [ServiceFinding.Action] = disabled ? [] : [.disable]
      if loaded && !result.contains(where: { $0.owner == "Legacy Herdy LaunchAgent" }) {
        actions.append(.stop)
      }
      if !loaded && disabled && !hasMinio,
        let data = fm.contents(atPath: plist),
        let contents = try? PropertyListSerialization.propertyList(from: data, format: nil)
          as? [String: Any],
        contents["Label"] as? String == Self.label
      {
        actions.append(.remove)
      }
      result.append(
        ServiceFinding(
          name: Self.label, owner: status, path: plist, review: true, actions: actions,
          identity: fm.fileExists(atPath: plist)
            ? try fileIdentity(plist) : String(job?.first ?? "-")))
    }
    let data = paths.rootDir.appendingPathComponent("native-s3/data").path
    if !hasMinio, job == nil, disabled || !fm.fileExists(atPath: plist), safeDirectory(data),
      fm.fileExists(atPath: data + "/.minio.sys")
    {
      result.append(
        ServiceFinding(
          name: "Legacy MinIO data", owner: "Stopped", path: data, review: true, actions: [.delete],
          identity: try fileIdentity(data)))
    }
    for folder in try fm.contentsOfDirectory(atPath: "/private/tmp")
    where folder.hasPrefix("lms-support.") {
      let path = "/private/tmp/" + folder + "/db"
      guard Self.temporaryDB(path), safeDirectory(path),
        !fm.fileExists(atPath: path + "/postmaster.pid"),
        fm.fileExists(atPath: path + "/PG_VERSION"),
        fm.fileExists(atPath: path + "/global/pg_control"),
        !result.contains(where: { $0.path == path })
      else { continue }
      result.append(
        ServiceFinding(
          name: "Temporary LMS database", owner: "Stopped", path: path, review: true,
          actions: [.delete], identity: try fileIdentity(path)))
    }
    return result.sorted { $0.review != $1.review ? $0.review : $0.id < $1.id }
  }

  public func perform(_ action: ServiceFinding.Action, on item: ServiceFinding) throws {
    guard item.managedID == nil, item.actions.contains(action), try scan().contains(item) else {
      throw Failure("Service changed. Refresh before continuing.")
    }
    switch action {
    case .disable:
      _ = try run("/bin/launchctl", ["disable", domain + "/" + Self.label])
    case .stop:
      if let start = item.signalStart, let pid = item.pid {
        guard ManagedServiceRecord.startTime(pid) == start, kill(pid, SIGTERM) == 0 else {
          throw Failure("Could not request shutdown.")
        }
      } else {
        _ = try run("/bin/launchctl", ["bootout", domain + "/" + Self.label])
      }
    case .delete, .remove:
      guard let path = item.path else { throw Failure("Missing cleanup path.") }
      let url = URL(fileURLWithPath: path)
      guard canonicalPath(path) == path, try fileIdentity(path) == item.identity
      else { throw Failure("Path changed.") }
      try fm.trashItem(at: url, resultingItemURL: nil)
    }
  }
}
