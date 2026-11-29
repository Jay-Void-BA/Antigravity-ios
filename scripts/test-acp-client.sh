#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT
src=src/ios/Antigravity

bash deps/build_native.sh host "$build"
"${SWIFTC:-swiftc}" -swift-version 5 -import-objc-header src/native/AntigravityNative.h \
    -L "$build" -lagy_terminal "$@" -o "$build/acp-regression" \
    "$src/ACPProtocol.swift" "$src/ChatModels.swift" "$src/AntigravityACPClient.swift" \
    "$src/AntigravityStreamClient.swift" "$src/ChatViewModel.swift" "$src/ConversationSearch.swift" \
    "$src/TranscriptFiles.swift" src/ios/Views/Chat/MarkdownBlocks.swift \
    tests/ACPTestSupport.swift tests/ACPRegression.swift
"$build/acp-regression"
