import Foundation

public struct HerdyPaths: Equatable, Sendable {
    public let rootDir: URL

    public init(rootDir: URL? = nil) {
        if let rootDir {
            self.rootDir = rootDir
        } else if let envHome = ProcessInfo.processInfo.environment["HERDY_HOME"], !envHome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.rootDir = URL(fileURLWithPath: NSString(string: envHome).expandingTildeInPath, isDirectory: true)
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.rootDir = appSupport.appendingPathComponent("Herdy", isDirectory: true)
        }
    }

    public var configFile: URL {
        rootDir.appendingPathComponent("config.json", isDirectory: false)
    }

    public var caddyDir: URL {
        rootDir.appendingPathComponent("caddy", isDirectory: true)
    }

    public var caddyfilePath: URL {
        caddyDir.appendingPathComponent("Caddyfile", isDirectory: false)
    }

    public var caddyDataDir: URL {
        caddyDir.appendingPathComponent("data", isDirectory: true)
    }

    public var caddyConfigDir: URL {
        caddyDir.appendingPathComponent("config", isDirectory: true)
    }

    public var fpmDir: URL {
        rootDir.appendingPathComponent("fpm", isDirectory: true)
    }

    public var runDir: URL {
        rootDir.appendingPathComponent("run", isDirectory: true)
    }

    public var logsDir: URL {
        rootDir.appendingPathComponent("logs", isDirectory: true)
    }

    public var servicesDir: URL {
        rootDir.appendingPathComponent("services", isDirectory: true)
    }

    public var binDir: URL {
        rootDir.appendingPathComponent("bin", isDirectory: true)
    }

    public var updatesDir: URL {
        rootDir.appendingPathComponent("updates", isDirectory: true)
    }

    public var cloudflaredQuickConfigPath: URL {
        runDir.appendingPathComponent("cloudflared-quick.yml", isDirectory: false)
    }

    public var reverbRuntimeDir: URL {
        servicesDir.appendingPathComponent("reverb-runtime", isDirectory: true)
    }

    public func serviceDataDir(for instanceID: String) -> URL {
        servicesDir.appendingPathComponent(instanceID, isDirectory: true).appendingPathComponent("data", isDirectory: true)
    }

    public func serviceConfigDir(for instanceID: String) -> URL {
        servicesDir.appendingPathComponent(instanceID, isDirectory: true).appendingPathComponent("config", isDirectory: true)
    }

    public func ensureDirectories() throws {
        let fm = FileManager.default
        let dirs = [rootDir, caddyDir, caddyDataDir, caddyConfigDir, fpmDir, runDir, logsDir, servicesDir, binDir, updatesDir]
        for dir in dirs {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
