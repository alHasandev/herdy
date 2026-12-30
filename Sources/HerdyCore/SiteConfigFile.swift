import Foundation

public struct SiteConfigFile {
    public let url: URL
    public let settings: SiteOverride
    private let original: Data?
    private let source: String
    private static let writeLock = NSLock()

    public init(projectPath: String) throws {
        try self.init(url: URL(fileURLWithPath: projectPath, isDirectory: true).appendingPathComponent("herdy.toml"))
    }

    private init(url: URL) throws {
        self.url = url
        do {
            original = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            original = nil
        }
        if let original, let text = String(data: original, encoding: .utf8) {
            source = text
        } else if original == nil {
            source = ""
        } else {
            throw ConfigError.invalidEncoding
        }
        settings = HerdyTomlParser.parse(source)
    }

    public func apiEndpoint(command: String?, webPort: Int, environment: [String: String]) -> URLComponents? {
        BunWebAPIPort.detect(
            in: url.deletingLastPathComponent(), command: command, webPort: webPort, environment: environment
        )?.url
    }

    public func saveWebAPI(_ pair: WebAPIScript) throws -> SiteConfigFile {
        try saveScript(name: "web-api", command: pair.web, port: pair.webPort, pair: pair)
    }

    public func saveScript(name: String, command: String, port: Int?) throws -> SiteConfigFile {
        try saveScript(name: name, command: command, port: port, pair: nil)
    }

    private func saveScript(name: String, command: String, port: Int?, pair: WebAPIScript?) throws -> SiteConfigFile {
        let lines = HerdyTomlParser.lines(in: source)
        let section = "scripts." + name
        guard name.range(of: #"^[A-Za-z0-9_-]{1,48}$"#, options: .regularExpression) != nil,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !command.contains("\0"), !command.hasPrefix("herdy:"),
              !lines.contains(where: { $0.header == section || ($0.section == "scripts" && $0.key == name) }),
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw ConfigError.scriptConflict
        }
        var updated = settings
        updated.command = "herdy:run " + name
        updated.port = port
        var table = "[\(section)]\nweb = \(quote(command))"
        if let pair {
            table += "\napi = \(quote(pair.api))\napi_port = \(pair.apiPort)"
        }
        return try save(updated, appending: table)
    }

    public func save(_ updated: SiteOverride) throws -> SiteConfigFile {
        try save(updated, appending: nil)
    }

    private func save(_ updated: SiteOverride, appending table: String?) throws -> SiteConfigFile {
        let originalValues = encodedSettings(settings)
        let updatedValues = encodedSettings(updated)
        let fields = HerdyTomlParser.Key.allCases.filter { originalValues[$0] != updatedValues[$0] }
        let oldEnv = settings.env ?? [:]
        let newEnv = updated.env ?? [:]
        let envKeys = Set(oldEnv.keys).union(newEnv.keys).filter { oldEnv[$0] != newEnv[$0] }.sorted()
        guard table != nil || !fields.isEmpty || !envKeys.isEmpty else { return self }

        if fields.contains(.port), let port = updated.port, !(1...65535).contains(port) {
            throw ConfigError.invalidPort
        }
        if fields.contains(.healthRoute), let route = updated.healthRoute, !SiteHealthChecker.isValidRoute(route) {
            throw ConfigError.invalidHealthRoute
        }
        for name in envKeys where newEnv[name] != nil {
            guard !name.isEmpty, !name.contains("="), !name.contains("\0"), !name.contains(where: \.isNewline),
                  newEnv[name]?.contains("\0") != true else { throw ConfigError.invalidVariable }
        }
        var content = try render(fields: fields, values: updatedValues, envKeys: envKeys, environment: newEnv)
        if let table {
            let newline = source.contains("\r\n") ? "\r\n" : "\n"
            content += newline + table.replacingOccurrences(of: "\n", with: newline) + newline
            guard let command = updated.command,
                  HerdyTomlParser.script(command, in: content) != nil,
                  content.utf8.count <= 524288 else {
                throw ConfigError.scriptConflict
            }
        }
        Self.writeLock.lock()
        defer { Self.writeLock.unlock() }
        guard try Self(url: url).original == original else { throw ConfigError.fileChanged }

        // Follow a project's existing symlink while preserving the link itself.
        try Data(content.utf8).write(to: url.resolvingSymlinksInPath(), options: .atomic)
        return try Self(url: url)
    }

    private func render(
        fields: [HerdyTomlParser.Key], values: [HerdyTomlParser.Key: String],
        envKeys: [String], environment: [String: String]
    ) throws -> String {
        let lines = HerdyTomlParser.lines(in: source)
        let newline = lines.first { !$0.ending.isEmpty }?.ending ?? "\n"
        var changed: [Int: String] = [:]
        var insertions: [Int: [String]] = [:]
        func keepComment(at index: Int) {
            let line = lines[index]
            changed[index] = line.commentStart.map {
                String(line.text.prefix(while: \.isWhitespace)) + line.text[$0...] + line.ending
            } ?? ""
        }
        func removeContinuation(after index: Int, key: String) throws {
            guard lines[index].startsMultilineValue else { return }
            guard key == HerdyTomlParser.Key.logFiles.rawValue, lines[index].multilineEnd == "]" else {
                throw ConfigError.multilineValue(key)
            }
            let continuation = lines[(index + 1)...].prefix(while: \.isContinuation)
            guard let last = continuation.last, last.text[..<(last.commentStart ?? last.text.endIndex)]
                .trimmingCharacters(in: .whitespaces).hasSuffix("]") else { throw ConfigError.multilineValue(key) }
            for index in continuation.indices { keepComment(at: index) }
        }
        func replace(_ matches: [Int], value: String?, insertion: Int, key: String) throws {
            if let last = matches.last, let value, let range = lines[last].valueRange {
                try removeContinuation(after: last, key: key)
                var text = lines[last].text
                text.replaceSubrange(range, with: value)
                changed[last] = text + lines[last].ending
            } else if let value {
                insertions[insertion, default: []].append("\(key) = \(value)")
            } else {
                for index in matches {
                    try removeContinuation(after: index, key: key)
                    keepComment(at: index)
                }
            }
        }

        let firstHeader = lines.firstIndex { $0.header != nil } ?? lines.endIndex
        for field in fields {
            let matches = (0..<firstHeader).filter { index in
                guard let name = lines[index].key else { return false }
                return HerdyTomlParser.Key(name) == field
            }
            try replace(matches, value: values[field], insertion: firstHeader, key: field.rawValue)
        }

        if !envKeys.isEmpty {
            let envHeader = lines.lastIndex { $0.header == "env" }
            let envEnd = envHeader.flatMap { header in
                lines[(header + 1)...].firstIndex { $0.header != nil }
            } ?? lines.endIndex
            if envHeader == nil, envKeys.contains(where: { environment[$0] != nil }) {
                insertions[envEnd, default: []].append("[env]")
            }
            for key in envKeys {
                let matches = lines.indices.filter { lines[$0].section == "env" && lines[$0].key == key }
                let encodedKey = key.range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) == nil ? quote(key) : key
                try replace(matches, value: environment[key].map(quote), insertion: envEnd, key: encodedKey)
            }
        }

        var result = ""
        for index in 0...lines.count {
            if let inserted = insertions[index] {
                if let last = result.last, !last.isNewline { result += newline }
                result += inserted.joined(separator: newline) + newline
            }
            if index < lines.count {
                let line = lines[index]
                result += changed[index] ?? (line.text + line.ending)
            }
        }
        return result
    }

    private func encodedSettings(_ settings: SiteOverride) -> [HerdyTomlParser.Key: String] {
        [
            .profile: settings.profile.map(quote),
            .clientDir: settings.clientDir.map(quote),
            .serverDir: settings.serverDir.map(quote),
            .webMode: settings.webMode.map(quote),
            .apiPrefix: settings.apiPrefix.map(quote),
            .database: settings.database.map(quote),
            .domain: settings.domain.map(quote),
            .healthRoute: settings.healthRoute.map(quote),
            .https: settings.https.map(String.init),
            .phpVersion: settings.phpVersion.map(quote),
            .packageManager: settings.packageManager.map { quote($0.rawValue) },
            .command: settings.command.map(quote),
            .port: settings.port.map(String.init),
            .documentRoot: settings.documentRoot.map(quote),
            .autoStart: settings.autoStart.map(String.init),
            .logFiles: settings.logFiles.map { "[" + $0.map(quote).joined(separator: ", ") + "]" }
        ].compactMapValues { $0 }
    }

    private func quote(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        // Encoding a Swift string cannot fail.
        return String(decoding: try! encoder.encode(value), as: UTF8.self)
    }

    private enum ConfigError: LocalizedError {
        case scriptConflict, invalidEncoding, invalidPort, invalidVariable, fileChanged, invalidHealthRoute
        case multilineValue(String)

        var errorDescription: String? {
            switch self {
            case .scriptConflict: return "Cannot save this script. Check the name, existing scripts and links in herdy.toml."
            case .invalidHealthRoute: return "Enter a health route starting with /, or leave it empty to disable checks."
            case .invalidEncoding: return "herdy.toml must use UTF-8 encoding."
            case .invalidPort: return "Enter a web port between 1 and 65535."
            case .invalidVariable: return "Enter a valid environment variable name and value."
            case .fileChanged: return "herdy.toml changed on disk. Reload the file before saving."
            case let .multilineValue(key): return "Edit the multiline value for \(key) directly in herdy.toml."
            }
        }
    }
}
