import CryptoKit
import Foundation

public enum NativeDatabase {
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(10).map { String(format: "%02x", $0) }.joined()
    }
    static func key(_ path: String) -> String {
        digest(Data(URL(fileURLWithPath: path).resolvingSymlinksInPath().path.utf8))
    }
    public static func directory(_ paths: HerdyPaths, _ path: String) -> URL {
        paths.rootDir.appendingPathComponent("native-postgres/projects/" + key(path))
    }
    public static func legacy(_ path: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            ".herdy/postgres/" + key(path))
    }
    public static func schema(_ path: String, _ profile: NativeProfile) -> [URL] {
        let root = URL(fileURLWithPath: path).appendingPathComponent(profile.server)
        let folder = profile.laravel ? root.appendingPathComponent("database/migrations") : root
        let main = ProjectFiles(path).read(profile.server + "/src/main.rs") ?? ""
        // Rust applications own their startup SQL. Review referenced inputs only.
        let startup = main.contains("batch_execute") && main.contains("include_str!")
        let files =
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
            ?? []
        return files.filter { file in
            let referenced =
                startup && main.contains("include_str!(\"../" + file.lastPathComponent + "\")")
            return
                ((profile.laravel && ["sql", "rs"].contains(file.pathExtension))
                || (referenced && file.pathExtension == "sql"))
                && file.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/")
        }
        .sorted { $0.path < $1.path }
    }
    static func fingerprint(_ files: [URL]) throws -> String {
        var input = Data()
        for file in files {
            input.append(Data(file.lastPathComponent.utf8))
            input.append(contentsOf: SHA256.hash(data: try Data(contentsOf: file)))
        }
        return digest(input)
    }
    public static func pending(_ paths: HerdyPaths, _ path: String) -> String? {
        guard
            let value = try? String(
                contentsOf: directory(paths, path).appendingPathComponent("pending"), encoding: .utf8),
            !value.isEmpty
        else { return nil }
        return value
    }
    public static func approve(_ paths: HerdyPaths, _ path: String, revision: String) throws {
        let folder = directory(paths, path)
        guard let profile = NativeProfile.discover(path),
            try fingerprint(schema(path, profile)) == revision,
            pending(paths, path) == revision,
            revision.range(of: "^[0-9a-f]{20}$", options: .regularExpression) != nil,
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(revision + ".dump").path)
        else { throw CocoaError(.fileReadCorruptFile) }
        try revision.write(
            to: folder.appendingPathComponent("approved"), atomically: true, encoding: .utf8)
    }

    static let prepare = #"""
        umask 077
        unset PGHOST PGUSER PGDATABASE PGPORT PGSERVICE PGPASSWORD PGOPTIONS PGHOSTADDR PGSERVICEFILE
        export PGCONNECT_TIMEOUT=5 LC_ALL=C
        mkdir -p "$dbroot/projects/$key"
        project="$dbroot/projects/$key"
        zmodload zsh/system
        touch "$dbroot/lock"
        zsystem flock -t 60 -f lockfd "$dbroot/lock"
        if [[ ! -s "$dbroot/password" ]]; then
            /usr/bin/openssl rand -hex 32 > "$dbroot/password"
        fi
        export PGPASSWORD="$(<"$dbroot/password")" PGUSER=herdy PGHOST=127.0.0.1
        if [[ ! -e "$dbroot/data/PG_VERSION" ]]; then
            initdb -D "$dbroot/data" -U herdy --pwfile="$dbroot/password" --auth=scram-sha-256 --encoding=UTF8 --locale=C >/dev/null
        fi
        if [[ ! -s "$dbroot/port" ]]; then
            echo $(( 42000 + RANDOM % 10000 )) > "$dbroot/port"
        fi
        export PGPORT="$(<"$dbroot/port")"
        [[ "$PGPORT" == <42000-51999> ]] || exit 1
        if ! pg_ctl -D "$dbroot/data" status >/dev/null; then
            pg_ctl -D "$dbroot/data" -l "$dbroot/server.log" -o "-h 127.0.0.1 -k '' -p $PGPORT" -w start || { tail -6 "$dbroot/server.log" >&2; exit 1; }
        fi
        admin() { psql -X -qAt -v ON_ERROR_STOP=1 -d postgres "$@"; }
        role="app_$key"
        dbname="site_$key"
        if [[ ! -s "$project/password" ]]; then
            /usr/bin/openssl rand -hex 32 > "$project/password"
        fi
        secret="$(<"$project/password")"
        [[ "$secret" =~ '^[0-9a-f]{64}$' ]] || exit 1
        if [[ "$(admin -c "SELECT count(*) FROM pg_roles WHERE rolname='$role'")" == 0 ]]; then
            print -r -- "CREATE ROLE $role LOGIN PASSWORD '$secret'" | admin
        fi
        if [[ -s "$project/database" ]]; then
            dbname="$(<"$project/database")"
            [[ "$dbname" == site_$key* && "$dbname" != *[^a-z0-9_]* ]] || exit 1
        elif [[ -f "$legacy/data/PG_VERSION" && "$mode" != import ]]; then
            echo "Existing private data found. Open Quick Config to review migration." >&2
            exit 1
        fi
        new=0
        if [[ "$mode" == import ]]; then
            [[ ! -e "$project/database" && -f "$legacy/data/PG_VERSION" ]] || exit 1
            oldctl="$(dirname "$(command -v pg_ctl)")/pg_ctl"
            major="$(<"$legacy/data/PG_VERSION")"
            [[ "$major" == <10-99> ]] || exit 1
            for dir in /opt/homebrew/opt /usr/local/opt; do
                if [[ -x "$dir/postgresql@$major/bin/pg_ctl" ]]; then oldctl="$dir/postgresql@$major/bin/pg_ctl"; break; fi
            done
            if [[ -e "$legacy/data/postmaster.pid" ]] || "$oldctl" -D "$legacy/data" status >/dev/null; then
                echo "Stop the private database before importing." >&2
                exit 1
            fi
            copy="$project/source-$RANDOM"
            mkdir "$copy"
            if [[ -n "$(find "$legacy/data" -type l -print -quit)" ]]; then
                echo "Linked database files require manual migration." >&2
                exit 1
            fi
            cp -Rp "$legacy/data" "$copy/data"
            [[ ! -e "$legacy/data/postmaster.pid" && ! -e "$copy/data/postmaster.pid" ]] || exit 1
            socket=$(mktemp -d /tmp/herdy-pg.XXXXXXXX)
            "$oldctl" -D "$copy/data" -l "$copy/server.log" -o "-h '' -k $socket -p 5432" -w start
            trap '"$oldctl" -D "$copy/data" -m fast -w stop' EXIT
            pg_dump -h "$socket" -p 5432 -U herdy -d postgres -Fc -f "$copy/backup.dump"
            counts() {
                psql -X -qAt -v ON_ERROR_STOP=1 "$@" <<'SQL'
        SELECT format('SELECT %L, count(*) FROM %I.%I', schemaname||'.'||tablename, schemaname,tablename)
          FROM pg_tables WHERE schemaname NOT IN ('pg_catalog','information_schema') ORDER BY 1
        \gexec
        SELECT schemaname,sequencename,last_value FROM pg_sequences ORDER BY 1,2;
        SQL
            }
            counts -h "$socket" -p 5432 -U herdy -d postgres > "$copy/before"
            "$oldctl" -D "$copy/data" -m fast -w stop
            rmdir "$socket"
            trap - EXIT
            dbname="site_$key"_"$RANDOM"
        fi
        if [[ "$(admin -c "SELECT count(*) FROM pg_database WHERE datname='$dbname'")" == 0 ]]; then
            [[ ! -e "$project/database" ]] || exit 1
            admin -c "CREATE DATABASE $dbname OWNER $role"
            new=1
        fi
        admin -c "REVOKE CONNECT ON DATABASE $dbname FROM PUBLIC"
        export PGUSER="$role" PGPASSWORD="$secret" PGDATABASE="$dbname"
        if [[ "$mode" == import ]]; then
            [[ "$new" == 1 ]] || exit 1
            pg_restore --exit-on-error --single-transaction --no-owner --no-acl -d "$dbname" "$copy/backup.dump"
            counts -d "$dbname" > "$copy/after"
            cmp "$copy/before" "$copy/after"
            new=0
        fi
        psql -X -qAt -v ON_ERROR_STOP=1 -c 'SELECT 1' >/dev/null
        print -r -- "$dbname" > "$project/database.tmp"
        mv "$project/database.tmp" "$project/database"
        if [[ "$mode" == import ]]; then
            echo "Import verified. Original data and backup preserved."
            exit 0
        fi
        if [[ -n "$revision" && "$revision" != "$(cat "$project/reviewed" 2>/dev/null || true)" ]]; then
            if [[ "$new" != 1 && ( "$revision" != "$(cat "$project/approved" 2>/dev/null || true)" || ! -s "$project/$revision.dump" ) ]]; then
                pg_dump -Fc -f "$project/$revision.tmp"
                pg_restore -l "$project/$revision.tmp" >/dev/null
                mv "$project/$revision.tmp" "$project/$revision.dump"
                printf %s "$revision" > "$project/pending"
                echo "Schema changed. Review backup and approve in Quick Config." >&2
                exit 1
            fi
            if [[ "$new" != 1 ]]; then
                pg_restore -l "$project/$revision.dump" >/dev/null
            fi
            migrate=1
            : > "$project/approved"
        fi
        export DATABASE_URL="postgresql://$role:$secret@127.0.0.1:$PGPORT/$dbname"
        unset PGPASSWORD PGDATABASE PGUSER PGHOST PGPORT secret LC_ALL
        zsystem flock -u "$lockfd"
        """#
}
