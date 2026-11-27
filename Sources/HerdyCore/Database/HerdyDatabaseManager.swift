import Foundation

public struct HerdyDatabaseManager: Sendable {
    public let paths: HerdyPaths
    public let mysql: MySQLClient
    public let postgresql: PostgreSQLClient
    public let redis: RedisRESPClient
    public let dump: DatabaseDumpManager

    public init(paths: HerdyPaths = HerdyPaths()) {
        self.paths = paths
        self.mysql = MySQLClient(paths: paths)
        self.postgresql = PostgreSQLClient(paths: paths)
        self.redis = RedisRESPClient()
        self.dump = DatabaseDumpManager(paths: paths)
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

    public func testConnection(_ config: DatabaseConnectionConfig) async throws -> String {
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
