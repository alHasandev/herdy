import Foundation

public enum RuntimeCategory: String, Codable, CaseIterable, Sendable {
    case php
    case javascript
    case python
    case rust
    case staticSite
    case custom

    public var displayName: String {
        switch self {
        case .php: return "PHP"
        case .javascript: return "JS / Node / Bun"
        case .python: return "Python"
        case .rust: return "Rust"
        case .staticSite: return "Static"
        case .custom: return "Custom"
        }
    }
}

public enum RuntimeKind: String, Codable, CaseIterable, Sendable {
    case laravel
    case laravelRust
    case symfony
    case wordpress
    case php
    case vite
    case nextjs
    case nuxt
    case astro
    case bun
    case node
    case django
    case fastapi
    case flask
    case python
    case rustTrunk
    case rustLeptos
    case rust
    case staticSite
    case custom

    public var category: RuntimeCategory {
        switch self {
        case .laravel, .symfony, .wordpress, .php:
            return .php
        case .vite, .nextjs, .nuxt, .astro, .bun, .node:
            return .javascript
        case .django, .fastapi, .flask, .python:
            return .python
        case .laravelRust, .rustTrunk, .rustLeptos, .rust:
            return .rust
        case .staticSite:
            return .staticSite
        case .custom:
            return .custom
        }
    }

    public var displayName: String {
        switch self {
        case .laravel: return "Laravel"
        case .laravelRust: return "Laravel Rust"
        case .symfony: return "Symfony"
        case .wordpress: return "WordPress"
        case .php: return "PHP"
        case .vite: return "Vite"
        case .nextjs: return "Next.js"
        case .nuxt: return "Nuxt"
        case .astro: return "Astro"
        case .bun: return "Bun"
        case .node: return "Node.js"
        case .django: return "Django"
        case .fastapi: return "FastAPI"
        case .flask: return "Flask"
        case .python: return "Python"
        case .rustTrunk: return "Rust (Trunk)"
        case .rustLeptos: return "Rust (Leptos)"
        case .rust: return "Rust"
        case .staticSite: return "Static HTML"
        case .custom: return "Custom"
        }
    }

    public var symbolName: String {
        switch category {
        case .php: return "chevron.left.forwardslash.chevron.right"
        case .javascript: return "bolt.fill"
        case .python: return "terminal.fill"
        case .rust: return "gearshape.2.fill"
        case .staticSite: return "doc.richtext"
        case .custom: return "hammer.fill"
        }
    }

    public var usesPHPFPM: Bool {
        category == .php
    }

    public var usesReverseProxy: Bool {
        switch category {
        case .javascript, .python, .rust, .custom:
            return true
        case .php, .staticSite:
            return false
        }
    }

    public var isStatic: Bool {
        self == .staticSite
    }
}

public struct SiteOverride: Codable, Equatable, Sendable {
    public var database: String?
    public var apiPrefix: String?
    public var webMode: String?
    public var serverDir: String?
    public var clientDir: String?
    public var profile: String?
    public var domain: String?
    public var healthRoute: String?
    public var https: Bool?
    public var phpVersion: String?
    public var packageManager: JavaScriptPackageManager?
    public var command: String?
    public var port: Int?
    public var apiPort: Int?
    public var documentRoot: String?
    public var varlockSecrets: Bool?
    public var varlockEnabled: Bool?
    public var autoStart: Bool?
    public var env: [String: String]?
    public var logFiles: [String]?

    public init(
        domain: String? = nil,
        https: Bool? = nil,
        phpVersion: String? = nil,
        packageManager: JavaScriptPackageManager? = nil,
        command: String? = nil,
        port: Int? = nil,
        documentRoot: String? = nil,
        autoStart: Bool? = nil,
        env: [String: String]? = nil,
        logFiles: [String]? = nil,
        apiPort: Int? = nil,
        healthRoute: String? = nil
    ) {
        self.domain = domain
        self.healthRoute = healthRoute
        self.https = https
        self.phpVersion = phpVersion
        self.packageManager = packageManager
        self.command = command
        self.port = port
        self.apiPort = apiPort
        self.documentRoot = documentRoot
        self.autoStart = autoStart
        self.env = env
        self.logFiles = logFiles
    }

    public var isEmpty: Bool {
        profile == nil && clientDir == nil && serverDir == nil && webMode == nil &&
            apiPrefix == nil && database == nil &&
            healthRoute == nil && domain == nil &&
            https == nil &&
            phpVersion == nil &&
            packageManager == nil &&
            command == nil &&
            port == nil &&
            apiPort == nil &&
            documentRoot == nil &&
            varlockSecrets == nil &&
            varlockEnabled == nil &&
            autoStart == nil &&
            (env == nil || env?.isEmpty == true) &&
            (logFiles == nil || logFiles?.isEmpty == true)
    }
}

public enum ManagedRuntimeKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case php
    case node
    case bun
    case python

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .php: return "PHP"
        case .node: return "Node.js"
        case .bun: return "Bun"
        case .python: return "Python"
        }
    }

    public var symbolName: String {
        switch self {
        case .php: return "chevron.left.forwardslash.chevron.right"
        case .node: return "hexagon"
        case .bun: return "bolt.fill"
        case .python: return "terminal.fill"
        }
    }

    public var subtitle: String {
        switch self {
        case .php:
            return "Discovers Homebrew and Herd PHP-FPM installations. Herdy runs isolated on-demand PHP-FPM sockets per PHP version."
        case .node:
            return "Discovers Homebrew, nvm, fnm, Volta, mise, asdf, and Herd Node.js binaries. The default version is prepended to dev server PATH."
        case .bun:
            return "Discovers ~/.bun, Homebrew, mise, and asdf Bun binaries. The default version is prepended to Bun and JS dev server PATH."
        case .python:
            return "Discovers Homebrew, pyenv, uv, mise, asdf, and Python.org binaries. The default version is prepended to Python dev server PATH."
        }
    }
}

public struct RuntimeInstallation: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(kind.rawValue):\(fullVersion):\(binaryPath)" }
    public let kind: ManagedRuntimeKind
    public let version: String
    public let fullVersion: String
    public let binaryPath: String
    public let binDir: String
    public let source: String
    public let extraInfo: String?

    public init(
        kind: ManagedRuntimeKind,
        version: String,
        fullVersion: String,
        binaryPath: String,
        binDir: String,
        source: String,
        extraInfo: String? = nil
    ) {
        self.kind = kind
        self.version = version
        self.fullVersion = fullVersion
        self.binaryPath = binaryPath
        self.binDir = binDir
        self.source = source
        self.extraInfo = extraInfo
    }
}

public enum RuntimeInstallMethod: Equatable, Hashable, Sendable {
    case homebrew(formula: String, tap: String?)
    case shellScript(command: String)
}

public struct RuntimeInstallRecipe: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let kind: ManagedRuntimeKind
    public let label: String
    public let matchVersion: String?
    public let method: RuntimeInstallMethod
    public let commandPreview: String

    public init(
        id: String,
        kind: ManagedRuntimeKind,
        label: String,
        matchVersion: String? = nil,
        method: RuntimeInstallMethod,
        commandPreview: String
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.matchVersion = matchVersion
        self.method = method
        self.commandPreview = commandPreview
    }
}

public enum RuntimeUninstallMethod: Equatable, Hashable, Sendable {
    case homebrew(formula: String)
    case removeDirectory(path: String)
    case removeFiles(paths: [String])
    case command(executable: String, arguments: [String])
    case shellScript(command: String)
}

public struct RuntimeUninstallPlan: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { installation.id }
    public let installation: RuntimeInstallation
    public let label: String
    public let method: RuntimeUninstallMethod
    public let commandPreview: String

    public init(
        installation: RuntimeInstallation,
        label: String,
        method: RuntimeUninstallMethod,
        commandPreview: String
    ) {
        self.installation = installation
        self.label = label
        self.method = method
        self.commandPreview = commandPreview
    }
}

public enum RuntimeManagerError: LocalizedError, Equatable {
    case uninstallNotSupported(String)
    case unsafeRemovalPath(String)
    case toolMissing(String)

    public var errorDescription: String? {
        switch self {
        case .uninstallNotSupported(let detail):
            return "Uninstall is not supported for \(detail)."
        case .unsafeRemovalPath(let path):
            return "Refusing to remove unexpected path: \(path)"
        case .toolMissing(let tool):
            return "Required tool '\(tool)' was not found in PATH."
        }
    }
}

public struct HerdyConfig: Codable, Equatable, Sendable {
    public var tld: String
    public var parkedPaths: [String]
    public var linkedSites: [String: String]
    public var siteOverrides: [String: SiteOverride]
    public var globalPHPVersion: String?
    public var globalNodeVersion: String?
    public var globalBunVersion: String?
    public var globalPythonVersion: String?
    public var httpPort: Int
    public var httpsPort: Int
    public var dnsPort: Int
    public var caddyAdminPort: Int
    public var baseProxyPort: Int
    public var caddyBinaryPath: String?
    public var managedServices: [ManagedServiceInstance]
    public var cloudflareTunnelToken: String?
    public var databaseConnections: [DatabaseConnectionConfig]
    public var docker: DockerSettings

    enum CodingKeys: String, CodingKey {
        case tld
        case parkedPaths
        case linkedSites
        case siteOverrides
        case globalPHPVersion
        case globalNodeVersion
        case globalBunVersion
        case globalPythonVersion
        case httpPort
        case httpsPort
        case dnsPort
        case caddyAdminPort
        case baseProxyPort
        case caddyBinaryPath
        case managedServices
        case cloudflareTunnelToken
        case databaseConnections
        case docker
    }

    public init(
        tld: String = "test",
        parkedPaths: [String] = [],
        linkedSites: [String: String] = [:],
        siteOverrides: [String: SiteOverride] = [:],
        globalPHPVersion: String? = nil,
        globalNodeVersion: String? = nil,
        globalBunVersion: String? = nil,
        globalPythonVersion: String? = nil,
        httpPort: Int = 80,
        httpsPort: Int = 443,
        dnsPort: Int = 10053,
        caddyAdminPort: Int = 2019,
        baseProxyPort: Int = 4100,
        caddyBinaryPath: String? = nil,
        managedServices: [ManagedServiceInstance] = [],
        cloudflareTunnelToken: String? = nil,
        databaseConnections: [DatabaseConnectionConfig] = [],
        docker: DockerSettings = DockerSettings()
    ) {
        self.tld = tld
        self.parkedPaths = parkedPaths
        self.linkedSites = linkedSites
        self.siteOverrides = siteOverrides
        self.globalPHPVersion = globalPHPVersion
        self.globalNodeVersion = globalNodeVersion
        self.globalBunVersion = globalBunVersion
        self.globalPythonVersion = globalPythonVersion
        self.httpPort = httpPort
        self.httpsPort = httpsPort
        self.dnsPort = dnsPort
        self.caddyAdminPort = caddyAdminPort
        self.baseProxyPort = baseProxyPort
        self.caddyBinaryPath = caddyBinaryPath
        self.managedServices = managedServices
        self.cloudflareTunnelToken = cloudflareTunnelToken
        self.databaseConnections = databaseConnections
        self.docker = docker
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.tld = try container.decodeIfPresent(String.self, forKey: .tld) ?? "test"
        self.parkedPaths = try container.decodeIfPresent([String].self, forKey: .parkedPaths) ?? []
        self.linkedSites = try container.decodeIfPresent([String: String].self, forKey: .linkedSites) ?? [:]
        self.siteOverrides = try container.decodeIfPresent([String: SiteOverride].self, forKey: .siteOverrides) ?? [:]
        self.globalPHPVersion = try container.decodeIfPresent(String.self, forKey: .globalPHPVersion)
        self.globalNodeVersion = try container.decodeIfPresent(String.self, forKey: .globalNodeVersion)
        self.globalBunVersion = try container.decodeIfPresent(String.self, forKey: .globalBunVersion)
        self.globalPythonVersion = try container.decodeIfPresent(String.self, forKey: .globalPythonVersion)
        self.httpPort = try container.decodeIfPresent(Int.self, forKey: .httpPort) ?? 80
        self.httpsPort = try container.decodeIfPresent(Int.self, forKey: .httpsPort) ?? 443
        self.dnsPort = try container.decodeIfPresent(Int.self, forKey: .dnsPort) ?? 10053
        self.caddyAdminPort = try container.decodeIfPresent(Int.self, forKey: .caddyAdminPort) ?? 2019
        self.baseProxyPort = try container.decodeIfPresent(Int.self, forKey: .baseProxyPort) ?? 4100
        self.caddyBinaryPath = try container.decodeIfPresent(String.self, forKey: .caddyBinaryPath)
        self.managedServices = try container.decodeIfPresent([ManagedServiceInstance].self, forKey: .managedServices) ?? []
        self.cloudflareTunnelToken = try container.decodeIfPresent(String.self, forKey: .cloudflareTunnelToken)
        self.databaseConnections = try container.decodeIfPresent([DatabaseConnectionConfig].self, forKey: .databaseConnections) ?? []
        self.docker = try container.decodeIfPresent(DockerSettings.self, forKey: .docker) ?? DockerSettings()
    }

    public func globalRuntimeVersion(for kind: ManagedRuntimeKind) -> String? {
        switch kind {
        case .php: return globalPHPVersion
        case .node: return globalNodeVersion
        case .bun: return globalBunVersion
        case .python: return globalPythonVersion
        }
    }

    public mutating func setGlobalRuntimeVersion(_ version: String?, for kind: ManagedRuntimeKind) {
        switch kind {
        case .php: globalPHPVersion = version
        case .node: globalNodeVersion = version
        case .bun: globalBunVersion = version
        case .python: globalPythonVersion = version
        }
    }
}

public struct DetectedSite: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let domain: String
    public let healthRoute: String?
    public let path: String
    public let runtime: RuntimeKind
    public let documentRoot: String
    public let command: String?
    public let port: Int?
    public let apiPort: Int?
    public let phpVersion: String?
    public let https: Bool
    public let isLinked: Bool
    public let hasHerdyToml: Bool
    public let varlockSecrets: Bool
    public let varlockEnabled: Bool
    public let autoStart: Bool
    public let env: [String: String]
    public let logFiles: [String]
    public let hasCustomCommand: Bool
    public let managerOverride: JavaScriptPackageManager?
    public var usesBun: Bool {
        guard runtime.category == .javascript else { return false }
        if let manager = JavaScriptPackageManager.fromCommand(command) ?? managerOverride {
            return manager == .bun
        }
        return runtime == .bun
    }

    public var nativeProfile: NativeProfile? = nil
    public let serviceCommands: [String]

    public init(
        id: String,
        name: String,
        domain: String,
        path: String,
        runtime: RuntimeKind,
        documentRoot: String,
        command: String? = nil,
        port: Int? = nil,
        phpVersion: String? = nil,
        https: Bool = true,
        isLinked: Bool = false,
        hasHerdyToml: Bool = false,
        varlockSecrets: Bool = false,
        varlockEnabled: Bool = false,
        autoStart: Bool = false,
        env: [String: String] = [:],
        logFiles: [String] = [],
        apiPort: Int? = nil,
        healthRoute: String? = nil,
        hasCustomCommand: Bool = false,
        managerOverride: JavaScriptPackageManager? = nil,
        serviceCommands: [String] = []
    ) {
        self.hasCustomCommand = hasCustomCommand
        self.managerOverride = managerOverride
        self.serviceCommands = serviceCommands
        self.id = id
        self.name = name
        self.domain = domain
        self.healthRoute = healthRoute
        self.path = path
        self.runtime = runtime
        self.documentRoot = documentRoot
        self.command = command
        self.port = port
        self.apiPort = apiPort
        self.phpVersion = phpVersion
        self.https = https
        self.isLinked = isLinked
        self.hasHerdyToml = hasHerdyToml
        self.varlockSecrets = varlockEnabled && varlockSecrets
        self.varlockEnabled = varlockEnabled
        self.autoStart = autoStart
        self.env = env
        self.logFiles = logFiles
    }

    public func urlString(httpPort: Int = 80, httpsPort: Int = 443) -> String {
        if isLocalPilot && !https { return nativeProfile?.localOrigin ?? ProjectServices.pilotURL }
        return Self.urlString(domain: domain, https: https, httpPort: httpPort, httpsPort: httpsPort)
    }

    static func urlString(domain: String, https: Bool, httpPort: Int, httpsPort: Int) -> String {
        if https {
            return httpsPort == 443 ? "https://\(domain)" : "https://\(domain):\(httpsPort)"
        } else {
            return httpPort == 80 ? "http://\(domain)" : "http://\(domain):\(httpPort)"
        }
    }

    public var resolvedDocumentRootPath: String {
        if documentRoot == "." || documentRoot.isEmpty {
            return path
        }
        if documentRoot.hasPrefix("/") {
            return documentRoot
        }
        return (path as NSString).appendingPathComponent(documentRoot)
    }
}

public struct PHPInstallation: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { version }
    public let version: String
    public let fullVersion: String
    public let phpBinary: String
    public let phpFpmBinary: String
    public let source: String

    public init(
        version: String,
        fullVersion: String,
        phpBinary: String,
        phpFpmBinary: String,
        source: String
    ) {
        self.version = version
        self.fullVersion = fullVersion
        self.phpBinary = phpBinary
        self.phpFpmBinary = phpFpmBinary
        self.source = source
    }
}

public enum ProcessState: Codable, Equatable, Sendable {
    case stopped
    case starting
    case running(pid: Int32)
    case runningExternally(pid: Int32)
    case failed(String)
    case attachablePortConflict(String)

    public var isRunning: Bool {
        switch self {
        case .running, .runningExternally: return true
        default: return false
        }
    }

    public var label: String {
        switch self {
        case .stopped: return "Stopped"
        case .starting: return "Starting"
        case .running(let pid): return "Running (PID \(pid))"
        case .runningExternally(let pid): return "Running externally (PID \(pid))"
        case .failed(let message): return "Failed: \(message)"
        case .attachablePortConflict(let message): return message
        }
    }
}

public enum LogStream: String, Codable, Sendable {
    case stdout
    case stderr
    case system
}

public struct LogEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let source: String
    public let stream: LogStream
    public let message: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        source: String,
        stream: LogStream = .system,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.stream = stream
        self.message = message
    }
}

public struct PortConflict: Equatable, Sendable {
    public let port: Int
    public let pid: Int32?
    public let processName: String

    public init(port: Int, pid: Int32?, processName: String) {
        self.port = port
        self.pid = pid
        self.processName = processName
    }
}

public enum ResolverStatus: Equatable, Sendable {
    case configuredForHerdy(port: Int)
    case configuredExternal(contents: String)
    case missing

    public var descriptionText: String {
        switch self {
        case .configuredForHerdy(let port):
            return "Configured for Herdy (127.0.0.1:\(port))"
        case .configuredExternal:
            return "Configured for another DNS server"
        case .missing:
            return "Not configured"
        }
    }
}

public struct EnvironmentDiagnostics: Equatable, Sendable {
    public let caddyPath: String?
    public let caddyVersion: String?
    public let httpPortConflict: PortConflict?
    public let httpsPortConflict: PortConflict?
    public let dnsPortConflict: PortConflict?
    public let resolverStatus: ResolverStatus
    public let phpCount: Int

    public init(
        caddyPath: String?,
        caddyVersion: String?,
        httpPortConflict: PortConflict?,
        httpsPortConflict: PortConflict?,
        dnsPortConflict: PortConflict?,
        resolverStatus: ResolverStatus,
        phpCount: Int
    ) {
        self.caddyPath = caddyPath
        self.caddyVersion = caddyVersion
        self.httpPortConflict = httpPortConflict
        self.httpsPortConflict = httpsPortConflict
        self.dnsPortConflict = dnsPortConflict
        self.resolverStatus = resolverStatus
        self.phpCount = phpCount
    }

    public var hasBlockingPortConflict: Bool {
        httpPortConflict != nil || httpsPortConflict != nil
    }
}

// MARK: - Managed Services

public enum RemoteStorageProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case awsS3 = "aws-s3"
    case cloudflareR2 = "cloudflare-r2"
    case digitalOceanSpaces = "digitalocean-spaces"
    case backblazeB2 = "backblaze-b2"
    case wasabi = "wasabi"
    case supabaseStorage = "supabase-storage"
    case googleCloudStorage = "gcs"
    case customS3 = "custom-s3"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .awsS3: return "Amazon S3"
        case .cloudflareR2: return "Cloudflare R2"
        case .digitalOceanSpaces: return "DigitalOcean Spaces"
        case .backblazeB2: return "Backblaze B2"
        case .wasabi: return "Wasabi"
        case .supabaseStorage: return "Supabase Storage"
        case .googleCloudStorage: return "Google Cloud Storage"
        case .customS3: return "Custom S3-Compatible"
        }
    }

    public var defaultRegion: String {
        switch self {
        case .awsS3: return "us-east-1"
        case .cloudflareR2: return "auto"
        case .digitalOceanSpaces: return "sgp1"
        case .backblazeB2: return "us-west-004"
        case .wasabi: return "us-east-1"
        case .supabaseStorage: return "ap-southeast-1"
        case .googleCloudStorage: return "auto"
        case .customS3: return "us-east-1"
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .googleCloudStorage: return "https://storage.googleapis.com"
        default: return ""
        }
    }

    public var endpointPlaceholder: String {
        switch self {
        case .awsS3: return "Optional (default AWS S3 endpoint)"
        case .cloudflareR2: return "https://<account-id>.r2.cloudflarestorage.com"
        case .digitalOceanSpaces: return "https://sgp1.digitaloceanspaces.com"
        case .backblazeB2: return "https://s3.us-west-004.backblazeb2.com"
        case .wasabi: return "https://s3.us-east-1.wasabisys.com"
        case .supabaseStorage: return "https://<project-ref>.supabase.co/storage/v1/s3"
        case .googleCloudStorage: return "https://storage.googleapis.com"
        case .customS3: return "https://s3.example.com"
        }
    }

    public var defaultConsoleURL: String? {
        switch self {
        case .awsS3: return "https://s3.console.aws.amazon.com/s3/buckets"
        case .cloudflareR2: return "https://dash.cloudflare.com/?to=/:account/r2/overview"
        case .digitalOceanSpaces: return "https://cloud.digitalocean.com/spaces"
        case .backblazeB2: return "https://secure.backblaze.com/b2_buckets.htm"
        case .wasabi: return "https://console.wasabisys.com"
        case .supabaseStorage: return "https://supabase.com/dashboard"
        case .googleCloudStorage: return "https://console.cloud.google.com/storage/browser"
        case .customS3: return nil
        }
    }

    public var defaultUsePathStyle: Bool {
        switch self {
        case .supabaseStorage, .customS3: return true
        default: return false
        }
    }

    public var requiresCustomEndpoint: Bool {
        self != .awsS3
    }
}

public enum ManagedServiceCategory: String, Codable, CaseIterable, Sendable {
    case database
    case cacheQueue
    case broadcasting
    case search
    case storage

    public var displayName: String {
        switch self {
        case .database: return "Database"
        case .cacheQueue: return "Cache & Queue"
        case .broadcasting: return "Broadcasting"
        case .search: return "Search"
        case .storage: return "Storage (S3)"
        }
    }

    public var symbolName: String {
        switch self {
        case .database: return "cylinder.split.1x2.fill"
        case .cacheQueue: return "memorychip.fill"
        case .broadcasting: return "antenna.radiowaves.left.and.right"
        case .search: return "magnifyingglass.circle.fill"
        case .storage: return "externaldrive.fill"
        }
    }

    public var serviceTypes: [ManagedServiceType] {
        ManagedServiceType.allCases.filter { $0.category == self }
    }

    public var defaultServiceType: ManagedServiceType {
        switch self {
        case .database: return .mysql
        case .cacheQueue: return .redis
        case .broadcasting: return .reverb
        case .search: return .meilisearch
        case .storage: return .minio
        }
    }
}

public enum ManagedServiceType: String, Codable, CaseIterable, Identifiable, Sendable {
    case mysql
    case postgresql
    case redis
    case reverb
    case centrifugo
    case meilisearch
    case typesense
    case minio
    case rustfs
    case remoteS3 = "remote-s3"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mysql: return "MySQL"
        case .postgresql: return "PostgreSQL"
        case .redis: return "Redis"
        case .reverb: return "Laravel Reverb"
        case .centrifugo: return "Centrifugo"
        case .meilisearch: return "Meilisearch"
        case .typesense: return "Typesense"
        case .minio: return "MinIO"
        case .rustfs: return "RustFS"
        case .remoteS3: return "Online Storage (S3)"
        }
    }

    public var category: ManagedServiceCategory {
        switch self {
        case .mysql, .postgresql: return .database
        case .redis: return .cacheQueue
        case .reverb, .centrifugo: return .broadcasting
        case .meilisearch, .typesense: return .search
        case .minio, .rustfs, .remoteS3: return .storage
        }
    }

    public var defaultPort: Int {
        switch self {
        case .mysql: return 3306
        case .postgresql: return 5432
        case .redis: return 6379
        case .reverb: return 8081
        case .centrifugo: return 8000
        case .meilisearch: return 7700
        case .typesense: return 8108
        case .minio: return 9000
        case .rustfs: return 9002
        case .remoteS3: return 0
        }
    }

    public var defaultConsolePort: Int? {
        switch self {
        case .minio: return 9001
        case .rustfs: return 9003
        default: return nil
        }
    }

    public var isRemote: Bool {
        self == .remoteS3
    }

    public var symbolName: String {
        self == .remoteS3 ? "icloud.fill" : category.symbolName
    }
}

public struct ManagedServiceInstance: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var type: ManagedServiceType
    public var name: String
    public var version: String?
    public var port: Int
    public var consolePort: Int?
    public var autoStart: Bool
    public var linkedSiteID: String?
    public var reverbMode: String?
    public var customDataDirectory: String?
    public var settings: [String: String]

    public var usesCustomDataDirectory: Bool {
        guard let dir = customDataDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !dir.isEmpty
    }

    public var isRemote: Bool {
        type.isRemote
    }

    public var remoteStorageProvider: RemoteStorageProvider {
        settings["provider"].flatMap(RemoteStorageProvider.init(rawValue:)) ?? .customS3
    }

    public var remoteEndpoint: String {
        (settings["endpoint"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var remoteBucket: String {
        (settings["bucket"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var remoteRegion: String {
        let trimmed = (settings["region"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? remoteStorageProvider.defaultRegion : trimmed
    }

    public var remotePublicURL: String {
        (settings["publicURL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var remoteConsoleURL: String? {
        let trimmed = (settings["consoleURL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? remoteStorageProvider.defaultConsoleURL : trimmed
    }

    public var usesPathStyleEndpoint: Bool {
        if let raw = settings["usePathStyle"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !raw.isEmpty {
            return raw == "true" || raw == "1"
        }
        return remoteStorageProvider.defaultUsePathStyle
    }

    public var endpointDisplaySummary: String {
        let hostLabel: String
        if !remoteEndpoint.isEmpty {
            let normalized = RemoteStorageClient.normalizeEndpoint(remoteEndpoint)
            if let parsed = URL(string: normalized), let host = parsed.host, !host.isEmpty {
                if let port = parsed.port, port != 80, port != 443 {
                    hostLabel = "\(host):\(port)"
                } else {
                    hostLabel = host
                }
            } else {
                hostLabel = remoteEndpoint
            }
        } else {
            hostLabel = "s3.\(remoteRegion).amazonaws.com"
        }

        if !remoteBucket.isEmpty {
            return "\(hostLabel)/\(remoteBucket)"
        }
        return hostLabel
    }

    public init(
        id: String,
        type: ManagedServiceType,
        name: String,
        version: String? = nil,
        port: Int,
        consolePort: Int? = nil,
        autoStart: Bool = false,
        linkedSiteID: String? = nil,
        reverbMode: String? = nil,
        customDataDirectory: String? = nil,
        settings: [String: String] = [:]
    ) {
        self.id = id
        self.type = type
        self.name = name
        self.version = version
        self.port = port
        self.consolePort = consolePort
        self.autoStart = autoStart
        self.linkedSiteID = linkedSiteID
        self.reverbMode = reverbMode
        self.customDataDirectory = customDataDirectory
        self.settings = settings
    }
}

// MARK: - Expose (Cloudflare & Tailscale)

public enum ExposeProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case cloudflareQuick
    case cloudflareNamed
    case tailscaleServe
    case tailscaleFunnel

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cloudflareQuick: return "Cloudflare Quick Tunnel"
        case .cloudflareNamed: return "Cloudflare Named Tunnel"
        case .tailscaleServe: return "Tailscale Serve (Private)"
        case .tailscaleFunnel: return "Tailscale Funnel (Public)"
        }
    }

    public var shortName: String {
        switch self {
        case .cloudflareQuick: return "Cloudflare"
        case .cloudflareNamed: return "Cloudflare Named"
        case .tailscaleServe: return "Tailscale Private"
        case .tailscaleFunnel: return "Tailscale Public"
        }
    }

    public var isTailscale: Bool {
        self == .tailscaleServe || self == .tailscaleFunnel
    }

    public var usesLocalBridge: Bool {
        switch self {
        case .cloudflareQuick, .tailscaleServe, .tailscaleFunnel:
            return true
        case .cloudflareNamed:
            return false
        }
    }
}

public struct ExposeSession: Identifiable, Equatable, Sendable {
    public let id: String
    public let siteID: String
    public let siteDomain: String
    public let provider: ExposeProvider
    public var publicURL: String?
    public var state: ProcessState
    public let tailscalePort: Int?
    public let bridgePort: Int?
    public let startedAt: Date

    public init(
        id: String,
        siteID: String,
        siteDomain: String,
        provider: ExposeProvider,
        publicURL: String? = nil,
        state: ProcessState = .starting,
        tailscalePort: Int? = nil,
        bridgePort: Int? = nil,
        startedAt: Date = Date()
    ) {
        self.id = id
        self.siteID = siteID
        self.siteDomain = siteDomain
        self.provider = provider
        self.publicURL = publicURL
        self.state = state
        self.tailscalePort = tailscalePort
        self.bridgePort = bridgePort
        self.startedAt = startedAt
    }
}

public struct TailscaleStatus: Equatable, Sendable {
    public let installed: Bool
    public let running: Bool
    public let dnsName: String?
    public let tailnetName: String?
    public let detail: String

    public init(
        installed: Bool,
        running: Bool,
        dnsName: String? = nil,
        tailnetName: String? = nil,
        detail: String
    ) {
        self.installed = installed
        self.running = running
        self.dnsName = dnsName
        self.tailnetName = tailnetName
        self.detail = detail
    }
}

// MARK: - Structured Logs

public enum LogSeverity: String, CaseIterable, Sendable {
    case debug
    case info
    case warning
    case error
    case critical
    case raw

    public var displayName: String {
        rawValue.uppercased()
    }
}

public struct DiscoveredLogFile: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { path }
    public let name: String
    public let sourceLabel: String
    public let path: String
    public let sizeBytes: Int64

    public init(name: String, sourceLabel: String, path: String, sizeBytes: Int64) {
        self.name = name
        self.sourceLabel = sourceLabel
        self.path = path
        self.sizeBytes = sizeBytes
    }
}

public struct ParsedLogEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: String?
    public let source: String
    public let level: LogSeverity
    public let summary: String
    public let details: String?
    public let filePath: String?

    public init(
        id: UUID = UUID(),
        timestamp: String? = nil,
        source: String,
        level: LogSeverity,
        summary: String,
        details: String? = nil,
        filePath: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.level = level
        self.summary = summary
        self.details = details
        self.filePath = filePath
    }
}
