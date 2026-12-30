import Foundation

// Store only ownership metadata. Arguments and environments may contain credentials.
struct ManagedServiceRecord: Codable {
  let pid: Int32
  let start: UInt64
  let service: String
  let site: String?
  let directory: String

  static func startTime(_ pid: Int32) -> UInt64? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
      info.pbi_uid == getuid()
    else { return nil }
    return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
  }

  static func url(_ paths: HerdyPaths, _ pid: Int32) -> URL {
    paths.runDir.appendingPathComponent("managed-\(pid).json")
  }

  static func active(_ paths: HerdyPaths, _ pid: Int32) -> ManagedServiceRecord? {
    guard let data = try? Data(contentsOf: url(paths, pid)),
      let record = try? JSONDecoder().decode(Self.self, from: data),
      record.pid == pid, record.start == startTime(pid)
    else { return nil }
    return record
  }

  static func save(
    _ paths: HerdyPaths, pid: Int32, instance: ManagedServiceInstance, directory: String
  ) throws {
    guard let start = startTime(pid) else { return }
    let record = Self(
      pid: pid, start: start, service: instance.id, site: instance.linkedSiteID,
      directory: directory)
    try JSONEncoder().encode(record).write(to: url(paths, pid), options: .atomic)
  }
}
