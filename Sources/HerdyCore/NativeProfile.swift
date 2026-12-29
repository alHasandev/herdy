import Foundation

/// Manifest reads are bounded and never follow a link outside the checkout.
struct ProjectFiles {
    let root: URL
    init(_ path: String) { root = URL(fileURLWithPath: path).resolvingSymlinksInPath() }
    func file(_ relative: String) -> URL? {
        guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else {
            return nil
        }
        let url = root.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(root.path + "/"),
            let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            info.isRegularFile == true, (info.fileSize ?? Int.max) <= 524288
        else { return nil }
        return url
    }
    func read(_ relative: String) -> String? {
        file(relative).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
    func json(_ relative: String) -> [String: Any]? {
        guard let raw = read(relative) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
    }
    var directories: [String] {
        var result = ["."]
        for parent in [".", "apps", "packages", "services"] {
            let url = root.appendingPathComponent(parent).resolvingSymlinksInPath()
            guard url.path == root.path || url.path.hasPrefix(root.path + "/") else { continue }
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            for name in entries.sorted().prefix(128)
            where !name.hasPrefix(".") && !["target", "node_modules", "dist", "build"].contains(name) {
                result.append(parent == "." ? name : parent + "/" + name)
            }
        }
        return result
    }
}

public struct NativeProfile: Equatable, Sendable {
    public static let command = "herdy:nsh-rust"
    public let client: String
    public let server: String
    public let output: String
    public let embedded: Bool
    public let localOnly: Bool
    public let laravel: Bool
    public let worker: Bool
    public let workerOptions: [String]
    public let scheduler: Bool
    public let mail: Bool
    public let postgres: Bool
    public let apiPrefix: String
    public let package: String
    public let localOrigin: String?
    public let secureOrigin: String?
    public var fixedPort: Int? { localOrigin.flatMap { URL(string: $0)?.port } }
    public var services: [String] {
        ["NSH Web", "Rust", "Caddy"]
            + [(postgres, "PostgreSQL"), (mail, "Mailpit"), (worker, "Worker"), (scheduler, "Scheduler")]
            .compactMap { $0.0 ? $0.1 : nil }
    }

    public static func discover(_ path: String, settings: SiteOverride? = nil) -> NativeProfile? {
        let files = ProjectFiles(path)
        let config = settings ?? HerdyTomlParser.parse(files.read("herdy.toml") ?? "")
        guard config.profile == nil || config.profile == "nsh-rust" else { return nil }
        let dirs = files.directories
        func directory(_ explicit: String?, _ file: String) -> String? {
            let matches = (explicit.map { [$0] } ?? dirs).filter { files.file($0 + "/" + file) != nil }
            return matches.count == 1 ? matches.first : nil
        }
        guard let client = directory(config.clientDir, "nsh.json"),
            let server = directory(config.serverDir, "Cargo.toml"),
            let name = files.json(client + "/nsh.json")?["name"] as? String,
            !name.isEmpty, ![".", ".."].contains(name), !name.contains("/"),
            name.range(of: #"^[\p{L}\p{N} _.-]+$"#, options: .regularExpression) != nil,
            let cargo = files.read(server + "/Cargo.toml"),
            let package = cargo.capture(
                #"(?ms)^\[package\][^\[]*?^\s*name\s*=\s*["']([a-zA-Z0-9_-]+)["']"#)
        else { return nil }
        let main = files.read(server + "/src/main.rs") ?? ""
        let local = main.contains("LOCAL_PILOT") && main.contains("ORIGIN")
        let embedded = config.webMode.map { $0 == "embedded" } ?? main.contains("WEB_ROOT")
        let laravel = cargo.contains("laravel-rust") && main.contains("configure().run()")
        let compose = ["docker-compose.yml", "docker-compose.yaml", "compose.yml", "compose.yaml"]
            .compactMap(files.read).joined(separator: "\n")
        // Read only supported flags from the worker command. Compose is never evaluated.
        let workerLine =
            compose.split(separator: "\n").first {
                !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") && $0.contains("queue:work")
            }.map(String.init) ?? ""
        var options = [String]()
        if let queues = workerLine.capture(#"--queue=([a-zA-Z0-9_-]+(?:,[a-zA-Z0-9_-]+)*)"#) {
            options.append("--queue=" + queues)
        }
        if let amount = workerLine.capture(#"--concurrency=([0-9]+)"#).flatMap(Int.init), (1...32).contains(amount)
        {
            options.append("--concurrency=" + String(amount))
        }
        let prefix = config.apiPrefix ?? "/api/"
        guard
            files.root.appendingPathComponent("dist/web/" + name).resolvingSymlinksInPath().path
                .hasPrefix(files.root.path + "/")
        else { return nil }
        guard prefix.range(of: #"^/[A-Za-z0-9_-]+/$"#, options: .regularExpression) != nil,
            config.webMode.map({ ["embedded", "static-proxy"].contains($0) }) ?? true
        else { return nil }
        return Self(
            client: client, server: server, output: "dist/web/" + name,
            embedded: embedded, localOnly: local, laravel: laravel,
            worker: laravel && !workerLine.isEmpty, workerOptions: options,
            scheduler: laravel && compose.contains("schedule:work"),
            mail: compose.lowercased().contains("mailpit"),
            postgres: config.database.map { $0 == "shared-postgres" } ?? cargo.contains("postgres"),
            apiPrefix: prefix, package: package,
            localOrigin: local ? main.capture(#""(http://127\.0\.0\.1:\d+)""#) : nil,
            secureOrigin: local ? main.capture(#""(https://[a-zA-Z0-9.-]+\.test)""#) : nil)
    }
}

extension String {
    func capture(_ pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self)),
            let range = Range(match.range(at: 1), in: self)
        else { return nil }
        return String(self[range])
    }
}
