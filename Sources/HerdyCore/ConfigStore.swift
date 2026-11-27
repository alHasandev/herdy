import Foundation

public enum HerdyTomlParser {
    public static func parse(_ content: String) -> SiteOverride {
        var result = SiteOverride()
        var currentSection: String? = nil
        var envMap: [String: String] = [:]

        let lines = content.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = stripComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                continue
            }

            if line.hasPrefix("[") && line.hasSuffix("]") {
                let inner = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                currentSection = inner
                continue
            }

            guard let eqIndex = line.firstIndex(of: "=") else {
                continue
            }

            let rawKey = String(line[..<eqIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            let key = unquote(rawKey)
            let rawValue = String(line[line.index(after: eqIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)

            if currentSection == "env" {
                envMap[key] = unquote(rawValue)
                continue
            }

            if currentSection != nil {
                continue
            }

            switch key {
            case "domain":
                result.domain = unquote(rawValue)
            case "https":
                if let b = parseBool(rawValue) { result.https = b }
            case "php", "php_version", "phpVersion":
                result.phpVersion = unquote(rawValue)
            case "command", "cmd":
                result.command = unquote(rawValue)
            case "port":
                if let p = Int(unquote(rawValue)) { result.port = p }
            case "document_root", "documentRoot", "root":
                result.documentRoot = unquote(rawValue)
            case "auto_start", "autoStart":
                if let b = parseBool(rawValue) { result.autoStart = b }
            case "log_files", "logFiles":
                result.logFiles = parseStringList(rawValue)
            default:
                break
            }
        }

        if !envMap.isEmpty {
            result.env = envMap
        }
        return result
    }

    private static func stripComment(_ line: String) -> String {
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaped = false
        var output = ""

        for ch in line {
            if escaped {
                output.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inDoubleQuote {
                output.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" && !inSingleQuote {
                inDoubleQuote.toggle()
                output.append(ch)
                continue
            }
            if ch == "'" && !inDoubleQuote {
                inSingleQuote.toggle()
                output.append(ch)
                continue
            }
            if ch == "#" && !inSingleQuote && !inDoubleQuote {
                break
            }
            output.append(ch)
        }

        return output
    }

    private static func unquote(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2 {
            if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) ||
                (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
                return String(trimmed.dropFirst().dropLast())
            }
        }
        return trimmed
    }

    private static func parseBool(_ value: String) -> Bool? {
        switch unquote(value).lowercased() {
        case "true", "1", "yes": return true
        case "false", "0", "no": return false
        default: return nil
        }
    }

    private static func parseStringList(_ value: String) -> [String] {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let inner: String
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
            inner = String(trimmed.dropFirst().dropLast())
        } else {
            inner = trimmed
        }
        return inner
            .split(separator: ",")
            .map { unquote(String($0)) }
            .filter { !$0.isEmpty }
    }
}

public final class ConfigStore {
    public let paths: HerdyPaths
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let lock = NSLock()

    public init(paths: HerdyPaths = HerdyPaths()) {
        self.paths = paths
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    public func load() throws -> HerdyConfig {
        lock.lock()
        defer { lock.unlock() }

        try paths.ensureDirectories()
        let url = paths.configFile
        guard FileManager.default.fileExists(atPath: url.path) else {
            let defaults = HerdyConfig()
            try saveLocked(defaults)
            return defaults
        }

        let data = try Data(contentsOf: url)
        return try decoder.decode(HerdyConfig.self, from: data)
    }

    public func save(_ config: HerdyConfig) throws {
        lock.lock()
        defer { lock.unlock() }
        try saveLocked(config)
    }

    private func saveLocked(_ config: HerdyConfig) throws {
        try paths.ensureDirectories()
        let data = try encoder.encode(config)
        try data.write(to: paths.configFile, options: .atomic)
    }

    @discardableResult
    public func update(_ mutate: (inout HerdyConfig) -> Void) throws -> HerdyConfig {
        var config = try load()
        mutate(&config)
        try save(config)
        return config
    }

    public func park(path: String) throws -> HerdyConfig {
        let resolved = standardizePath(path)
        return try update { config in
            if !config.parkedPaths.contains(resolved) {
                config.parkedPaths.append(resolved)
            }
        }
    }

    public func unpark(path: String) throws -> HerdyConfig {
        let resolved = standardizePath(path)
        return try update { config in
            config.parkedPaths.removeAll { standardizePath($0) == resolved }
        }
    }

    public func link(name: String, path: String) throws -> HerdyConfig {
        let slug = ProjectDetector.sanitizeSlug(name)
        let resolved = standardizePath(path)
        return try update { config in
            config.linkedSites[slug] = resolved
        }
    }

    public func unlink(name: String) throws -> HerdyConfig {
        let slug = ProjectDetector.sanitizeSlug(name)
        return try update { config in
            config.linkedSites.removeValue(forKey: slug)
        }
    }

    public func setSiteOverride(siteName: String, mutate: (inout SiteOverride) -> Void) throws -> HerdyConfig {
        return try update { config in
            var override = config.siteOverrides[siteName] ?? SiteOverride()
            mutate(&override)
            if override.isEmpty {
                config.siteOverrides.removeValue(forKey: siteName)
            } else {
                config.siteOverrides[siteName] = override
            }
        }
    }

    public static func allocatePort(
        for siteName: String,
        basePort: Int,
        existingPorts: inout Set<Int>,
        preferredPort: Int? = nil
    ) -> Int {
        if let preferred = preferredPort, preferred > 0 {
            existingPorts.insert(preferred)
            return preferred
        }

        // Deterministic FNV-1a offset in [0, 799] so sites retain stable ports across scans
        var hash: UInt64 = 14695981039346656037
        for byte in siteName.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        var candidate = basePort + Int(hash % 800)
        while existingPorts.contains(candidate) {
            candidate += 1
            if candidate > 65000 {
                candidate = basePort
            }
        }
        existingPorts.insert(candidate)
        return candidate
    }

    private func standardizePath(_ path: String) -> String {
        URL(fileURLWithPath: NSString(string: path).expandingTildeInPath).standardizedFileURL.path
    }
}
