import Foundation

// MARK: - Persistent Settings

public struct DockerSettings: Codable, Equatable, Sendable {
    public var activeProfile: String
    public var autoStartOnCoreServices: Bool
    public var stopOnQuit: Bool
    public var customComposeDirs: [String]

    enum CodingKeys: String, CodingKey {
        case activeProfile
        case autoStartOnCoreServices
        case stopOnQuit
        case customComposeDirs
    }

    public init(
        activeProfile: String = "default",
        autoStartOnCoreServices: Bool = false,
        stopOnQuit: Bool = false,
        customComposeDirs: [String] = []
    ) {
        self.activeProfile = activeProfile
        self.autoStartOnCoreServices = autoStartOnCoreServices
        self.stopOnQuit = stopOnQuit
        self.customComposeDirs = customComposeDirs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let profile = try container.decodeIfPresent(String.self, forKey: .activeProfile)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.activeProfile = (profile?.isEmpty == false) ? profile! : "default"
        self.autoStartOnCoreServices = try container.decodeIfPresent(Bool.self, forKey: .autoStartOnCoreServices) ?? false
        self.stopOnQuit = try container.decodeIfPresent(Bool.self, forKey: .stopOnQuit) ?? false
        self.customComposeDirs = try container.decodeIfPresent([String].self, forKey: .customComposeDirs) ?? []
    }
}

// MARK: - Colima VM Models

public enum ColimaVMType: String, Codable, CaseIterable, Identifiable, Sendable {
    case vz
    case qemu
    case krunkit

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .vz: return "Apple Virtualization (vz)"
        case .qemu: return "QEMU"
        case .krunkit: return "krunkit"
        }
    }
}

public enum ColimaMountType: String, Codable, CaseIterable, Identifiable, Sendable {
    case virtiofs
    case sshfs
    case nineP = "9p"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .virtiofs: return "virtiofs (Fastest)"
        case .sshfs: return "sshfs"
        case .nineP: return "9p"
        }
    }
}

public enum ColimaArch: String, Codable, CaseIterable, Identifiable, Sendable {
    case aarch64
    case x86_64

    public var id: String { rawValue }

    public static var hostDefault: ColimaArch {
        #if arch(arm64)
        return .aarch64
        #else
        return .x86_64
        #endif
    }

    public var displayName: String {
        switch self {
        case .aarch64: return "Apple Silicon (aarch64)"
        case .x86_64: return "Intel / x86_64"
        }
    }
}

public enum ColimaProfileState: Equatable, Hashable, Sendable {
    case running
    case stopped
    case broken
    case unknown(String)

    public init(rawStatus: String) {
        let normalized = rawStatus.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "running":
            self = .running
        case "stopped":
            self = .stopped
        case "broken":
            self = .broken
        default:
            self = .unknown(rawStatus)
        }
    }

    public var isRunning: Bool {
        self == .running
    }

    public var label: String {
        switch self {
        case .running: return "Running"
        case .stopped: return "Stopped"
        case .broken: return "Broken"
        case .unknown(let raw): return raw.isEmpty ? "Unknown" : raw
        }
    }
}

public struct ColimaProfileStatus: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let status: ColimaProfileState
    public let arch: String
    public let cpus: Int
    public let memoryBytes: Int64
    public let diskBytes: Int64
    public let runtime: String
    public let address: String?

    public init(
        name: String,
        status: ColimaProfileState,
        arch: String,
        cpus: Int,
        memoryBytes: Int64,
        diskBytes: Int64,
        runtime: String,
        address: String? = nil
    ) {
        self.name = name
        self.status = status
        self.arch = arch
        self.cpus = cpus
        self.memoryBytes = memoryBytes
        self.diskBytes = diskBytes
        self.runtime = runtime
        self.address = address
    }

    public var memoryGiB: Double {
        guard memoryBytes > 0 else { return 0 }
        return Double(memoryBytes) / 1_073_741_824.0
    }

    public var diskGiB: Int {
        guard diskBytes > 0 else { return 0 }
        return Int((Double(diskBytes) / 1_073_741_824.0).rounded())
    }

    public var isDockerRuntime: Bool {
        runtime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "docker"
    }

    public var specsSummary: String {
        let memText = memoryGiB >= 1
            ? (memoryGiB.rounded() == memoryGiB ? "\(Int(memoryGiB)) GiB" : String(format: "%.1f GiB", memoryGiB))
            : "0 GiB"
        return "\(cpus) CPU · \(memText) RAM · \(diskGiB) GiB Disk · \(arch)"
    }
}

public struct ColimaProfileConfig: Equatable, Hashable, Sendable {
    public var profileName: String
    public var cpu: Int
    public var memoryGiB: Double
    public var diskGiB: Int
    public var arch: ColimaArch
    public var vmType: ColimaVMType
    public var mountType: ColimaMountType
    public var rosetta: Bool
    public var mountInotify: Bool
    public var networkAddress: Bool
    public var dnsServers: [String]
    public var activateContext: Bool

    public init(
        profileName: String = "default",
        cpu: Int = 2,
        memoryGiB: Double = 4,
        diskGiB: Int = 60,
        arch: ColimaArch = .hostDefault,
        vmType: ColimaVMType = .vz,
        mountType: ColimaMountType = .virtiofs,
        rosetta: Bool = false,
        mountInotify: Bool = false,
        networkAddress: Bool = false,
        dnsServers: [String] = [],
        activateContext: Bool = false
    ) {
        self.profileName = profileName
        self.cpu = max(1, cpu)
        self.memoryGiB = max(1, memoryGiB)
        self.diskGiB = max(10, diskGiB)
        self.arch = arch
        self.vmType = vmType
        self.mountType = mountType
        self.rosetta = rosetta
        self.mountInotify = mountInotify
        self.networkAddress = networkAddress
        self.dnsServers = dnsServers
        self.activateContext = activateContext
    }
}

// MARK: - Tooling Diagnostics

public struct DockerToolStatus: Equatable, Sendable {
    public let colimaPath: String?
    public let colimaVersion: String?
    public let dockerPath: String?
    public let dockerVersion: String?
    public let dockerComposePath: String?
    public let dockerComposeIsPlugin: Bool
    public let dockerBuildxPath: String?
    public let homebrewPath: String?
    public let cliPluginsConfigured: Bool
    public let cliPluginsDir: String?
    public let activeDockerContext: String?
    public let expectedColimaContext: String
    public let missingBrewFormulas: [String]
    public let conflictingRuntimeHint: String?

    public init(
        colimaPath: String?,
        colimaVersion: String?,
        dockerPath: String?,
        dockerVersion: String?,
        dockerComposePath: String?,
        dockerComposeIsPlugin: Bool,
        dockerBuildxPath: String?,
        homebrewPath: String?,
        cliPluginsConfigured: Bool,
        cliPluginsDir: String?,
        activeDockerContext: String?,
        expectedColimaContext: String,
        missingBrewFormulas: [String],
        conflictingRuntimeHint: String?
    ) {
        self.colimaPath = colimaPath
        self.colimaVersion = colimaVersion
        self.dockerPath = dockerPath
        self.dockerVersion = dockerVersion
        self.dockerComposePath = dockerComposePath
        self.dockerComposeIsPlugin = dockerComposeIsPlugin
        self.dockerBuildxPath = dockerBuildxPath
        self.homebrewPath = homebrewPath
        self.cliPluginsConfigured = cliPluginsConfigured
        self.cliPluginsDir = cliPluginsDir
        self.activeDockerContext = activeDockerContext
        self.expectedColimaContext = expectedColimaContext
        self.missingBrewFormulas = missingBrewFormulas
        self.conflictingRuntimeHint = conflictingRuntimeHint
    }

    public var isReadyForColima: Bool {
        colimaPath != nil && dockerPath != nil
    }

    public var hasMissingTools: Bool {
        !missingBrewFormulas.isEmpty
    }

    public var isContextMismatch: Bool {
        guard let active = activeDockerContext, !active.isEmpty else { return false }
        return active != expectedColimaContext
    }
}

// MARK: - Docker Resource Models

public enum DockerContainerState: Equatable, Hashable, Sendable {
    case running
    case exited
    case paused
    case restarting
    case created
    case dead
    case unknown(String)

    public init(rawState: String) {
        let lower = rawState.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "running": self = .running
        case "exited": self = .exited
        case "paused": self = .paused
        case "restarting": self = .restarting
        case "created": self = .created
        case "dead": self = .dead
        default: self = .unknown(rawState)
        }
    }

    public var isRunning: Bool {
        self == .running
    }

    public var isPaused: Bool {
        self == .paused
    }

    public var label: String {
        switch self {
        case .running: return "Running"
        case .exited: return "Exited"
        case .paused: return "Paused"
        case .restarting: return "Restarting"
        case .created: return "Created"
        case .dead: return "Dead"
        case .unknown(let raw): return raw.isEmpty ? "Unknown" : raw.capitalized
        }
    }
}

public struct DockerPortMapping: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(hostIP ?? ""):\(hostPort ?? -1)->\(containerPort)/\(protocolName)" }
    public let hostIP: String?
    public let hostPort: Int?
    public let containerPort: Int
    public let protocolName: String

    public init(hostIP: String?, hostPort: Int?, containerPort: Int, protocolName: String = "tcp") {
        self.hostIP = hostIP
        self.hostPort = hostPort
        self.containerPort = containerPort
        self.protocolName = protocolName
    }

    public var displayLabel: String {
        if let hostPort {
            return "\(hostPort):\(containerPort)/\(protocolName)"
        }
        return "\(containerPort)/\(protocolName)"
    }

    public var browserURL: URL? {
        guard let hostPort, protocolName.lowercased() == "tcp" else { return nil }
        return URL(string: "http://127.0.0.1:\(hostPort)")
    }
}

public struct DockerContainer: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let shortID: String
    public let name: String
    public let image: String
    public let command: String
    public let createdAt: String
    public let runningFor: String
    public let status: String
    public let state: DockerContainerState
    public let ports: [DockerPortMapping]
    public let composeProject: String?
    public let composeService: String?
    public let composeConfigFiles: String?
    public let labels: [String: String]

    public init(
        id: String,
        shortID: String,
        name: String,
        image: String,
        command: String,
        createdAt: String,
        runningFor: String,
        status: String,
        state: DockerContainerState,
        ports: [DockerPortMapping],
        composeProject: String? = nil,
        composeService: String? = nil,
        composeConfigFiles: String? = nil,
        labels: [String: String] = [:]
    ) {
        self.id = id
        self.shortID = shortID
        self.name = name
        self.image = image
        self.command = command
        self.createdAt = createdAt
        self.runningFor = runningFor
        self.status = status
        self.state = state
        self.ports = ports
        self.composeProject = composeProject
        self.composeService = composeService
        self.composeConfigFiles = composeConfigFiles
        self.labels = labels
    }
}

public struct DockerContainerStats: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { containerID }
    public let containerID: String
    public let name: String
    public let cpuPercent: String
    public let memUsage: String
    public let memPercent: String
    public let netIO: String
    public let blockIO: String
    public let pids: String

    public init(
        containerID: String,
        name: String,
        cpuPercent: String,
        memUsage: String,
        memPercent: String,
        netIO: String,
        blockIO: String,
        pids: String
    ) {
        self.containerID = containerID
        self.name = name
        self.cpuPercent = cpuPercent
        self.memUsage = memUsage
        self.memPercent = memPercent
        self.netIO = netIO
        self.blockIO = blockIO
        self.pids = pids
    }
}

public struct DockerEnvVar: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String { "\(key)=\(value)" }
    public var key: String
    public var value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct DockerContainerMount: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(type):\(source)->\(destination)" }
    public let type: String
    public let source: String
    public let destination: String
    public let readWrite: Bool

    public init(type: String, source: String, destination: String, readWrite: Bool) {
        self.type = type
        self.source = source
        self.destination = destination
        self.readWrite = readWrite
    }
}

public struct DockerNetworkAttachment: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let ipAddress: String
    public let gateway: String
    public let macAddress: String

    public init(name: String, ipAddress: String, gateway: String, macAddress: String) {
        self.name = name
        self.ipAddress = ipAddress
        self.gateway = gateway
        self.macAddress = macAddress
    }
}

public struct DockerContainerInspect: Equatable, Sendable {
    public let id: String
    public let name: String
    public let image: String
    public let created: String
    public let status: String
    public let restartPolicy: String
    public let command: [String]
    public let workingDir: String
    public let env: [DockerEnvVar]
    public let mounts: [DockerContainerMount]
    public let networks: [DockerNetworkAttachment]
    public let ports: [DockerPortMapping]
    public let labels: [String: String]
    public let rawJSON: String

    public init(
        id: String,
        name: String,
        image: String,
        created: String,
        status: String,
        restartPolicy: String,
        command: [String],
        workingDir: String,
        env: [DockerEnvVar],
        mounts: [DockerContainerMount],
        networks: [DockerNetworkAttachment],
        ports: [DockerPortMapping],
        labels: [String: String],
        rawJSON: String
    ) {
        self.id = id
        self.name = name
        self.image = image
        self.created = created
        self.status = status
        self.restartPolicy = restartPolicy
        self.command = command
        self.workingDir = workingDir
        self.env = env
        self.mounts = mounts
        self.networks = networks
        self.ports = ports
        self.labels = labels
        self.rawJSON = rawJSON
    }
}

// MARK: - Compose Models

public enum DockerComposeSource: Equatable, Hashable, Sendable {
    case dockerDaemon
    case herdySite(siteID: String, siteName: String)
    case customFolder

    public var badgeLabel: String {
        switch self {
        case .dockerDaemon: return "Daemon"
        case .herdySite(_, let siteName): return "Site: \(siteName)"
        case .customFolder: return "Custom Folder"
        }
    }

    public var isHerdySite: Bool {
        if case .herdySite = self { return true }
        return false
    }
}

public struct DockerComposeStack: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let status: String
    public let configFiles: [String]
    public let workingDir: String
    public let source: DockerComposeSource
    public let containers: [DockerContainer]

    public init(
        id: String,
        name: String,
        status: String,
        configFiles: [String],
        workingDir: String,
        source: DockerComposeSource,
        containers: [DockerContainer] = []
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.configFiles = configFiles
        self.workingDir = workingDir
        self.source = source
        self.containers = containers
    }

    // nil means Compose could not resolve this project. Keep the raw inventory
    // available for container management even when a profile excludes a service.
    public var activeServices: Set<String>? = nil

    public var serviceContainers: [DockerContainer] {
        guard let activeServices else { return containers }
        return containers.filter {
            $0.labels["com.docker.compose.oneoff"]?.lowercased() != "true"
                && activeServices.contains($0.composeService ?? "")
        }
    }

    public var runningCount: Int {
        guard activeServices != nil else { return containers.filter(\.state.isRunning).count }
        return Set(serviceContainers.filter(\.state.isRunning).compactMap(\.composeService)).count
    }

    public var totalCount: Int { activeServices?.count ?? containers.count }

    public var isRunning: Bool {
        if activeServices != nil { return runningCount > 0 }
        return runningCount > 0 || status.lowercased().contains("running")
    }

    public var displayStatus: String {
        activeServices == nil ? status : "\(runningCount)/\(totalCount) services running"
    }

    public var primaryConfigFilenames: String {
        configFiles.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
    }
}

// MARK: - Image / Volume / Network Models

public struct DockerImage: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let repository: String
    public let tag: String
    public let size: String
    public let createdSince: String
    public let createdAt: String

    public init(id: String, repository: String, tag: String, size: String, createdSince: String, createdAt: String) {
        self.id = id
        self.repository = repository
        self.tag = tag
        self.size = size
        self.createdSince = createdSince
        self.createdAt = createdAt
    }

    public var isDangling: Bool {
        repository == "<none>" || tag == "<none>"
    }

    public var fullReference: String {
        if tag == "<none>" || tag.isEmpty {
            return repository == "<none>" ? id : repository
        }
        return "\(repository):\(tag)"
    }
}

public struct DockerVolume: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let driver: String
    public let mountpoint: String
    public let scope: String
    public let createdAt: String

    public init(name: String, driver: String, mountpoint: String, scope: String, createdAt: String) {
        self.name = name
        self.driver = driver
        self.mountpoint = mountpoint
        self.scope = scope
        self.createdAt = createdAt
    }
}

public struct DockerNetwork: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let driver: String
    public let scope: String

    public init(id: String, name: String, driver: String, scope: String) {
        self.id = id
        self.name = name
        self.driver = driver
        self.scope = scope
    }

    public var isBuiltIn: Bool {
        ["bridge", "host", "none"].contains(name)
    }
}

// MARK: - Run Container Request

public struct DockerPortMappingInput: Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var hostPort: String
    public var containerPort: String
    public var protocolName: String

    public init(id: UUID = UUID(), hostPort: String = "", containerPort: String = "", protocolName: String = "tcp") {
        self.id = id
        self.hostPort = hostPort
        self.containerPort = containerPort
        self.protocolName = protocolName
    }
}

public struct DockerVolumeMountInput: Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var hostPath: String
    public var containerPath: String
    public var readOnly: Bool

    public init(id: UUID = UUID(), hostPath: String = "", containerPath: String = "", readOnly: Bool = false) {
        self.id = id
        self.hostPath = hostPath
        self.containerPath = containerPath
        self.readOnly = readOnly
    }
}

public struct DockerRunContainerRequest: Equatable, Sendable {
    public var image: String
    public var name: String
    public var ports: [DockerPortMappingInput]
    public var env: [DockerEnvVar]
    public var volumes: [DockerVolumeMountInput]
    public var restartPolicy: String
    public var detach: Bool

    public init(
        image: String = "",
        name: String = "",
        ports: [DockerPortMappingInput] = [],
        env: [DockerEnvVar] = [],
        volumes: [DockerVolumeMountInput] = [],
        restartPolicy: String = "no",
        detach: Bool = true
    ) {
        self.image = image
        self.name = name
        self.ports = ports
        self.env = env
        self.volumes = volumes
        self.restartPolicy = restartPolicy
        self.detach = detach
    }
}

// MARK: - Errors

public enum DockerError: LocalizedError, Equatable {
    case binaryMissing(String)
    case profileNotRunning(String)
    case invalidProfileName(String)
    case nonDockerProfile(String, runtime: String)
    case composeUnavailable
    case invalidInput(String)
    case commandFailed(command: String, exitCode: Int32, detail: String)

    public var errorDescription: String? {
        switch self {
        case .binaryMissing(let tool):
            return "Required tool '\(tool)' is not installed. Install it via Homebrew or from the Docker setup panel."
        case .profileNotRunning(let profile):
            return "Colima profile '\(profile)' is not running. Start the Colima VM first."
        case .invalidProfileName(let name):
            return "Invalid Colima profile name '\(name)'. Use lowercase letters, numbers, hyphens, or underscores."
        case .nonDockerProfile(let profile, let runtime):
            return "Colima profile '\(profile)' uses the '\(runtime)' runtime and cannot be managed as a Docker host."
        case .composeUnavailable:
            return "Neither `docker compose` plugin nor `docker-compose` binary is available."
        case .invalidInput(let detail):
            return detail
        case .commandFailed(let command, let exitCode, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "`\(command)` failed with exit status \(exitCode)."
            }
            return "`\(command)` failed (\(exitCode)): \(trimmed)"
        }
    }
}
