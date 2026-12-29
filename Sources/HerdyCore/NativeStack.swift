import Foundation

public enum NativeStack {
    static let pgDirs = ["/opt/homebrew", "/usr/local"].flatMap { prefix in
        ["18", "17", "16", "15", "14"].map { prefix + "/opt/postgresql@" + $0 + "/bin" }
    }
    static var search: [String] {
        let home = NSHomeDirectory()
        return pgDirs + [
            home + "/.cargo/bin", home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin",
            "/bin",
        ]
    }

    public static func missing(_ profile: NativeProfile, path: String) -> [RequirementStatus] {
        var needs: [(String, String?)] = [("cargo", "rust"), ("nsh", nil), ("caddy", "caddy")]
        if profile.postgres {
            for name in ["pg_ctl", "psql", "pg_dump", "pg_restore", "initdb"] {
                needs.append((name, "postgresql@18"))
            }
        }
        if profile.mail { needs.append(("mailpit", "mailpit")) }
        if ProjectFiles(path).file("tests/web-build.mjs") != nil { needs.append(("node", "node")) }
        var formulas = Set<String>()
        return needs.compactMap { name, formula in
            guard
                !search.contains(where: { FileManager.default.isExecutableFile(atPath: $0 + "/" + name) })
            else { return nil }
            if let formula, !formulas.insert(formula).inserted { return nil }
            return RequirementStatus(id: name, name: name, installed: false, brewFormula: formula)
        }
    }

    public static func importLegacy(_ paths: HerdyPaths, path: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.environment = ["PATH": search.joined(separator: ":"), "HOME": NSHomeDirectory()]
        process.arguments = [
            "-fc", prelude + "\n" + NativeDatabase.prepare, "import",
            paths.rootDir.appendingPathComponent("native-postgres").path,
            NativeDatabase.key(path), NativeDatabase.legacy(path).path, "import", "",
        ]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
    }

    static let prelude = #"""
        set -e
        dbroot="$1"
        key="$2"
        legacy="$3"
        mode="$4"
        revision="$5"
        migrate=0
        """#

    static func mailPorts(for site: DetectedSite) throws -> (smtp: Int, ui: Int) {
        var reserved = Set([site.port, site.apiPort].compactMap { $0 })
        func choose(_ variable: String, _ preferred: Int) throws -> Int {
            let explicit = site.env[variable]
            let options = explicit.map { [Int($0) ?? 0] } ?? Array(preferred...preferred + 50)
            guard
                let port = options.first(where: {
                    (1...65535).contains($0) && !reserved.contains($0) && !ExposeBridge.hasListener(on: $0)
                })
            else {
                throw NSError(
                    domain: "Herdy", code: 2,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Mailpit needs a free loopback port. Check " + variable + "."
                    ])
            }
            reserved.insert(port)
            return port
        }
        return try (choose("MAIL_PORT", 1025), choose("HERDY_MAIL_UI_PORT", 8025))
    }

    static func arguments(_ site: DetectedSite, paths: HerdyPaths) throws -> [String] {
        guard let profile = site.nativeProfile, let port = site.port, (1...65535).contains(port),
            !profile.localOnly || profile.fixedPort == port
                || (site.https && site.env["LOCAL_PILOT_PORT"] == String(port)),
            let current = NativeProfile.discover(site.path), current == profile
        else {
            throw NSError(
                domain: "Herdy", code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey: "Native profile changed or incomplete. Refresh Quick Config."
                ])
        }
        let files = NativeDatabase.schema(site.path, profile)
        let revision = files.isEmpty ? "" : try NativeDatabase.fingerprint(files)
        let managed = profile.postgres && site.env["DATABASE_URL"] == nil
        var script = prelude + "\n"
        if managed { script += NativeDatabase.prepare + "\n" }
        script += #"""
            root="$PWD"
            client="$6"
            server="$7"
            binary="$8"
            export SERVER_HOST=127.0.0.1 SERVER_PORT="$PORT"
            echo "[native] Building NSH web"
            (cd "$root/$client" && nsh package --target web -o "$root/dist/web")
            """# + "\n"
        if ProjectFiles(site.path).file("tests/web-build.mjs") != nil {
            script += "node tests/web-build.mjs\n"
        }
        script += #"""
            cd "$root/$server"
            echo "[native] Building Rust"
            cargo build --bin "$binary"
            target=$(cargo metadata --format-version=1 --no-deps | /usr/bin/plutil -extract target_directory raw -o - -)
            app="$target/debug/$binary"
            [[ -x "$app" ]] || exit 1
            """# + "\n"
        if profile.laravel {
            script += #"""
                mkdir -p storage/framework/{cache,sessions,views} storage/logs
                export APP_ENV=local DB_CONNECTION=pgsql CACHE_STORE=database SESSION_DRIVER=database QUEUE_CONNECTION=database
                if [[ "$migrate" == 1 ]]; then
                    "$app" migrate --force
                fi
                """# + "\n"
        }
        script += recovery + "\n"
        if profile.mail {
            let ports = try mailPorts(for: site)
            script += "export MAIL_PORT=\(ports.smtp) HERDY_MAIL_UI_PORT=\(ports.ui)\n"
            script += #"""
                export MAIL_HOST=127.0.0.1 MAIL_MAILER=smtp
                export MAIL_PORT="${MAIL_PORT:-1025}"
                mailui="${HERDY_MAIL_UI_PORT:-8025}"
                echo "[native] Mailpit http://127.0.0.1:$mailui (SMTP $MAIL_PORT)"
                recover Mailpit mailpit --listen "127.0.0.1:$mailui" --smtp "127.0.0.1:$MAIL_PORT" &
                children+=($!)
                """# + "\n"
        }
        script += profile.laravel ? "\"$app\" serve &\n" : "\"$app\" &\n"
        script += #"""
            mainpid=$!
            children+=($mainpid)
            zmodload zsh/net/tcp
            for attempt in {1..300}; do
                kill -0 "$mainpid" || exit 1
                if ztcp 127.0.0.1 "$PORT" 2>/dev/null; then
                    ztcp -c "$REPLY"
                    break
                fi
                sleep 0.2
            done
            if ! ztcp 127.0.0.1 "$PORT" 2>/dev/null; then
                echo "[native] API readiness timed out" >&2
                exit 1
            fi
            ztcp -c "$REPLY"
            if [[ "$migrate" == 1 ]]; then
                printf %s "$revision" > "$project/reviewed"
                : > "$project/pending"
            fi
            echo "[native] Ready"
            """# + "\n"
        if profile.worker {
            script +=
                "recover Worker \"$app\" queue:work \(profile.workerOptions.joined(separator: " ")) &\nchildren+=($!)\n"
        }
        if profile.scheduler {
            script += "recover Scheduler \"$app\" schedule:work &\nchildren+=($!)\n"
        }
        for (index, command) in site.serviceCommands.enumerated() {
            script +=
                "recover Service\(index) /bin/zsh -c '\(command.replacingOccurrences(of: "'", with: "'\\''"))' &\nchildren+=($!)\n"
        }
        script += "wait \"$mainpid\"\n"
        return [
            "-fc", script, "native", paths.rootDir.appendingPathComponent("native-postgres").path,
            NativeDatabase.key(site.path), NativeDatabase.legacy(site.path).path, "start", revision,
            profile.client, profile.server, profile.package,
        ]
    }

    static let recovery = #"""
        typeset -a children
        cleanup() {
            trap - EXIT
            trap '' INT TERM HUP
            for pid in "$children[@]"; do kill -TERM "$pid" 2>/dev/null || true; done
            wait || true
        }
        trap cleanup EXIT
        trap 'exit 143' TERM INT HUP
        recover() {
            local label="$1" child delay
            shift
            trap - EXIT
            trap '[[ -z "$child" ]] || kill -TERM "$child" 2>/dev/null; exit 0' INT TERM HUP
            for delay in 0 1 3 10; do
                if (( delay )); then sleep "$delay"; fi
                "$@" &
                child=$!
                wait "$child" || true
                child=""
            done
            echo "[Degraded] $label stopped after 3 retries" >&2
        }
        """#
}
