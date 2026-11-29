# Antigravity for iOS

[中文文档](README.zh.md)

**Antigravity for iOS** is an open-source, fully on-device iOS & iPadOS client for **Google Antigravity CLI (`agy`)**. It runs an embedded **Alpine Linux 3.24 (`aarch64`)** user-space environment directly inside the iOS app using [OpenMinis/ish-arm64](https://github.com/OpenMinis/ish-arm64), paired with a native **SwiftUI** interface modeled after [OpenMinis](https://github.com/OpenMinis/OpenMinis).

No remote Mac, SSH server, or jailbreak is required — the Antigravity agent binary (`linux_arm64_musl`), shell tools, workspace files, and Alpine Linux environment all run locally on your iPhone or iPad.

---

## Architecture

```
┌──────────────────────────────────────────────────────────────────────┐
│                      Native SwiftUI iOS App                          │
│  Chat UI · Permission Cards · Markdown · Voice · Terminal · Files    │
├──────────────────────────────────────────────────────────────────────┤
│  Antigravity Engine (Swift)                                          │
│  • AntigravityACPClient  — JSON-RPC 2.0 over stdio (`agy acp`)       │
│  • AntigravityStreamClient — Headless NDJSON (`stream-json`)         │
│  • OpenURLBroker         — In-app Safari OAuth + guest URL bridge    │
├──────────────────────────────────────────────────────────────────────┤
│  iSH-ARM64 Objective-C Bridge                                        │
│  • ISHKernel             — AOJIT, Jetsam memory/fork/CPU governors   │
│  • ISHShellExecutor      — Streaming shell runner & pgid isolation   │
│  • ISHInteractiveProcess — Bidirectional stdio pipe runner           │
│  • RootfsManager         — 64 KB streaming ZIP extractor + meta.db   │
├──────────────────────────────────────────────────────────────────────┤
│  OpenMinis/ish-arm64 (Alpine Linux 3.24 aarch64 fakefs)              │
│  • Official Antigravity CLI (`agy` linux_arm64_musl, static ELF)     │
│  • bash, git, curl, python3, pip, jq, ripgrep, openssh-client        │
└──────────────────────────────────────────────────────────────────────┘
```

---

## Features

### Native Antigravity Agent Experience
- **Latest `agy` Protocol Support**: Connects natively via `agy acp` (JSON-RPC 2.0 over bidirectional stdio) with seamless fallback to `agy --output-format stream-json` or interactive `agy` in the embedded terminal.
- **New chats use the built-in Antigravity agent** over ACP and Stream-JSON. You can select a custom agent with `/agents` in the terminal. [Agent Manager](https://antigravity.google/docs/cli/commands/agents)
- **Full Model, Thinking & Mode Controls**: Switch models (including Gemini 4 Neon / Carbon / Hydrogen, Orchestrator, Claude Opus / Sonnet 5.5), adjust reasoning depth (`low` / `medium` / `high` / `xhigh`), and select execution mode (`default` / `accept-edits` / `auto` / `plan`).
- **Interactive Tool Execution & Approvals**: Collapsible reasoning drawers, live tool-call status pills with full argument/output sheets, and interactive **Allow / Deny** cards for `session/request_permission`.
- **Rich Composer**: Slash commands (`/`), `@` file path references, photo & document attachments, and on-device speech-to-text dictation.
- **Flexible Authentication**: Sign in via Google OAuth (in-app Safari + automatic callback capture or manual authorization code), Gemini API Key (+ optional custom base URL), or import an existing `auth.json` token.
- **In-App `agy` Updater**: Check the official `linux_arm64_musl` release manifest, verify SHA-512, and upgrade `/usr/local/bin/agy` right inside the app.

### Embedded Alpine Linux (`aarch64`) & OpenMinis Capabilities
- **Full Interactive Terminal**: Hardware/software keyboard support (CJK IME, Ctrl/Alt combos, Esc, Tab, arrows, paste, clickable URLs, scrollback cache) running `/bin/sh -l` and `agy`.
- **Linux File Browser & Editor**: Browse `/`, edit files in-app, create folders, import from iOS Files, and export/share.
- **External Folder Mounts**: Bind-mount iOS folders into `/mnt/<name>` inside Alpine using security-scoped bookmarks.
- **Rootfs Management**: Live disk usage, one-tap backup to ZIP, restore from backup, and clean factory reset.
- **Mirror Speed Test**: Measure latency across Alpine APK, PyPI (`pip`), and npm mirrors and switch with one tap.
- **AOJIT & Container DNS**: Toggle iSH-ARM64 AOJIT acceleration with live status report; choose automatic iOS DNS or custom DNS servers (`8.8.8.8`, `1.1.1.1`, `223.5.5.5`, etc.).
- **MCP Integrations, Skills & Rules, Environment Variables**: Manage `mcpServers` in `~/.gemini/antigravity-cli/settings.json`, edit `AGENTS.md` / `GEMINI.md` and `~/.gemini/antigravity-cli/skills/`, and inject custom env vars into every guest process.
- **iOS Stability Governors**: Dynamic Jetsam memory footprint brake, thermal fork-rate governor, closed-loop background CPU governor, and local completion notifications.

---

## Installation (Unsigned IPA)

Prebuilt unsigned `.ipa` binaries are published automatically on the **[Releases](https://github.com/Jay-Void-BA/Antigravity-ios/releases)** page by GitHub Actions.

1. Download `Antigravity-<version>-<build>-unsigned.ipa` from [Releases](https://github.com/Jay-Void-BA/Antigravity-ios/releases).
2. Sideload and sign with your own Apple ID using **SideStore**, **AltStore**, or **Sideloadly** (or install directly via **TrollStore**).
3. Launch **Antigravity** — first startup extracts the bundled open-source Alpine Linux `aarch64` rootfs locally (~10 s).
4. Tap **Install Official Antigravity CLI** (or open **Settings → Antigravity Runtime**) to download the latest official `agy` binary directly from Google with SHA-512 verification.
5. Open **Settings → Antigravity Account** to authenticate with Google OAuth or a Gemini API Key.

> Public releases intentionally ship **only open-source components** (`BUNDLE_AGY=0`) and do not redistribute Google's proprietary `agy` binary. For private personal builds, you may optionally run `BUNDLE_AGY=1 ./deps/prepare_alpine_rootfs.sh`.

---

## Building via CI/CD or macOS (Apple Silicon)

GitHub Actions workflows are included out of the box:
- **`.github/workflows/ci.yml`** builds the app with iSH, Rust and Zig, tests native ZIP extraction and terminal output, runs the official `agy` smoke tests in a temporary iSH guest, and verifies an unsigned iOS archive.
- **`.github/workflows/release.yml`** publishes the unsigned IPA, SHA-256, build manifest, matching app and iSH source snapshot, and Alpine package inventory. A tag of the form `v<version>-build<build>-rc` runs the prerelease workflow.

To build locally on an Apple Silicon Mac, install Zig 0.14.1 and Rust through rustup. Use the Git checkout or the source archive attached to a release.
```bash
git clone --recursive https://github.com/Jay-Void-BA/Antigravity-ios.git
cd Antigravity-ios
brew install meson ninja lld libarchive xcodegen
rustup toolchain install 1.91.1 --profile minimal --target aarch64-apple-ios
export RUSTUP_TOOLCHAIN=1.91.1
./deps/build_ish.sh release
./deps/prepare_alpine_rootfs.sh
bash scripts/test-native.sh deps/resources/alpine-rootfs.zip
./scripts/test-guest-agy.sh
xcodegen generate
open Antigravity.xcodeproj
```

---

## Internationalization (i18n)

Antigravity for iOS supports instant in-app language switching (no restart required) as well as automatic system locale detection across:
- **English** (`en`)
- **简体中文** (`zh-Hans`)
- **繁體中文** (`zh-Hant`)
- **日本語** (`ja`)
- **한국어** (`ko`)

Switch anytime in **Settings → Appearance → Language**.

---

## License, Compliance & Acknowledgments

This project is licensed under the **GNU General Public License v3.0 (GPL-3.0)** — see [LICENSE](LICENSE), [LICENSE.IOS](LICENSE.IOS), and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

- **[OpenMinis/ish-arm64](https://github.com/OpenMinis/ish-arm64)** (GPL-3.0 + `LICENSE.IOS`) — ARM64 Linux user-mode emulation engine for iOS.
- **[OpenMinis/OpenMinis](https://github.com/OpenMinis/OpenMinis)** (GPL-3.0) — UI architecture inspiration, terminal renderer, and iSH iOS bridge design.
- **[Alpine Linux](https://alpinelinux.org/)** — Lightweight musl-based `aarch64` Linux distribution (bundled as an aggregate guest rootfs; package versions recorded in `alpine-packages.txt`).
- **Google Antigravity CLI (`agy`)** — Proprietary software governed by [Google Antigravity Terms of Service](https://antigravity.google/terms); **not redistributed** in public builds and fetched on-device directly from Google's official channel with SHA-512 verification.

> **Disclaimer**: This is an independent open-source project maintained by **Jay-Void-BA** and is not affiliated with or endorsed by Google LLC. Antigravity and Gemini are trademarks of Google LLC.
