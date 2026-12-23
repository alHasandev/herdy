#!/usr/bin/env bash
# Publish the current GitHub main commit from macOS, without pushing a branch.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=alHasandev/herdy
export HERDY_RELEASE_REPO="$repo"

fail() { echo "Error: $*" >&2; exit 1; }
[[ $# == 0 ]] || fail "Usage: ./scripts/release-local.sh"
info=$(scripts/build-info.sh "$PWD" "$(git rev-parse HEAD)")
IFS=$'\t' read -r version build commit <<< "$info"
tag="v$version-build.$build"
dmg="Herdy-$version.dmg"
manifest=dist/herdy-release.json

check_source() {
    [[ $(git rev-parse HEAD) == "$commit" ]] || fail "HEAD changed"
    git diff --quiet HEAD -- || fail "Uncommitted tracked changes"
    [[ -z $(git ls-files --others --exclude-standard -- Sources Tests) ]] || fail "Untracked source or test files"
    [[ $(gh api "repos/$repo/commits/main" --jq .sha) == "$commit" ]] || fail "HEAD must match GitHub main"
    refs=$(gh api "repos/$repo/git/matching-refs/tags/$tag" --jq '.[].ref')
    if grep -Fxq "refs/tags/$tag" <<< "$refs"; then fail "$tag already exists"; fi
}

check_source
echo "Preparing $repo $tag from $commit"
swift test
scripts/build-dmg.sh
plist=dist/Herdy.app/Contents/Info.plist
check_field() {
    [[ $(plutil -extract "$2" raw "$1") == "$3" ]] || fail "Unexpected $2 in $1"
}
check_field "$plist" CFBundleShortVersionString "$version"
check_field "$plist" CFBundleVersion "$build"
check_field "$plist" HerdySourceCommit "$commit"
check_field "$manifest" version "$version"
check_field "$manifest" build "$build"
check_field "$manifest" commit "$commit"
check_field "$manifest" arch "$(uname -m)"
check_field "$manifest" asset "$dmg"
(cd dist && shasum -a 256 -c "$dmg.sha256")
check_field "$manifest" sha256 "$(shasum -a 256 "dist/$dmg" | awk '{print $1}')"

check_source
gh release create "$tag" "dist/$dmg" "dist/$dmg.sha256" "$manifest" \
    --repo "$repo" --target "$commit" --title "Herdy $version (build $build)" \
    --notes "$(git log -1 --format=%s "$commit")" --generate-notes --latest
[[ $(gh release view --repo "$repo" --json tagName --jq .tagName) == "$tag" ]] || fail "Check latest release"
gh release view "$tag" --repo "$repo" --json url,assets --jq '.url, .assets[].name'
