#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT
src=src/ios/Antigravity

"${SWIFTC:-swiftc}" -swift-version 5 "$@" -o "$build/acp-regression" \
    "$src/ACPProtocol.swift" "$src/ChatModels.swift" "$src/AntigravityACPClient.swift" \
    "$src/AntigravityStreamClient.swift" "$src/ChatViewModel.swift" "$src/ConversationSearch.swift" \
    "$src/TranscriptFiles.swift" src/ios/Views/Chat/MarkdownBlocks.swift \
    tests/ACPTestSupport.swift tests/ACPRegression.swift
"$build/acp-regression"
