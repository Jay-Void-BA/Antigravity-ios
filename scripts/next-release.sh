#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

XCCONFIG=version.xcconfig
part=patch
requested_build=

while [ $# -gt 0 ]; do
    case "$1" in
        --part)         shift; part="${1:-patch}" ;;
        --build-number) shift; requested_build="${1:-}" ;;
        *)              echo "unknown option: $1" >&2; exit 1 ;;
    esac
    shift
done

current=$(sed -n 's/^MARKETING_VERSION = //p' "$XCCONFIG" | tr -d ' ')
build=$(sed -n 's/^CURRENT_PROJECT_VERSION = //p' "$XCCONFIG" | tr -d ' ')
[ -n "$current" ] && [ -n "$build" ] || { echo "cannot read $XCCONFIG" >&2; exit 1; }

highest=$build
for manifest in releases/*-build*.json; do
    [ -f "$manifest" ] || continue
    b=$(sed -n 's/.*"build": *\([0-9][0-9]*\).*/\1/p' "$manifest" | head -1)
    if [ -n "$b" ] && [ "$b" -gt "$highest" ]; then highest=$b; fi
done
for tag in $(git tag -l 'v*-build*' 2>/dev/null); do
    tag=${tag%-rc}
    b=${tag##*-build}
    case "$b" in ''|*[!0-9]*) continue ;; esac
    if [ "$b" -gt "$highest" ]; then highest=$b; fi
done

if [ -n "$requested_build" ]; then
    next_build=$requested_build
else
    if [ "$highest" -eq "$build" ] && [ ! -f "releases/${current}-build${build}.json" ] \
        && ! git rev-parse -q --verify "refs/tags/v${current}-build${build}" >/dev/null 2>&1 \
        && ! git rev-parse -q --verify "refs/tags/v${current}-build${build}-rc" >/dev/null 2>&1; then
        next_build=$build
    else
        next_build=$((highest + 1))
    fi
fi

IFS=. read -r major minor patch <<<"$current"
if [ "$part" = "none" ] || [ "$part" = "build-only" ]; then
    version=$current
else
    case "$part" in
        patch) patch=$((patch + 1)) ;;
        minor) minor=$((minor + 1)); patch=0 ;;
        major) major=$((major + 1)); minor=0; patch=0 ;;
        *) echo "invalid --part: $part" >&2; exit 1 ;;
    esac
    version="${major}.${minor}.${patch}"
fi

tag="v${version}-build${next_build}"
printf 'version=%s\nbuild=%s\ntag=%s\n' "$version" "$next_build" "$tag"
