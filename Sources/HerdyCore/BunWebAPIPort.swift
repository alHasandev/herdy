import Foundation

struct BunWebAPIPort {
    let port: Int
    let url: URLComponents

    static func detect(in root: URL, command: String?, webPort: Int, environment: [String: String]) -> Self? {
        guard let launch = command?.components(separatedBy: " && ").last,
              launch.contains("bun"),
              let manifest = readManifest(root),
              let workspaces = manifest["workspaces"] as? [String],
              let scripts = manifest["scripts"] as? [String: String] else { return nil }
        var words = launch.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.first == "PORT=\(webPort)" { words.removeFirst() }
        if words.first == "HOST=127.0.0.1" { words.removeFirst() }
        if words == ["bun", "run", "dev"], let dev = scripts["dev"] {
            words = dev.split(whereSeparator: \.isWhitespace).map(String.init)
        }
        guard words.starts(with: ["bun", "run", "--parallel"]),
              words.count == 5,
              let first = scripts[words[3]], let second = scripts[words[4]] else { return nil }

        let tasks = [first, second].compactMap { task($0, in: root, workspaces: workspaces) }
        guard tasks.count == 2, tasks.contains(.api), tasks.contains(.web) else { return nil }

        // The same local endpoint must be configured on both sides before Herdy can edit it.
        let dotenv = localPortEnvironment(in: root)
        guard let port = (environment["APP_PORT"] ?? dotenv["APP_PORT"]).flatMap(Int.init),
              (1...65535).contains(port),
              let rawURL = environment["API_BASE_URL"] ?? dotenv["API_BASE_URL"],
              let url = URLComponents(string: rawURL),
              ["http", "https"].contains(url.scheme),
              ["localhost", "127.0.0.1"].contains(url.host),
              url.port == port, url.user == nil, url.password == nil else { return nil }
        return Self(port: port, url: url)
    }

    private enum Task { case web, api }

    private static func task(_ script: String, in root: URL, workspaces: [String]) -> Task? {
        var words = script.split(whereSeparator: \.isWhitespace).map(String.init)
        let directory: String
        let builtWeb: Bool
        if words.starts(with: ["node", "--env-file=.env"]), words.count == 3,
           words[2].hasSuffix("/build/index.js") {
            directory = String(words[2].dropLast("/build/index.js".count))
            builtWeb = true
        } else {
            if words.starts(with: ["bun", "--env-file=../../.env"]) { words.remove(at: 1) }
            guard words.starts(with: ["bun", "--cwd"]), words.count >= 4,
                  [["dev"], ["run", "dev"], ["start"], ["run", "start"]].contains(Array(words.dropFirst(3)))
            else { return nil }
            directory = words[2]
            builtWeb = false
        }

        let parts = directory.split(separator: "/")
        guard parts.count == 2,
              directory.range(of: #"^[a-zA-Z0-9_-]+/[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil,
              workspaces.contains(directory) || workspaces.contains("\(parts[0])/*")
        else { return nil }
        let package = root.appendingPathComponent(directory, isDirectory: true).resolvingSymlinksInPath()
        guard package.path.hasPrefix(root.resolvingSymlinksInPath().path + "/"),
              let manifest = readManifest(package) else { return nil }
        let dependencies = manifest["dependencies"] as? [String: String] ?? [:]
        if !builtWeb, dependencies["elysia"] != nil { return .api }

        let devDependencies = manifest["devDependencies"] as? [String: String] ?? [:]
        guard devDependencies["@sveltejs/kit"] != nil || dependencies["@sveltejs/kit"] != nil else { return nil }
        if builtWeb {
            return devDependencies["@sveltejs/adapter-node"] != nil || dependencies["@sveltejs/adapter-node"] != nil
                ? .web : nil
        }
        let scripts = manifest["scripts"] as? [String: String]
        guard ["vite", "vite dev", "vite serve"].contains(scripts?[words.last ?? ""] ?? "") else { return nil }
        for filename in ["vite.config.ts", "vite.config.js", "vite.config.mjs"] {
            if let config = try? String(contentsOf: package.appendingPathComponent(filename), encoding: .utf8),
               config.contains("process.env.PORT") {
                return .web
            }
        }
        return nil
    }

    private static func readManifest(_ directory: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("package.json")) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func localPortEnvironment(in root: URL) -> [String: String] {
        guard let contents = try? String(contentsOf: root.appendingPathComponent(".env"), encoding: .utf8) else {
            return [:]
        }
        let assignments = contents.components(separatedBy: .newlines).filter { line in
            let key = line.prefix { $0 != "=" }.trimmingCharacters(in: .whitespaces)
            return key == "APP_PORT" || key == "API_BASE_URL"
        }
        return HerdyTomlParser.parse("[env]\n" + assignments.joined(separator: "\n")).env ?? [:]
    }
}
