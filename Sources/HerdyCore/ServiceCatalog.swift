import Foundation

public enum ServiceInstallStrategy: Equatable, Sendable {
    case homebrew(formula: String, tap: String?)
    case githubRelease(repo: String, binaryName: String)
    case composerReverb
    case remote
}

public struct ServiceBinaryVersion: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(version):\(executablePath)" }
    public let version: String
    public let executablePath: String
    public let binDir: String
    public let source: String

    public init(version: String, executablePath: String, binDir: String, source: String) {
        self.version = version
        self.executablePath = executablePath
        self.binDir = binDir
        self.source = source
    }
}

public struct ServiceAvailability: Identifiable, Equatable, Sendable {
    public var id: ManagedServiceType { type }
    public let type: ManagedServiceType
    public let installed: Bool
    public let versions: [ServiceBinaryVersion]
    public let installStrategy: ServiceInstallStrategy

    public var primaryPath: String? {
        versions.first?.executablePath
    }
}

public struct DiscoveredDataDirectory: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { path }
    public let type: ManagedServiceType
    public let path: String
    public let label: String
    public let source: String
    public let versionHint: String?
    public let isInitialized: Bool

    public init(
        type: ManagedServiceType,
        path: String,
        label: String,
        source: String,
        versionHint: String? = nil,
        isInitialized: Bool = true
    ) {
        self.type = type
        self.path = path
        self.label = label
        self.source = source
        self.versionHint = versionHint
        self.isInitialized = isInitialized
    }
}

public enum ServiceCatalog {
    public static func defaultServiceType(
        for category: ManagedServiceCategory?,
        availability: [ManagedServiceType: ServiceAvailability] = [:]
    ) -> ManagedServiceType {
        guard let category else { return .mysql }
        if let installed = category.serviceTypes.first(where: { !$0.isRemote && availability[$0]?.installed == true }) {
            return installed
        }
        return category.defaultServiceType
    }

    public static func installStrategy(for type: ManagedServiceType) -> ServiceInstallStrategy {
        switch type {
        case .mysql:
            return .homebrew(formula: "mysql", tap: nil)
        case .postgresql:
            return .homebrew(formula: "postgresql@16", tap: nil)
        case .redis:
            return .homebrew(formula: "redis", tap: nil)
        case .reverb:
            return .composerReverb
        case .centrifugo:
            return .homebrew(formula: "centrifugal/centrifugo/centrifugo", tap: "centrifugal/centrifugo")
        case .meilisearch:
            return .homebrew(formula: "meilisearch", tap: nil)
        case .typesense:
            return .homebrew(formula: "typesense/tap/typesense-server", tap: "typesense/tap")
        case .minio:
            return .homebrew(formula: "minio", tap: nil)
        case .rustfs:
            return .githubRelease(repo: "rustfs/rustfs", binaryName: "rustfs")
        case .remoteS3:
            return .remote
        }
    }

    public static func description(for type: ManagedServiceType) -> String {
        switch type {
        case .mysql: return "MySQL relational database with isolated data directory & socket"
        case .postgresql: return "PostgreSQL relational database (supports multi-version Homebrew)"
        case .redis: return "In-memory cache, session store, and Laravel queue backend"
        case .reverb: return "Laravel Reverb WebSocket server (project-linked or standalone shared)"
        case .centrifugo: return "High-performance language-agnostic realtime messaging server"
        case .meilisearch: return "Fast typo-tolerant search engine with built-in web dashboard"
        case .typesense: return "Open-source instant search engine with CORS enabled"
        case .minio: return "S3-compatible object storage with Web Console"
        case .rustfs: return "Rust-based S3-compatible object storage with built-in Console"
        case .remoteS3: return "Online/cloud S3-compatible storage (AWS S3, Cloudflare R2, Spaces, B2, Wasabi, Supabase, or remote MinIO)"
        }
    }

    public static func defaultSettings(for type: ManagedServiceType, instanceID: String) -> [String: String] {
        switch type {
        case .mysql:
            return ["dbUser": "root", "dbPassword": "", "dbName": "herdy"]
        case .postgresql:
            return ["dbUser": "postgres", "dbPassword": "", "dbName": "postgres"]
        case .redis:
            return [:]
        case .reverb:
            return [
                "appId": "herdy-app",
                "appKey": "herdy-key-\(instanceID.prefix(6))",
                "appSecret": "herdy-secret-\(UUID().uuidString.prefix(12).lowercased())"
            ]
        case .centrifugo:
            return [
                "apiKey": "herdy-centrifugo-api-\(UUID().uuidString.prefix(8).lowercased())",
                "tokenSecret": "herdy-centrifugo-secret-\(UUID().uuidString.prefix(12).lowercased())",
                "adminPassword": "herdy"
            ]
        case .meilisearch:
            return ["masterKey": "herdy-meili-key"]
        case .typesense:
            return ["apiKey": "herdy-typesense-key"]
        case .minio:
            return ["accessKey": "minioadmin", "secretKey": "minioadmin"]
        case .rustfs:
            return ["accessKey": "rustfsadmin", "secretKey": "rustfsadmin"]
        case .remoteS3:
            return [
                "provider": RemoteStorageProvider.cloudflareR2.rawValue,
                "endpoint": "",
                "region": RemoteStorageProvider.cloudflareR2.defaultRegion,
                "bucket": "",
                "accessKey": "",
                "secretKey": "",
                "publicURL": "",
                "consoleURL": "",
                "usePathStyle": "false"
            ]
        }
    }

    public static func makeInstance(
        type: ManagedServiceType,
        name: String? = nil,
        version: String? = nil,
        port: Int? = nil,
        consolePort: Int? = nil,
        autoStart: Bool = false,
        linkedSiteID: String? = nil,
        reverbMode: String? = nil,
        customDataDirectory: String? = nil,
        settingsOverrides: [String: String] = [:],
        existingInstances: [ManagedServiceInstance] = []
    ) -> ManagedServiceInstance {
        if type.isRemote {
            var settings = defaultSettings(for: type, instanceID: "")
            for (key, value) in settingsOverrides {
                settings[key] = value
            }
            if let endpoint = settings["endpoint"] {
                settings["endpoint"] = RemoteStorageClient.normalizeEndpoint(endpoint)
            }
            if let publicURL = settings["publicURL"] {
                settings["publicURL"] = publicURL.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let consoleURL = settings["consoleURL"] {
                settings["consoleURL"] = consoleURL.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let provider = settings["provider"].flatMap(RemoteStorageProvider.init(rawValue:)) ?? .customS3
            let bucket = (settings["bucket"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            let rawSlug = ProjectDetector.sanitizeSlug(name ?? provider.rawValue)
            let baseSlug = rawSlug.isEmpty ? "remote-s3" : rawSlug
            var candidateID = baseSlug
            var suffix = 2
            while existingInstances.contains(where: { $0.id == candidateID }) {
                candidateID = "\(baseSlug)-\(suffix)"
                suffix += 1
            }

            let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let cleanName: String
            if !trimmedName.isEmpty {
                cleanName = trimmedName
            } else if !bucket.isEmpty {
                cleanName = "\(provider.displayName) (\(bucket))"
            } else {
                cleanName = provider.displayName
            }

            return ManagedServiceInstance(
                id: candidateID,
                type: type,
                name: cleanName,
                version: nil,
                port: 0,
                consolePort: nil,
                autoStart: false,
                linkedSiteID: nil,
                reverbMode: nil,
                customDataDirectory: nil,
                settings: settings
            )
        }

        let usedPorts = Set(
            existingInstances
                .filter { !$0.isRemote && $0.port > 0 }
                .flatMap { [$0.port, $0.consolePort].compactMap { $0 } }
        )

        var chosenPort = port ?? type.defaultPort
        while usedPorts.contains(chosenPort) {
            chosenPort += 1
        }

        var chosenConsole = consolePort ?? type.defaultConsolePort
        if var c = chosenConsole {
            while usedPorts.contains(c) || c == chosenPort {
                c += 1
            }
            chosenConsole = c
        }

        let slugBase = ProjectDetector.sanitizeSlug(name ?? type.rawValue)
        let id = "\(slugBase)-\(chosenPort)"
        let cleanName = (name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? name!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "\(type.displayName)\(version.map { " \($0)" } ?? "") (:\(chosenPort))"

        var settings = defaultSettings(for: type, instanceID: id)
        for (key, value) in settingsOverrides {
            settings[key] = value
        }

        let trimmedDataDir = customDataDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCustomDir = (trimmedDataDir?.isEmpty == false) ? trimmedDataDir : nil

        return ManagedServiceInstance(
            id: id,
            type: type,
            name: cleanName,
            version: version,
            port: chosenPort,
            consolePort: chosenConsole,
            autoStart: autoStart,
            linkedSiteID: linkedSiteID,
            reverbMode: type == .reverb ? (reverbMode ?? (linkedSiteID != nil ? "project" : "standalone")) : nil,
            customDataDirectory: resolvedCustomDir,
            settings: settings
        )
    }

    public static func resolveDataDirectory(
        for instance: ManagedServiceInstance,
        paths: HerdyPaths = HerdyPaths()
    ) -> String {
        if let custom = instance.customDataDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            let expanded = NSString(string: custom).expandingTildeInPath
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }
        return paths.serviceDataDir(for: instance.id).path
    }

    public static func isDataDirectoryInitialized(type: ManagedServiceType, path: String) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        switch type {
        case .mysql:
            return ["mysql", "mysql.ibd", "ibdata1", "auto.cnf"].contains { marker in
                fm.fileExists(atPath: (path as NSString).appendingPathComponent(marker))
            }
        case .postgresql:
            return fm.fileExists(atPath: (path as NSString).appendingPathComponent("PG_VERSION"))
        case .redis:
            return true
        default:
            return false
        }
    }

    public static func discoverExistingDataDirectories(
        for type: ManagedServiceType,
        varRoots: [String]? = nil,
        homeDir: String? = nil
    ) -> [DiscoveredDataDirectory] {
        let fm = FileManager.default
        let roots = varRoots ?? ["/opt/homebrew/var", "/usr/local/var"]
        let home = homeDir ?? NSHomeDirectory()
        var results: [DiscoveredDataDirectory] = []
        var seenPaths = Set<String>()

        func appendIfValid(path: String, label: String, source: String, versionHint: String? = nil) {
            let expanded = NSString(string: path).expandingTildeInPath
            let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
            let resolved = URL(fileURLWithPath: standardized).resolvingSymlinksInPath().path
            guard seenPaths.insert(resolved).inserted else { return }
            guard isDataDirectoryInitialized(type: type, path: standardized) else { return }
            results.append(DiscoveredDataDirectory(
                type: type,
                path: standardized,
                label: label,
                source: source,
                versionHint: versionHint,
                isInitialized: true
            ))
        }

        switch type {
        case .mysql:
            for root in roots {
                if let entries = try? fm.contentsOfDirectory(atPath: root) {
                    for entry in entries.sorted() where entry == "mysql" || entry.hasPrefix("mysql@") {
                        let candidate = (root as NSString).appendingPathComponent(entry)
                        let label = entry == "mysql" ? "Homebrew MySQL" : "Homebrew \(entry)"
                        let ver = entry.hasPrefix("mysql@") ? String(entry.dropFirst("mysql@".count)) : nil
                        appendIfValid(path: candidate, label: label, source: "Homebrew", versionHint: ver)
                    }
                }
            }
            appendIfValid(path: "/usr/local/mysql/data", label: "Official MySQL", source: "MySQL Installer")
            for candidate in ["/Applications/MAMP/db/mysql80", "/Applications/MAMP/db/mysql57", "/Applications/MAMP/db/mysql"] {
                appendIfValid(path: candidate, label: "MAMP MySQL", source: "MAMP")
            }

        case .postgresql:
            func pgVersionHint(at dirPath: String) -> String? {
                let pgVerPath = (dirPath as NSString).appendingPathComponent("PG_VERSION")
                guard let raw = try? String(contentsOfFile: pgVerPath, encoding: .utf8) else { return nil }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }

            for root in roots {
                if let entries = try? fm.contentsOfDirectory(atPath: root) {
                    for entry in entries.sorted().reversed()
                        where entry == "postgres" || entry == "postgresql" || entry.hasPrefix("postgresql@") {
                        let candidate = (root as NSString).appendingPathComponent(entry)
                        let hint = pgVersionHint(at: candidate)
                        let label = entry.hasPrefix("postgresql@") ? "Homebrew \(entry)" : "Homebrew PostgreSQL"
                        appendIfValid(path: candidate, label: label, source: "Homebrew", versionHint: hint)
                    }
                }
            }

            let pgAppRoot = (home as NSString).appendingPathComponent("Library/Application Support/Postgres")
            if let entries = try? fm.contentsOfDirectory(atPath: pgAppRoot) {
                for entry in entries.sorted().reversed() where entry.hasPrefix("var-") {
                    let candidate = (pgAppRoot as NSString).appendingPathComponent(entry)
                    let hint = pgVersionHint(at: candidate) ?? String(entry.dropFirst("var-".count))
                    appendIfValid(path: candidate, label: "Postgres.app (\(entry))", source: "Postgres.app", versionHint: hint)
                }
            }

            if let entries = try? fm.contentsOfDirectory(atPath: "/Library/PostgreSQL") {
                for entry in entries.sorted().reversed() {
                    let candidate = "/Library/PostgreSQL/\(entry)/data"
                    let hint = pgVersionHint(at: candidate) ?? entry
                    appendIfValid(path: candidate, label: "PostgreSQL \(entry)", source: "PostgreSQL Installer", versionHint: hint)
                }
            }

        case .redis:
            for root in roots {
                let candidate = (root as NSString).appendingPathComponent("db/redis")
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: candidate, isDirectory: &isDir), isDir.boolValue {
                    appendIfValid(path: candidate, label: "Homebrew Redis", source: "Homebrew")
                }
            }

        default:
            break
        }

        return results
    }

    public static func discoverAllAvailability(
        paths: HerdyPaths = HerdyPaths(),
        phpInstallations: [PHPInstallation] = []
    ) -> [ManagedServiceType: ServiceAvailability] {
        var result: [ManagedServiceType: ServiceAvailability] = [:]
        for type in ManagedServiceType.allCases {
            if type.isRemote {
                result[type] = ServiceAvailability(
                    type: type,
                    installed: true,
                    versions: [],
                    installStrategy: .remote
                )
            } else {
                let versions = discoverVersions(for: type, paths: paths, phpInstallations: phpInstallations)
                result[type] = ServiceAvailability(
                    type: type,
                    installed: !versions.isEmpty,
                    versions: versions,
                    installStrategy: installStrategy(for: type)
                )
            }
        }
        return result
    }

    public static func discoverVersions(
        for type: ManagedServiceType,
        paths: HerdyPaths = HerdyPaths(),
        phpInstallations: [PHPInstallation] = []
    ) -> [ServiceBinaryVersion] {
        let fm = FileManager.default
        let optRoots = ["/opt/homebrew/opt", "/usr/local/opt"]
        var discovered: [ServiceBinaryVersion] = []
        var seenPaths = Set<String>()

        func addIfExecutable(version: String, path: String, source: String) {
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            guard fm.isExecutableFile(atPath: path), seenPaths.insert(resolved).inserted else { return }
            let binDir = (path as NSString).deletingLastPathComponent
            let locationSource = URL(fileURLWithPath: binDir).standardizedFileURL == paths.binDir.standardizedFileURL
                ? "Herdy Bin" : source
            discovered.append(ServiceBinaryVersion(version: version, executablePath: path, binDir: binDir, source: locationSource))
        }

        switch type {
        case .mysql:
            for root in optRoots {
                if let entries = try? fm.contentsOfDirectory(atPath: root) {
                    for entry in entries.sorted().reversed() where entry == "mysql" || entry.hasPrefix("mysql@") {
                        let bin = (root as NSString).appendingPathComponent("\(entry)/bin/mysqld")
                        let ver = entry == "mysql" ? "latest" : String(entry.dropFirst("mysql@".count))
                        addIfExecutable(version: ver, path: bin, source: "Homebrew (\(entry))")
                    }
                }
            }
            addIfExecutable(version: "system", path: "/opt/homebrew/bin/mysqld", source: "Homebrew")
            addIfExecutable(version: "system", path: "/usr/local/bin/mysqld", source: "Homebrew")

        case .postgresql:
            for root in optRoots {
                if let entries = try? fm.contentsOfDirectory(atPath: root) {
                    for entry in entries.sorted().reversed() where entry == "postgresql" || entry.hasPrefix("postgresql@") {
                        let bin = (root as NSString).appendingPathComponent("\(entry)/bin/postgres")
                        let ver = entry == "postgresql" ? "latest" : String(entry.dropFirst("postgresql@".count))
                        addIfExecutable(version: ver, path: bin, source: "Homebrew (\(entry))")
                    }
                }
            }
            addIfExecutable(version: "system", path: "/opt/homebrew/bin/postgres", source: "Homebrew")
            addIfExecutable(version: "system", path: "/usr/local/bin/postgres", source: "Homebrew")

        case .redis:
            for root in optRoots {
                if let entries = try? fm.contentsOfDirectory(atPath: root) {
                    for entry in entries.sorted().reversed() where entry == "redis" || entry.hasPrefix("redis@") {
                        let bin = (root as NSString).appendingPathComponent("\(entry)/bin/redis-server")
                        let ver = entry == "redis" ? "latest" : String(entry.dropFirst("redis@".count))
                        addIfExecutable(version: ver, path: bin, source: "Homebrew (\(entry))")
                    }
                }
            }
            addIfExecutable(version: "default", path: "/opt/homebrew/bin/redis-server", source: "Homebrew")
            addIfExecutable(version: "default", path: "/usr/local/bin/redis-server", source: "Homebrew")

        case .reverb:
            for php in phpInstallations {
                addIfExecutable(version: php.version, path: php.phpBinary, source: "PHP \(php.version)")
            }

        case .centrifugo:
            for candidate in [
                paths.binDir.appendingPathComponent("centrifugo").path,
                "/opt/homebrew/bin/centrifugo",
                "/usr/local/bin/centrifugo"
            ] {
                addIfExecutable(version: "default", path: candidate, source: "Homebrew")
            }

        case .meilisearch:
            for candidate in [
                paths.binDir.appendingPathComponent("meilisearch").path,
                "/opt/homebrew/bin/meilisearch",
                "/usr/local/bin/meilisearch"
            ] {
                addIfExecutable(version: "default", path: candidate, source: "Homebrew")
            }

        case .typesense:
            for candidate in [
                paths.binDir.appendingPathComponent("typesense-server").path,
                "/opt/homebrew/bin/typesense-server",
                "/usr/local/bin/typesense-server"
            ] {
                addIfExecutable(version: "default", path: candidate, source: "Homebrew")
            }

        case .minio:
            for candidate in [
                paths.binDir.appendingPathComponent("minio").path,
                "/opt/homebrew/bin/minio",
                "/usr/local/bin/minio"
            ] {
                addIfExecutable(version: "default", path: candidate, source: "Homebrew")
            }

        case .rustfs:
            for candidate in [
                paths.binDir.appendingPathComponent("rustfs").path,
                "/opt/homebrew/bin/rustfs",
                "/usr/local/bin/rustfs"
            ] {
                addIfExecutable(version: "default", path: candidate, source: candidate.contains("/Herdy/") ? "Herdy Bin" : "System")
            }

        case .remoteS3:
            return []
        }

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"], discovered.isEmpty {
            let binaryName: String? = switch type {
            case .mysql: "mysqld"
            case .postgresql: "postgres"
            case .redis: "redis-server"
            case .reverb: nil
            case .centrifugo: "centrifugo"
            case .meilisearch: "meilisearch"
            case .typesense: "typesense-server"
            case .minio: "minio"
            case .rustfs: "rustfs"
            case .remoteS3: nil
            }
            if let binaryName {
                for dir in pathEnv.split(separator: ":") {
                    let p = (String(dir) as NSString).appendingPathComponent(binaryName)
                    addIfExecutable(version: "path", path: p, source: "PATH")
                }
            }
        }

        return discovered
    }

    public static func webUIURL(for instance: ManagedServiceInstance) -> String? {
        switch instance.type {
        case .minio, .rustfs:
            let cPort = instance.consolePort ?? instance.type.defaultConsolePort ?? (instance.port + 1)
            return "http://127.0.0.1:\(cPort)"
        case .meilisearch, .centrifugo:
            return "http://127.0.0.1:\(instance.port)"
        case .remoteS3:
            return instance.remoteConsoleURL
        default:
            return nil
        }
    }

    public static func cliCommand(for instance: ManagedServiceInstance, paths: HerdyPaths = HerdyPaths()) -> String? {
        switch instance.type {
        case .mysql:
            let sock = paths.runDir.appendingPathComponent("mysql-\(instance.id).sock").path
            let user = instance.settings["dbUser"] ?? "root"
            return "mysql --protocol=tcp -h 127.0.0.1 -P \(instance.port) -u \(user) || mysql -S \"\(sock)\" -u \(user)"
        case .postgresql:
            let user = instance.settings["dbUser"] ?? "postgres"
            let db = instance.settings["dbName"] ?? "postgres"
            return "psql -h 127.0.0.1 -p \(instance.port) -U \(user) -d \(db)"
        case .redis:
            return "redis-cli -h 127.0.0.1 -p \(instance.port)"
        default:
            return nil
        }
    }

    public static func envSnippet(for instance: ManagedServiceInstance) -> String {
        switch instance.type {
        case .mysql:
            let user = instance.settings["dbUser"] ?? "root"
            let pass = instance.settings["dbPassword"] ?? ""
            let db = instance.settings["dbName"] ?? "laravel"
            return """
            DB_CONNECTION=mysql
            DB_HOST=127.0.0.1
            DB_PORT=\(instance.port)
            DB_DATABASE=\(db)
            DB_USERNAME=\(user)
            DB_PASSWORD=\(pass)
            """
        case .postgresql:
            let user = instance.settings["dbUser"] ?? "postgres"
            let pass = instance.settings["dbPassword"] ?? ""
            let db = instance.settings["dbName"] ?? "postgres"
            return """
            DB_CONNECTION=pgsql
            DB_HOST=127.0.0.1
            DB_PORT=\(instance.port)
            DB_DATABASE=\(db)
            DB_USERNAME=\(user)
            DB_PASSWORD=\(pass)
            """
        case .redis:
            return """
            REDIS_CLIENT=phpredis
            REDIS_HOST=127.0.0.1
            REDIS_PASSWORD=null
            REDIS_PORT=\(instance.port)
            CACHE_STORE=redis
            QUEUE_CONNECTION=redis
            """
        case .reverb:
            let appId = instance.settings["appId"] ?? "herdy-app"
            let appKey = instance.settings["appKey"] ?? "herdy-key"
            let appSecret = instance.settings["appSecret"] ?? "herdy-secret"
            return """
            BROADCAST_CONNECTION=reverb
            REVERB_APP_ID=\(appId)
            REVERB_APP_KEY=\(appKey)
            REVERB_APP_SECRET=\(appSecret)
            REVERB_HOST=127.0.0.1
            REVERB_PORT=\(instance.port)
            REVERB_SCHEME=http
            VITE_REVERB_APP_KEY="${REVERB_APP_KEY}"
            VITE_REVERB_HOST="${REVERB_HOST}"
            VITE_REVERB_PORT="${REVERB_PORT}"
            VITE_REVERB_SCHEME="${REVERB_SCHEME}"
            """
        case .centrifugo:
            let apiKey = instance.settings["apiKey"] ?? ""
            let secret = instance.settings["tokenSecret"] ?? ""
            return """
            CENTRIFUGO_URL=http://127.0.0.1:\(instance.port)
            CENTRIFUGO_WS_URL=ws://127.0.0.1:\(instance.port)/connection/websocket
            CENTRIFUGO_API_KEY=\(apiKey)
            CENTRIFUGO_TOKEN_HMAC_SECRET=\(secret)
            """
        case .meilisearch:
            let key = instance.settings["masterKey"] ?? "herdy-meili-key"
            return """
            SCOUT_DRIVER=meilisearch
            MEILISEARCH_HOST=http://127.0.0.1:\(instance.port)
            MEILISEARCH_KEY=\(key)
            """
        case .typesense:
            let key = instance.settings["apiKey"] ?? "herdy-typesense-key"
            return """
            SCOUT_DRIVER=typesense
            TYPESENSE_HOST=127.0.0.1
            TYPESENSE_PORT=\(instance.port)
            TYPESENSE_PROTOCOL=http
            TYPESENSE_API_KEY=\(key)
            """
        case .minio, .rustfs:
            let access = instance.settings["accessKey"] ?? (instance.type == .minio ? "minioadmin" : "rustfsadmin")
            let secret = instance.settings["secretKey"] ?? (instance.type == .minio ? "minioadmin" : "rustfsadmin")
            return """
            FILESYSTEM_DISK=s3
            AWS_ACCESS_KEY_ID=\(access)
            AWS_SECRET_ACCESS_KEY=\(secret)
            AWS_DEFAULT_REGION=us-east-1
            AWS_BUCKET=local
            AWS_ENDPOINT=http://127.0.0.1:\(instance.port)
            AWS_USE_PATH_STYLE_ENDPOINT=true
            """
        case .remoteS3:
            let access = instance.settings["accessKey"] ?? ""
            let secret = instance.settings["secretKey"] ?? ""
            var lines = [
                "FILESYSTEM_DISK=s3",
                "AWS_ACCESS_KEY_ID=\(access)",
                "AWS_SECRET_ACCESS_KEY=\(secret)",
                "AWS_DEFAULT_REGION=\(instance.remoteRegion)",
                "AWS_BUCKET=\(instance.remoteBucket)"
            ]
            if !instance.remotePublicURL.isEmpty {
                lines.append("AWS_URL=\(instance.remotePublicURL)")
            }
            if !instance.remoteEndpoint.isEmpty {
                lines.append("AWS_ENDPOINT=\(RemoteStorageClient.normalizeEndpoint(instance.remoteEndpoint))")
            }
            lines.append("AWS_USE_PATH_STYLE_ENDPOINT=\(instance.usesPathStyleEndpoint ? "true" : "false")")
            return lines.joined(separator: "\n")
        }
    }

    private static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    public static func cliCommand(for connection: DatabaseConnectionConfig) -> String {
        let host = connection.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "127.0.0.1" : connection.host
        let user = connection.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let db = connection.defaultDatabase.trimmingCharacters(in: .whitespacesAndNewlines)

        switch connection.engine {
        case .mysql:
            var parts: [String] = []
            if !connection.password.isEmpty {
                parts.append("MYSQL_PWD=\(shellQuote(connection.password))")
            }
            parts.append("mysql --protocol=tcp -h \(shellQuote(host)) -P \(connection.port)")
            if !user.isEmpty {
                parts.append("-u \(shellQuote(user))")
            }
            if !db.isEmpty {
                parts.append(shellQuote(db))
            }
            return parts.joined(separator: " ")

        case .postgresql:
            var parts: [String] = []
            if !connection.password.isEmpty {
                parts.append("PGPASSWORD=\(shellQuote(connection.password))")
            }
            parts.append("psql -h \(shellQuote(host)) -p \(connection.port)")
            if !user.isEmpty {
                parts.append("-U \(shellQuote(user))")
            }
            if !db.isEmpty {
                parts.append("-d \(shellQuote(db))")
            }
            return parts.joined(separator: " ")

        case .redis:
            var parts: [String] = []
            if !connection.password.isEmpty {
                parts.append("REDISCLI_AUTH=\(shellQuote(connection.password))")
            }
            parts.append("redis-cli -h \(shellQuote(host)) -p \(connection.port)")
            if connection.redisDB != 0 {
                parts.append("-n \(connection.redisDB)")
            }
            return parts.joined(separator: " ")
        }
    }

    public static func envSnippet(for connection: DatabaseConnectionConfig, activeTunnelPort: Int? = nil) -> String {
        let effectiveConnection: DatabaseConnectionConfig
        let headerComment: String?

        if let ssh = connection.sshTunnel, ssh.isActive {
            let remoteHost = connection.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "127.0.0.1" : connection.host
            if let activeTunnelPort {
                effectiveConnection = connection.resolvedForTunnel(localPort: activeTunnelPort)
                headerComment = "# via SSH tunnel (\(ssh.summaryLabel) -> \(remoteHost):\(connection.port))"
            } else {
                effectiveConnection = connection
                headerComment = "# SSH tunnel required via \(ssh.summaryLabel) (connect in Herdy DB or click Open CLI first)"
            }
        } else {
            effectiveConnection = connection
            headerComment = nil
        }

        let host = effectiveConnection.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "127.0.0.1" : effectiveConnection.host
        let user = effectiveConnection.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let db = effectiveConnection.defaultDatabase.trimmingCharacters(in: .whitespacesAndNewlines)

        let body: String
        switch effectiveConnection.engine {
        case .mysql:
            let resolvedUser = user.isEmpty ? "root" : user
            let resolvedDB = db.isEmpty ? "laravel" : db
            body = """
            DB_CONNECTION=mysql
            DB_HOST=\(host)
            DB_PORT=\(effectiveConnection.port)
            DB_DATABASE=\(resolvedDB)
            DB_USERNAME=\(resolvedUser)
            DB_PASSWORD=\(effectiveConnection.password)
            """

        case .postgresql:
            let resolvedUser = user.isEmpty ? "postgres" : user
            let resolvedDB = db.isEmpty ? "postgres" : db
            body = """
            DB_CONNECTION=pgsql
            DB_HOST=\(host)
            DB_PORT=\(effectiveConnection.port)
            DB_DATABASE=\(resolvedDB)
            DB_USERNAME=\(resolvedUser)
            DB_PASSWORD=\(effectiveConnection.password)
            """

        case .redis:
            let resolvedPass = effectiveConnection.password.isEmpty ? "null" : effectiveConnection.password
            var lines = [
                "REDIS_CLIENT=phpredis",
                "REDIS_HOST=\(host)",
                "REDIS_PASSWORD=\(resolvedPass)",
                "REDIS_PORT=\(effectiveConnection.port)"
            ]
            if effectiveConnection.redisDB != 0 {
                lines.append("REDIS_DB=\(effectiveConnection.redisDB)")
            }
            lines.append("CACHE_STORE=redis")
            lines.append("QUEUE_CONNECTION=redis")
            body = lines.joined(separator: "\n")
        }

        if let headerComment {
            return "\(headerComment)\n\(body)"
        }
        return body
    }
}
