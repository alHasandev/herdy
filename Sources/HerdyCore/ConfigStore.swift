import Foundation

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

    public func load(createIfMissing: Bool = true) throws -> HerdyConfig {
        lock.lock()
        defer { lock.unlock() }

        if createIfMissing { try paths.ensureDirectories() }
        let url = paths.configFile
        guard FileManager.default.fileExists(atPath: url.path) else {
            let defaults = HerdyConfig()
            if createIfMissing { try saveLocked(defaults) }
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
