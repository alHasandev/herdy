import Darwin
import Foundation

extension Varlock {
    public enum SecretStorage: String, CaseIterable, Sendable {
        case keychain = "macOS Keychain"
        case encrypted = "Local encryption"
    }

    public enum SecretError: String, LocalizedError {
        case disabled = "Enable Varlock and secret management for this project first."
        case invalid = "Select a sensitive variable and enter a single-line value of 1–4096 bytes."
        case existing = "This variable already exists in .env.local. No entry was replaced."
        case file = "Cannot safely append to .env.local. Check permissions, file type and concurrent edits."
        case cli = "Varlock did not save the secret. Check the CLI version and local storage permissions."
        case orphan = "Keychain saved the item but the reference could not be written. Check the varlock service in Keychain Access."
        public var errorDescription: String? { rawValue }
    }

    static func isSecretKey(_ key: String) -> Bool {
        key.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]{0,127}/#) != nil
    }

    /// Add a new reference only. No raw value is passed in arguments, logs or config.
    public func addSecret(key: String, value: String, storage: SecretStorage, report: Report) throws {
        guard secretsEnabled, issue == nil, let executable else { throw SecretError.disabled }
        guard report.sensitiveKeys.contains(key), Self.isSecretKey(key),
              (1...4096).contains(value.utf8.count), !value.contains(where: \.isNewline),
              !value.utf8.contains(0) else { throw SecretError.invalid }

        let root = schema.deletingLastPathComponent()
        let file = root.appendingPathComponent(".env.local")
        try Self.checkFile(file, key: key, append: nil)
        let account = "herdy:\(UUID().uuidString):\(key)"
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = root
        // Do not forward the site’s environment overrides to the storage command.
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = environment["PATH"]
        process.environment = env
        process.arguments = storage == .encrypted ? ["encrypt"] :
            ["keychain", "set", key, "--service", "varlock", "--account", account]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try input.fileHandleForWriting.write(contentsOf: Data(value.utf8))
            try input.fileHandleForWriting.close()
            try process.run()
        } catch { throw SecretError.cli }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timeout)
        defer { timeout.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SecretError.cli }
        let ref: String
        switch storage {
        case .encrypted:
            ref = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let match = ref.wholeMatch(of: #/varlock\("local:([A-Za-z0-9+/]+=*)"\)/#),
                  let payload = Data(base64Encoded: String(match.1)), payload.count >= 64 else {
                throw SecretError.cli
            }
        case .keychain:
            ref = "keychain(service=\"varlock\", account=\"\(account)\")"
            guard String(decoding: data, as: UTF8.self).split(separator: "\n").contains(Substring("Ref: " + ref)) else {
                throw SecretError.cli
            }
        }
        do {
            try Self.checkFile(file, key: key, append: ref)
        } catch {
            if storage == .keychain { throw SecretError.orphan }
            throw error
        }
    }

    // Recheck under the file lock after any biometric prompt. Never follow a
    // symlink or truncate an existing file, even when CLI validation fails.
    private static func checkFile(_ url: URL, key: String, append ref: String?) throws {
        let flags = O_RDWR | O_APPEND | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let fd = open(url.path, flags | (ref == nil ? 0 : O_CREAT), 0o600)
        if fd == -1 && errno == ENOENT && ref == nil { return }
        guard fd >= 0 else { throw SecretError.file }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1, info.st_size <= 2_097_152,
              let bytes = try? file.readToEnd() ?? Data(),
              let text = String(data: bytes, encoding: .utf8) else { throw SecretError.file }
        if text.range(of: "(?m)^\\h*(?:export\\h+)?\(key)\\h*=", options: .regularExpression) != nil {
            throw SecretError.existing
        }
        guard let ref else { return }
        let separator = text.isEmpty || text.hasSuffix("\n") ? "" : "\n"
        do {
            try file.write(contentsOf: Data("\(separator)\(key)=\(ref)\n".utf8))
        } catch { throw SecretError.file }
    }
}
