#!/usr/bin/env bash
set -euo pipefail

REPO="$1"
BUILD_NUMBER=1

if [[ $# -eq 2 ]]; then
    COMMIT="$2"
    if ! RELEASE_VERSION="$(git -C "$REPO" show "$COMMIT:VERSION" 2>/dev/null)"; then
        # Earlier Herdy builds used fixed bundle versions.
        printf '0.1.0\t1\t%s\n' "$COMMIT"
        exit 0
    fi
else
    COMMIT="$(git -C "$REPO" rev-parse --verify HEAD 2>/dev/null || true)"
    RELEASE_VERSION="${HERDY_VERSION:-$(cat "$REPO/VERSION")}"
fi

if [[ ! "$RELEASE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "ERROR: Herdy's release version must use major.minor.patch." >&2
    exit 1
fi

if [[ -n "$COMMIT" ]]; then
    if [[ "$(git -C "$REPO" rev-parse --is-shallow-repository)" == true ]]; then
        echo "ERROR: Build numbering requires full Git history. Run git fetch --unshallow first." >&2
        exit 1
    fi
    BUILD_NUMBER="$(git -C "$REPO" rev-list --count "$COMMIT")"
fi

printf '%s\t%s\t%s\n' "$RELEASE_VERSION" "$BUILD_NUMBER" "$COMMIT"
