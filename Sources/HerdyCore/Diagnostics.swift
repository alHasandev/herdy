import Foundation

public enum Diagnostics {
    public static func checkPortConflict(port: Int) -> PortConflict? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        proc.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-F", "pcn"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let output = String(data: data, encoding: .utf8), !output.isEmpty else {
                return nil
            }
            var pid: Int32?
            var name: String?
            for line in output.components(separatedBy: .newlines) {
                if line.hasPrefix("p"), let parsed = Int32(line.dropFirst()) {
                    pid = parsed
                } else if line.hasPrefix("c") {
                    name = String(line.dropFirst())
                }
                if pid != nil && name != nil {
                    break
                }
            }
            if let name {
                return PortConflict(port: port, pid: pid, processName: name)
            }
        } catch {
            return nil
        }

        return nil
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
