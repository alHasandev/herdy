#!/bin/zsh
# Read-only inventory. A running service may still be needed by a site.
emulate -L zsh
setopt pipefail
root="$HOME/Library/Application Support/Herdy"
print '=== LaunchAgents (PID, exit status, label) ==='
jobs_list=$(launchctl list) || exit 1
print -r -- "$jobs_list" | awk '$3 ~ /herdy|^sh\.brew\.|^homebrew\.mxcl\./'
for file in ~/Library/LaunchAgents/*herdy*.plist(N); do
    label=$(plutil -extract Label raw "$file") || continue
    if ! print -r -- "$jobs_list" | awk -v label="$label" '$3 == label {found=1} END {exit !found}'; then
        print -r -- "Unloaded: $file"
    fi
done
print '=== PostgreSQL (including socket-only servers) ==='
processes=$(ps -U "$USER" -o pid=,comm=) || exit 1
while read -r pid binary; do
    [[ ${binary:t} == postgres ]] || continue
    dir=$(lsof -a -p "$pid" -d cwd -Fn | sed -n 's/^n//p')
    if [[ -z "$dir" || ! -r "$dir/postmaster.pid" || $(head -1 "$dir/postmaster.pid") != "$pid" ]]; then
        print "PID $pid: data directory unverified"
        continue
    fi
    case "$dir" in
        /private/tmp/*|/private/var/folders/*) origin='TEMP - inspect before stopping' ;;
        "$root"/*) origin='Herdy' ;;
        *) origin='Other' ;;
    esac
    print -r -- "$origin | PID $pid | PG $(cat "$dir/PG_VERSION") | port $(sed -n '4p' "$dir/postmaster.pid") | $dir"
    if [[ "$origin" == TEMP* && -x "${binary:h}/pg_ctl" ]]; then
        print -r -- "  Manual smart stop: ${(q)binary:h}/pg_ctl -D ${(q)dir} stop -m smart -w"
    fi
done <<< "$processes"
print '=== Local service TCP listeners ==='
lsof -nP -iTCP -sTCP:LISTEN | awk 'NR==1 || tolower($1) ~ /^(postgres|mysqld|redis|mariadb|minio|mailpit|caddy|php|valkey|mongo|meili|herdy)/ {print $1,$2,$9}'
