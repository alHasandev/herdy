import Foundation

public struct HerdyDatabaseManager: Sendable {
    public let paths: HerdyPaths
    public let sshCredentials: SSHCredentialStore
    public let sshTunnels: SSHTunnelManager
    public let mysql: MySQLClient
    public let postgresql: PostgreSQLClient
    public let redis: RedisRESPClient
    public let dump: DatabaseDumpManager

    public init(
        paths: HerdyPaths = HerdyPaths(),
        sshCredentials: SSHCredentialStore = SSHCredentialStore()
    ) {
        self.paths = paths
        self.sshCredentials = sshCredentials
        let tunnels = SSHTunnelManager(paths: paths, credentials: sshCredentials)
        self.sshTunnels = tunnels
        self.mysql = MySQLClient(paths: paths, sshTunnels: tunnels)
        self.postgresql = PostgreSQLClient(paths: paths, sshTunnels: tunnels)
        self.redis = RedisRESPClient(sshTunnels: tunnels)
        self.dump = DatabaseDumpManager(paths: paths, sshTunnels: tunnels)
    }

    public static func connectionConfig(
        for instance: ManagedServiceInstance,
        paths: HerdyPaths = HerdyPaths()
    ) -> DatabaseConnectionConfig? {
        switch instance.type {
        case .mysql:
            let sock = paths.runDir.appendingPathComponent("mysql-\(instance.id).sock").path
            return DatabaseConnectionConfig(
                id: "herdy:\(instance.id)",
                name: instance.name,
                engine: .mysql,
                host: "127.0.0.1",
                port: instance.port,
                username: instance.settings["dbUser"] ?? "root",
                password: instance.settings["dbPassword"] ?? "",
                defaultDatabase: instance.settings["dbName"] ?? "herdy",
                redisDB: 0,
                socketPath: sock,
                managedServiceID: instance.id
            )

        case .postgresql:
            return DatabaseConnectionConfig(
                id: "herdy:\(instance.id)",
                name: instance.name,
                engine: .postgresql,
                host: "127.0.0.1",
                port: instance.port,
                username: instance.settings["dbUser"] ?? "postgres",
                password: instance.settings["dbPassword"] ?? "",
                defaultDatabase: instance.settings["dbName"] ?? "postgres",
                redisDB: 0,
                socketPath: nil,
                managedServiceID: instance.id
            )

        case .redis:
            return DatabaseConnectionConfig(
                id: "herdy:\(instance.id)",
                name: instance.name,
                engine: .redis,
                host: "127.0.0.1",
                port: instance.port,
                username: "",
                password: instance.settings["password"] ?? "",
                defaultDatabase: "",
                redisDB: 0,
                socketPath: nil,
                managedServiceID: instance.id
            )

        default:
            return nil
        }
    }

    public static func mergedConnections(
        managedServices: [ManagedServiceInstance],
        customConnections: [DatabaseConnectionConfig],
        paths: HerdyPaths = HerdyPaths()
    ) -> (managed: [DatabaseConnectionConfig], custom: [DatabaseConnectionConfig]) {
        let managed = managedServices.compactMap { connectionConfig(for: $0, paths: paths) }
        return (managed, customConnections)
    }

    public func testConnection(
        _ config: DatabaseConnectionConfig,
        sshSecrets: SSHRuntimeSecrets? = nil
    ) async throws -> String {
        if config.usesSSHTunnel {
            return try await sshTunnels.withEphemeralTunnel(for: config, sshSecrets: sshSecrets) { resolved in
                try await performEngineTest(resolved)
            }
        }
        return try await performEngineTest(config)
    }

    public func testConnectionUsingActiveTunnel(_ config: DatabaseConnectionConfig) async throws -> String {
        let resolved = try await sshTunnels.resolveConnection(config)
        return try await performEngineTest(resolved)
    }

    public func ensureSSHTunnel(for config: DatabaseConnectionConfig) async throws -> DatabaseConnectionConfig {
        try await sshTunnels.resolveConnection(config)
    }

    public func closeSSHTunnel(for connectionID: String) async {
        await sshTunnels.closeTunnel(for: connectionID)
    }

    public func closeAllSSHTunnelsSync() {
        sshTunnels.closeAllSync()
    }

    private func performEngineTest(_ config: DatabaseConnectionConfig) async throws -> String {
        switch config.engine {
        case .mysql:
            let ver = try await mysql.testConnection(config)
            return "MySQL \(ver)"
        case .postgresql:
            let ver = try await postgresql.testConnection(config)
            return ver
        case .redis:
            let info = try await redis.fetchServerInfo(config)
            return info.version.isEmpty ? "Redis Connected" : "Redis \(info.version)"
        }
    }
}
