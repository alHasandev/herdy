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
        case .rustTrunk, .rustLeptos, .rust:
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
    public var domain: String?
    public var https: Bool?
    public var phpVersion: String?
    public var command: String?
    public var port: Int?
    public var documentRoot: String?
    public var autoStart: Bool?
    public var env: [String: String]?

    public init(
        domain: String? = nil,
        https: Bool? = nil,
        phpVersion: String? = nil,
        command: String? = nil,
        port: Int? = nil,
        documentRoot: String? = nil,
        autoStart: Bool? = nil,
        env: [String: String]? = nil
    ) {
        self.domain = domain
        self.https = https
        self.phpVersion = phpVersion
        self.command = command
        self.port = port
        self.documentRoot = documentRoot
        self.autoStart = autoStart
        self.env = env
    }

    public var isEmpty: Bool {
        domain == nil &&
            https == nil &&
            phpVersion == nil &&
            command == nil &&
            port == nil &&
            documentRoot == nil &&
            autoStart == nil &&
            (env == nil || env?.isEmpty == true)
    }
}

public struct HerdyConfig: Codable, Equatable, Sendable {
    public var tld: String
    public var parkedPaths: [String]
    public var linkedSites: [String: String]
    public var siteOverrides: [String: SiteOverride]
    public var globalPHPVersion: String?
    public var httpPort: Int
    public var httpsPort: Int
    public var dnsPort: Int
    public var caddyAdminPort: Int
    public var baseProxyPort: Int
    public var caddyBinaryPath: String?

    public init(
        tld: String = "test",
        parkedPaths: [String] = [],
        linkedSites: [String: String] = [:],
        siteOverrides: [String: SiteOverride] = [:],
        globalPHPVersion: String? = nil,
        httpPort: Int = 80,
        httpsPort: Int = 443,
        dnsPort: Int = 10053,
        caddyAdminPort: Int = 2019,
        baseProxyPort: Int = 4100,
        caddyBinaryPath: String? = nil
    ) {
        self.tld = tld
        self.parkedPaths = parkedPaths
        self.linkedSites = linkedSites
        self.siteOverrides = siteOverrides
        self.globalPHPVersion = globalPHPVersion
        self.httpPort = httpPort
        self.httpsPort = httpsPort
        self.dnsPort = dnsPort
        self.caddyAdminPort = caddyAdminPort
        self.baseProxyPort = baseProxyPort
        self.caddyBinaryPath = caddyBinaryPath
    }
}

public struct DetectedSite: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let domain: String
    public let path: String
    public let runtime: RuntimeKind
    public let documentRoot: String
    public let command: String?
    public let port: Int?
    public let phpVersion: String?
    public let https: Bool
    public let isLinked: Bool
    public let hasHerdyToml: Bool
    public let autoStart: Bool
    public let env: [String: String]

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
        autoStart: Bool = false,
        env: [String: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.domain = domain
        self.path = path
        self.runtime = runtime
        self.documentRoot = documentRoot
        self.command = command
        self.port = port
        self.phpVersion = phpVersion
        self.https = https
        self.isLinked = isLinked
        self.hasHerdyToml = hasHerdyToml
        self.autoStart = autoStart
        self.env = env
    }

    public func urlString(httpPort: Int = 80, httpsPort: Int = 443) -> String {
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

public enum ProcessState: Equatable, Sendable {
    case stopped
    case starting
    case running(pid: Int32)
    case failed(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .stopped: return "Stopped"
        case .starting: return "Starting"
        case .running(let pid): return "Running (PID \(pid))"
        case .failed(let message): return "Failed: \(message)"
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
