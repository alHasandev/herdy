import Foundation

public enum JavaScriptPackageManager: String, Codable, Sendable {
    case npm, pnpm, yarn, bun

    static func fromCommand(_ command: String?) -> Self? {
        guard let command else { return nil }
        var words = command.split(whereSeparator: { $0.isWhitespace })[...]
        if words.first == "cd", let separator = words.firstIndex(of: "&&") {
            words = words.suffix(from: words.index(after: separator))
        }
        for word in words {
            if word.contains("=") || word == "exec" || word == "env" || word == "/usr/bin/env" { continue }
            let executable = (String(word).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) as NSString).lastPathComponent
            switch executable {
            case "bunx": return .bun
            case "npx", "node": return .npm
            default: return Self(rawValue: executable)
            }
        }
        return nil
    }

    static func infer(manifest: [String: Any], exists: (String) -> Bool) -> Self {
        if let declaration = manifest["packageManager"] as? String,
           let manager = Self(rawValue: String(declaration.prefix { $0 != "@" })) {
            return manager
        }
        if exists("bun.lock") || exists("bun.lockb") || exists("bunfig.toml") { return .bun }
        if exists("pnpm-lock.yaml") { return .pnpm }
        if exists("yarn.lock") { return .yarn }
        return .npm
    }
}

public struct ProjectScript: Hashable, Identifiable, Sendable {
    public enum Source: String, CaseIterable, Sendable {
        case package = "package.json"
        case composer = "composer.json"
        case shell = "Shell Scripts"
    }

    public let name: String
    public let source: Source
    private let invocation: String?

    public var id: Self { self }

    public static func discover(in projectPath: String, managerOverride: JavaScriptPackageManager? = nil) -> [Self] {
        let directory = URL(fileURLWithPath: projectPath, isDirectory: true)
        return manifestScripts(.package, in: directory, managerOverride: managerOverride) + manifestScripts(.composer, in: directory)
            + shellScripts(in: directory)
    }

    private static func manifestScripts(_ source: Source, in directory: URL, managerOverride: JavaScriptPackageManager? = nil) -> [Self] {
        let url = directory.appendingPathComponent(source.rawValue).resolvingSymlinksInPath()
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let data = try? Data(contentsOf: url),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let scripts = object["scripts"] as? [String: Any] else { return [] }

        let invocation: String
        if source == .package {
            let manager = managerOverride ?? JavaScriptPackageManager.infer(manifest: object) {
                FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
            }
            invocation = "\(manager.rawValue) run"
        } else {
            invocation = "composer run-script"
        }

        return scripts.keys.sorted().compactMap { name in
            guard isNonblank(name), !name.hasPrefix("-"), !containsControlCharacters(name),
                  let value = scripts[name] else { return nil }
            if let command = value as? String, isNonblank(command) {
                return Self(name: name, source: source, invocation: invocation)
            }
            if source == .composer, let commands = value as? [String],
               !commands.isEmpty, commands.allSatisfy(isNonblank) {
                return Self(name: name, source: source, invocation: invocation)
            }
            return nil
        }
    }

    private static func shellScripts(in directory: URL) -> [Self] {
        let root = directory.resolvingSymlinksInPath()
        let prefix = root.path == "/" ? "/" : root.path + "/"
        let excludedDirectories: Set<String> = ["node_modules", "vendor", "build", "dist", "target"]
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let files = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var scripts: [Self] = []
        for case let file as URL in files {
            if Task.isCancelled { return [] }
            guard let properties = try? file.resourceValues(forKeys: keys) else { continue }
            if properties.isSymbolicLink == true
                || (properties.isDirectory == true && excludedDirectories.contains(file.lastPathComponent)) {
                files.skipDescendants()
                continue
            }
            guard properties.isRegularFile == true, file.pathExtension == "sh" else { continue }
            let path = file.resolvingSymlinksInPath().path
            guard path.hasPrefix(prefix) else { continue }
            let name = String(path.dropFirst(prefix.count))
            guard !containsControlCharacters(name) else { continue }
            scripts.append(Self(name: name, source: .shell, invocation: nil))
        }
        return scripts.sorted { $0.name < $1.name }
    }

    public func terminalCommand(in projectPath: String, managerOverride: JavaScriptPackageManager? = nil) throws -> String {
        guard projectPath.hasPrefix("/"), !Self.containsControlCharacters(projectPath) else {
            throw LaunchError.invalidPath
        }
        let directory = URL(fileURLWithPath: projectPath, isDirectory: true)
        let command: String
        if let invocation {
            guard Self.manifestScripts(source, in: directory, managerOverride: managerOverride).contains(self) else { throw LaunchError.scriptChanged }
            command = "\(invocation) \(Self.shellQuote(name))"
        } else {
            let file = directory.resolvingSymlinksInPath().appendingPathComponent(name)
            guard file.resolvingSymlinksInPath().path == file.path,
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw LaunchError.scriptChanged
            }
            let fileArgument = Self.shellQuote("./" + name)
            command = FileManager.default.isExecutableFile(atPath: file.path) ? fileArgument : "bash \(fileArgument)"
        }
        return "cd -- \(Self.shellQuote(projectPath)) && \(command)"
    }

    private static func isNonblank(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func containsControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    private static func shellQuote(_ value: String) -> String {
        var quoted = "'"
        for character in value {
            if character == "'" || character == "\\" {
                quoted += "'\\\(character)'"
            } else {
                quoted.append(character)
            }
        }
        return quoted + "'"
    }

    private enum LaunchError: LocalizedError {
        case invalidPath
        case scriptChanged

        var errorDescription: String? {
            switch self {
            case .invalidPath:
                return "The project path cannot be passed to Terminal."
            case .scriptChanged:
                return "The script or its runner changed. Refresh the site and choose the script again."
            }
        }
    }
}
