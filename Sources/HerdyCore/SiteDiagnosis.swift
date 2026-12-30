import Foundation

public enum SiteReadTool: String, CaseIterable, Sendable {
    case listSites = "list_sites"
    case diagnoseSite = "diagnose_site"

    public var description: String {
        switch self {
        case .listSites: return "List registered Herdy sites and their IDs, domains and runtimes."
        case .diagnoseSite: return "Read the process state and check HTTP health of a registered Herdy site by ID."
        }
    }

    public var inputSchema: [String: Any] {
        var schema: [String: Any] = ["type": "object", "additionalProperties": false]
        switch self {
        case .listSites:
            schema["properties"] = [String: Any]()
        case .diagnoseSite:
            schema["properties"] = ["site_id": ["type": "string", "minLength": 1]]
            schema["required"] = ["site_id"]
        }
        return schema
    }

    public func accepts(argumentNames: Set<String>, siteID: String?) -> Bool {
        switch self {
        case .listSites: return argumentNames.isEmpty
        case .diagnoseSite: return argumentNames == ["site_id"] && siteID?.isEmpty == false
        }
    }

    public var outputSchema: [String: Any] {
        let string = ["type": "string"]
        let identity = Self.objectSchema(["id": string, "name": string, "domain": string, "runtime": string])
        switch self {
        case .listSites:
            return Self.objectSchema(["sites": ["type": "array", "items": identity]])
        case .diagnoseSite:
            return Self.objectSchema([
                "site": identity,
                "process": ["type": "string", "enum": SiteDiagnosis.Process.allCases.map(\.rawValue)],
                "health": ["type": "string", "enum": SiteDiagnosis.Health.allCases.map(\.rawValue)],
                "health_detail": string
            ])
        }
    }

    private static func objectSchema(_ properties: [String: Any]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": properties.keys.sorted(), "additionalProperties": false]
    }
}

public struct SiteToolIdentity: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let domain: String
    public let runtime: String

    public init(_ site: DetectedSite) {
        id = site.id
        name = site.name
        domain = site.domain
        runtime = site.runtime.displayName
    }
}

public struct SiteToolInventory: Codable, Sendable {
    public let sites: [SiteToolIdentity]
}

public struct SiteDiagnosis: Codable, Equatable, Sendable {
    public enum Process: String, CaseIterable, Codable, Sendable {
        case unmanaged, stopped, starting, running, failed, unknown
        case runningExternally = "running_externally"
        case portConflict = "port_conflict"

        public var label: String {
            switch self {
            case .unmanaged: return "No dedicated site process"
            case .stopped: return "Stopped"
            case .starting: return "Starting"
            case .running: return "Running"
            case .failed: return "Failed"
            case .unknown: return "Process state unavailable"
            case .runningExternally: return "Running externally"
            case .portConflict: return "Upstream port conflict"
            }
        }
    }

    public enum Health: String, CaseIterable, Codable, Sendable {
        case healthy, unhealthy, unavailable, pending
    }

    public let site: SiteToolIdentity
    public let process: Process
    public let health: Health
    public let healthDetail: String

    public var varlock: VarlockDiagnosis? = nil

    enum CodingKeys: String, CodingKey {
        case site, process, health, varlock
        case healthDetail = "health_detail"
    }
}

public struct SiteDiagnosisService {
    private let paths: HerdyPaths

    public init(paths: HerdyPaths = HerdyPaths()) {
        self.paths = paths
    }

    public func inventory(_ sites: [DetectedSite]) -> SiteToolInventory {
        SiteToolInventory(sites: sites.map(SiteToolIdentity.init).sorted { $0.id < $1.id })
    }

    public func diagnose(_ site: DetectedSite, httpPort: Int, httpsPort: Int) async -> SiteDiagnosis {
        let process = processState(for: site)
        let status = await SiteHealthChecker.check(site: site, httpPort: httpPort, httpsPort: httpsPort)
        let health: SiteDiagnosis.Health
        switch status {
        case .healthy: health = .healthy
        case .unhealthy: health = .unhealthy
        case .unavailable: health = .unavailable
        case .pending: health = .pending
        }
        return SiteDiagnosis(site: SiteToolIdentity(site), process: process, health: health, healthDetail: status.label)
    }

    private func processState(for site: DetectedSite) -> SiteDiagnosis.Process {
        guard site.runtime.usesReverseProxy else { return .unmanaged }
        let registry = SiteProcessRegistry(paths: paths)
        do {
            let state = try registry.withLock {
                guard let record = try registry.read(site.id) else { return ProcessState.stopped }
                return try registry.state(for: record)
            }
            switch state {
            case .stopped: return .stopped
            case .starting: return .starting
            case .running: return .running
            case .runningExternally: return .runningExternally
            case .failed: return .failed
            case .attachablePortConflict: return .portConflict
            }
        } catch {
            return .unknown
        }
    }
}
