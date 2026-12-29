import Foundation

public struct ServerQuickConfig: Equatable {
    public let title: String
    public let command: String
    public let port: Int?

    public static func options(projectPath: String) -> [Self] {
        let files = ProjectFiles(projectPath)
        func exists(_ path: String) -> Bool {
            files.file(path) != nil
        }
        // Only fixed relative paths enter shell commands.
        let folders = ["", "frontend/", "backend/", "web/", "api/", "client/", "server/",
                       "apps/web/", "apps/client/", "apps/server/", "apps/api/", "apps/frontend/", "apps/backend/"]
        let nsh = folders.filter { exists($0 + "nsh.json") }
        func prefix(_ folder: String) -> String {
            folder.isEmpty ? "" : "cd \(folder.dropLast()) && "
        }
        var result: [Self] = []
        if let file = DockerOutputParser.discoverComposeFiles(in: projectPath).first,
           let yaml = files.read(URL(fileURLWithPath: file).lastPathComponent) {
            let builds = nsh.filter { yaml.contains("./" + $0 + ".nsh/out/") }
                .map { "(" + prefix($0) + "nsh package --target web) && " }.joined()
            let command = builds + "docker compose up --build"
            let ports = publishedPorts(yaml)
            for port in ports {
                result.append(Self(title: "Docker Compose · \(port.host) → \(port.container)",
                                   command: command, port: port.host))
            }
            if ports.isEmpty {
                result.append(Self(title: "Docker Compose · enter host port", command: command, port: nil))
            }
        }
        for folder in folders {
            let label = folder.isEmpty ? "" : " · " + folder.dropLast()
            if nsh.contains(folder) {
                result.append(Self(title: "NSH Web" + label,
                                   command: prefix(folder) + "nsh run --target web --port $HERDY_UPSTREAM_PORT", port: nil))
            }
            if exists(folder + "Cargo.toml") {
                let cargo = files.read(folder + "Cargo.toml") ?? ""
                let command: String
                if exists(folder + "Trunk.toml") {
                    command = "trunk serve --address 127.0.0.1 --port $HERDY_UPSTREAM_PORT"
                } else if cargo.lowercased().contains("leptos") {
                    command = "LEPTOS_SITE_ADDR=127.0.0.1:$HERDY_UPSTREAM_PORT cargo leptos watch"
                } else {
                    command = "SERVER_HOST=127.0.0.1 SERVER_PORT=$HERDY_UPSTREAM_PORT PORT=$HERDY_UPSTREAM_PORT cargo run"
                }
                result.append(Self(title: "Rust" + label, command: prefix(folder) + command, port: nil))
            }
        }
        return result
    }

    // Recognize literal short-form mappings only. Never evaluate Compose interpolation.
    private static func publishedPorts(_ yaml: String) -> [(host: Int, container: Int)] {
        var indent: Int?
        var ports: [(host: Int, container: Int)] = []
        for line in yaml.components(separatedBy: .newlines) {
            let value = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            if value.isEmpty { continue }
            let depth = line.prefix { $0 == " " }.count
            if value == "ports:" {
                indent = depth
                continue
            }
            guard let indentLevel = indent else { continue }
            if depth < indentLevel || (depth == indentLevel && !value.hasPrefix("-")) {
                indent = nil
                continue
            }
            guard let match = value.wholeMatch(of: #/-\s+["']?(?:(?:127\.0\.0\.1|0\.0\.0\.0):)?([0-9]+):([0-9]+)(?:\/tcp)?["']?/#),
                  let host = Int(match.1), let container = Int(match.2),
                  (1...65535).contains(host), (1...65535).contains(container),
                  !ports.contains(where: { $0.host == host }) else { continue }
            ports.append((host, container))
        }
        let web = ports.filter { $0.container == 80 }
        return web.isEmpty ? ports : web
    }
}
