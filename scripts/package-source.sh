#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
output="$1"
name="$2"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
root="$scratch/$name"

mkdir -p "$root"
git -C "$repo_dir" archive HEAD | tar -xf - -C "$root"
cp "$repo_dir/version.xcconfig" "$root/version.xcconfig"

pack_submodule() {
    local parent="$1" module="$2" path="$3"
    local pinned actual
    pinned="$(git -C "$parent" rev-parse "HEAD:$module")"
    actual="$(git -C "$repo_dir/$path" rev-parse HEAD)"
    [ "$pinned" = "$actual" ]
    mkdir -p "$root/$path"
    git -C "$repo_dir/$path" archive "$pinned" | tar -xf - -C "$root/$path"
    printf '%s %s\n' "$pinned" "$path" >> "$root/SOURCE-REVISIONS.txt"
}

git -C "$repo_dir" rev-parse HEAD > "$root/SOURCE-REVISIONS.txt"
pack_submodule "$repo_dir" deps/ish deps/ish
pack_submodule "$repo_dir/deps/ish" deps/libapps deps/ish/deps/libapps
pack_submodule "$repo_dir/deps/ish" deps/libarchive deps/ish/deps/libarchive
printf '%s\n' 'rustc 1.91.1' 'zig 0.14.1' >> "$root/SOURCE-REVISIONS.txt"

tar -czf "$output" -C "$scratch" "$name"
