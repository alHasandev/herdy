#!/bin/bash
# Run the optional native integration tests on disposable copies of the two reference projects.
set -euo pipefail
cd "$(dirname "$0")/.."
lms="${1:-../lms}"
portal="${2:-../portal-tamu-digital}"
mailpit="${HERDY_TEST_MAILPIT_BIN:-$(dirname "$(command -v mailpit || true)")}"
if [[ ! -x "$mailpit/mailpit" ]]; then
    echo 'Install Mailpit or set HERDY_TEST_MAILPIT_BIN to its bin directory.' >&2
    exit 1
fi
for tool in nsh cargo caddy node rsync; do
    command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
done
fixtures="$(mktemp -d /private/tmp/herdy-native.XXXXXX)"
trap 'rm -rf -- "$fixtures"' EXIT
mkdir -p "$fixtures/one/apps" "$fixtures/one/tests" "$fixtures/two"
copy_sources() {
    rsync -a --safe-links --exclude='.env*' --exclude='.git' --exclude=target --exclude='.nsh' \
        --exclude=storage --exclude='*.pem' --exclude='*.key' --exclude=node_modules "$1" "$2/"
}
copy_sources "$lms/apps/client" "$fixtures/one/apps"
copy_sources "$lms/apps/server" "$fixtures/one/apps"
copy_sources "$portal/frontend" "$fixtures/two"
copy_sources "$portal/backend" "$fixtures/two"
cp "$lms/tests/web-build.mjs" "$fixtures/one/tests/"
cp "$portal/docker-compose.yml" "$fixtures/two/"
# Compile first so that the test timeout only measures launch and readiness.
for server in "$fixtures/one/apps/server" "$fixtures/two/backend"; do
    (cd "$server" && cargo build --locked --offline)
done
HERDY_TEST_POSTGRES=1 HERDY_NATIVE_FIXTURES="$fixtures" HERDY_TEST_MAILPIT_BIN="$mailpit" \
    swift test --skip-update --filter NativeQuickConfigTests
