import CryptoKit
import Darwin
import Foundation

// A short-lived transaction lock serializes updates. A separate lease stays open
// in the supervisor that launched the site, so a dead supervisor cannot retain ownership.
struct SiteProcessRegistry {
    struct Record: Codable {
        let siteID: String
        let generation: UUID
        var state: ProcessState
        var stopRequested = false
        var externalStopRequested: Bool?
        var externalStopError: String?
    }

    private let directory: URL

    init(paths: HerdyPaths) {
        directory = paths.runDir.appendingPathComponent("site-processes", isDirectory: true)
    }

    func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = try openLock(directory.appendingPathComponent("registry.lock"))
        defer { try? lock.close() }
        try acquire(lock, flags: LOCK_EX)
        return try body()
    }

    func claim(_ siteID: String) throws -> FileHandle? {
        let lock = try openLock(path(siteID, extension: "lock"))
        do {
            try acquire(lock, flags: LOCK_EX | LOCK_NB)
            return lock
        } catch let error as POSIXError where error.code == .EWOULDBLOCK {
            try? lock.close()
            return nil
        } catch {
            try? lock.close()
            throw error
        }
    }

    func read(_ siteID: String) throws -> Record? {
        try read(path(siteID, extension: "json"))
    }

    func write(_ record: Record) throws {
        try JSONEncoder().encode(record).write(to: path(record.siteID, extension: "json"), options: .atomic)
    }

    func state(for record: Record) throws -> ProcessState {
        switch record.state {
        case .starting, .running, .runningExternally:
            if let freeLease = try claim(record.siteID) {
                try? freeLease.close()
                return .stopped
            }
        case .stopped, .failed, .attachablePortConflict:
            break
        }
        return record.state
    }

    func allStates() throws -> [String: ProcessState] {
        var states: [String: ProcessState] = [:]
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where file.pathExtension == "json" {
            if let record = try read(file) {
                states[record.siteID] = try state(for: record)
            }
        }
        return states
    }

    private func read(_ file: URL) throws -> Record? {
        do {
            return try JSONDecoder().decode(Record.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func path(_ siteID: String, extension suffix: String) -> URL {
        let key = SHA256.hash(data: Data(siteID.precomposedStringWithCanonicalMapping.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(key).appendingPathExtension(suffix)
    }

    private func openLock(_ file: URL) throws -> FileHandle {
        let fd = Darwin.open(file.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func acquire(_ lock: FileHandle, flags: Int32) throws {
        while flock(lock.fileDescriptor, flags) != 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
