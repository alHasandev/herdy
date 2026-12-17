import Foundation

enum ProjectServices {
    static let pilotCommand = "herdy:ruang-skd"
    static let pilotServerDirectory = "apps/server"
    static let pilotPort = 8731
    static let pilotURL = "http://127.0.0.1:8731"
    static let pilotDomain = "lms.test"

    static func isPilotProject(_ path: String) -> Bool {
        let root = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: root.appendingPathComponent("apps/client/nsh.json")),
              let client = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              client["id"] as? String == "dev.ruangskd.pilot",
              let cargo = try? String(contentsOf: root.appendingPathComponent("\(pilotServerDirectory)/Cargo.toml"), encoding: .utf8)
        else { return false }
        return cargo.contains(#""ruang-skd""#)
    }

    // All children stay in the supervisor's process group. Also clean up on
    // spontaneous exit of a service, when no explicit Stop was requested.
    static func launch(command: String, services: [String]) -> String {
        guard command == pilotCommand || !services.isEmpty else { return command }
        var script = #"""
        set -e
        typeset -a children
        cleanup() {
            trap - EXIT
            trap '' TERM INT HUP
            if [[ $(ps -o pgid= -p $$ | tr -d ' ') == "$$" ]]; then
                kill -TERM -- -$$ 2>/dev/null || true
            else
                for child in "${children[@]}"; do kill -TERM "$child" 2>/dev/null || true; done
            fi
            wait || true
        }
        trap cleanup EXIT
        trap 'exit 143' TERM INT HUP
        """#
        if command == pilotCommand { script += "\n" + pilotSetup }
        for service in services + [command == pilotCommand ? "cd \(pilotServerDirectory) && exec cargo run" : command] {
            let quoted = service.replacingOccurrences(of: "'", with: "'\\''")
            script += "\n/bin/zsh -c '\(quoted)' &\nchildren+=($!)"
        }
        return script + "\n" + #"""
        while true; do
            for child in "${children[@]}"; do
                if ! kill -0 "$child" 2>/dev/null; then
                    wait "$child"
                    exit 0
                fi
            done
            sleep 0.5
        done
        """#
    }

    static let pilotSetup = #"""
    export LOCAL_PILOT=1
    echo "[client] Building NSH web"
    (cd apps/client && nsh package --target web -o ../../dist/web)
    if [[ -f tests/web-build.mjs ]]; then node tests/web-build.mjs; fi
    if [[ -z "$DATABASE_URL" ]]; then
        key=$(printf %s "$PWD" | shasum -a 256 | cut -c1-20)
        db="$HOME/.herdy/postgres/$key"
        mkdir -p -m 700 "$db"
        db_ready() { pg_isready -q -h "$db" -p 5432 -U herdy -d postgres }
        if db_ready; then
            echo "[db] Reusing private PostgreSQL"
        else
            echo "[db] Starting private PostgreSQL"
            if [[ ! -f "$db/data/PG_VERSION" ]]; then
                initdb -D "$db/data" -U herdy --auth-local=trust --auth-host=reject --encoding=UTF8 --locale=C
            fi
            postgres -D "$db/data" -h '' -k "$db" -p 5432 &
            children+=($!)
            for attempt in {1..100}; do
                kill -0 "$children[1]" || exit 1
                if db_ready; then break; fi
                sleep 0.2
            done
        fi
        export DATABASE_URL="host='$db' port=5432 dbname=postgres user=herdy"
        psql -X "$DATABASE_URL" -c 'SELECT 1' >/dev/null
    fi
    echo "[server] Starting Ruang SKD"
    """#
}

extension DetectedSite {
    public var isLocalPilot: Bool { command == ProjectServices.pilotCommand }
}
