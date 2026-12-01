import Darwin
import Foundation

public enum Diagnostics {
    public static func checkPortConflict(port: Int, ipv4Address: String? = nil) -> PortConflict? {
        portConflicts(port: port, ipv4Address: ipv4Address).first
    }

    static func portConflicts(port: Int, ipv4Address: String?) -> [PortConflict] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        proc.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-F", "pcn"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        var conflicts: [PortConflict] = []
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard let output = String(data: data, encoding: .utf8), !output.isEmpty else {
                return []
            }
            var pid: Int32?
            var name: String?
            var seen = Set<Int32>()
            var wildcardMatches: Bool?
            for line in output.components(separatedBy: .newlines) {
                if line.hasPrefix("p"), let parsed = Int32(line.dropFirst()) {
                    pid = parsed
                    name = nil
                } else if line.hasPrefix("c") {
                    name = String(line.dropFirst())
                }
                guard let pid, let name, line.hasPrefix("n") else { continue }
                if let ipv4Address, line != "n\(ipv4Address):\(port)" {
                    guard line == "n*:\(port)" else { continue }
                    if wildcardMatches == nil { wildcardMatches = isIPv4PortInUse(port, at: ipv4Address) }
                    guard wildcardMatches == true else { continue }
                }
                if seen.insert(pid).inserted {
                    conflicts.append(PortConflict(port: port, pid: pid, processName: name))
                }
            }
        } catch {
            return []
        }

        return conflicts
    }

    private static func isIPv4PortInUse(_ port: Int, at address: String) -> Bool {
        guard let port = UInt16(exactly: port) else { return false }
        let addressSize = MemoryLayout<sockaddr_in>.size
        var socketAddress = sockaddr_in()
        socketAddress.sin_len = UInt8(addressSize)
        socketAddress.sin_family = sa_family_t(AF_INET)
        socketAddress.sin_port = port.bigEndian
        guard inet_pton(AF_INET, address, &socketAddress.sin_addr) == 1 else { return false }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        // lsof reports both dual-stack and IPv6-only wildcard listeners as "*".
        return withUnsafePointer(to: &socketAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(addressSize)) == -1 && errno == EADDRINUSE
            }
        }
    }

    public static func checkResolverStatus(tld: String, dnsPort: Int) -> ResolverStatus {
        let cleanTld = tld.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let path = "/etc/resolver/\(cleanTld)"
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
            return .missing
        }
        let hasLoopback = content.contains("127.0.0.1")
        let hasPort = content.contains("port \(dnsPort)") || (dnsPort == 53 && !content.contains("port "))
        if hasLoopback && hasPort {
            return .configuredForHerdy(port: dnsPort)
        }
        return .configuredExternal(contents: content.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func diagnose(
        config: HerdyConfig,
        caddyManager: CaddyManager,
        phpManager: PHPManager,
        ignoreManagedCaddy: Bool = false
    ) -> EnvironmentDiagnostics {
        let caddyPath = caddyManager.findCaddyBinary(overridePath: config.caddyBinaryPath)
        let caddyVersion = caddyPath.flatMap { caddyManager.readVersion(binaryPath: $0) }
        let phps = phpManager.discoverInstallations()

        let httpConflict = ignoreManagedCaddy ? nil : checkPortConflict(port: config.httpPort)
        let httpsConflict = ignoreManagedCaddy ? nil : checkPortConflict(port: config.httpsPort)
        let dnsConflict = checkPortConflict(port: config.dnsPort)
        let resolverStatus = checkResolverStatus(tld: config.tld, dnsPort: config.dnsPort)

        return EnvironmentDiagnostics(
            caddyPath: caddyPath,
            caddyVersion: caddyVersion,
            httpPortConflict: httpConflict,
            httpsPortConflict: httpsConflict,
            dnsPortConflict: dnsConflict,
            resolverStatus: resolverStatus,
            phpCount: phps.count
        )
    }

    public static func setupInstructions(config: HerdyConfig, caddyPath: String?) -> String {
        let tld = config.tld.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let caddyCmd = caddyPath ?? "/opt/homebrew/bin/caddy"
        var sections: [String] = []

        if caddyPath == nil {
            sections.append("""
            # 1. Install Caddy (for local auto-HTTPS & reverse proxy)
            brew install caddy
            """)
        }

        sections.append("""
        # 2. Configure macOS wildcard DNS resolver for *.\(tld) -> 127.0.0.1:\(config.dnsPort)
        sudo mkdir -p /etc/resolver
        printf "nameserver 127.0.0.1\\nport \(config.dnsPort)\\n" | sudo tee /etc/resolver/\(tld)
        """)

        sections.append("""
        # 3. Trust Caddy's local Root CA in macOS Keychain (run once after starting Herdy)
        XDG_DATA_HOME="$HOME/Library/Application Support/Herdy/caddy/data" \\
        XDG_CONFIG_HOME="$HOME/Library/Application Support/Herdy/caddy/config" \\
        "\(caddyCmd)" trust
        """)

        if config.httpPort != 80 || config.httpsPort != 443 {
            sections.append("""
            # Note: Herdy is configured to listen on HTTP :\(config.httpPort) and HTTPS :\(config.httpsPort).
            # Open sites at https://<site>.\(tld):\(config.httpsPort) (or stop any conflicting server on 80/443 and switch to Standard Ports).
            """)
        }

        return sections.joined(separator: "\n")
    }
}
