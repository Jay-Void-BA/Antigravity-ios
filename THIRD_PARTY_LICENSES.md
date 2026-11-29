# Third-Party Licenses, Compliance & Acknowledgements

**Antigravity for iOS** is licensed under the **GNU General Public License v3.0** ([LICENSE](LICENSE)),
because it statically links the `OpenMinis/ish-arm64` userspace Linux emulator (`deps/ish`) and adapts
iOS iSH bridge / VT100 terminal components from `OpenMinis/OpenMinis`, both licensed under **GPL-3.0**.

---

## 1. Statically Linked & Adapted Open-Source Components

| Component | Upstream | License | How It Is Used |
| --- | --- | --- | --- |
| **iSH-ARM64** | [OpenMinis/ish-arm64](https://github.com/OpenMinis/ish-arm64) (fork of [ish-app/ish](https://github.com/ish-app/ish)) | **GPL-3.0** (post-`0e3a414` contributions also GPL-2.0) + [`LICENSE.IOS`](LICENSE.IOS) | Git submodule at `deps/ish`, compiled and statically linked into the app (`libish.a`, `libish_emu.a`, `libfakefs.a`, `libish_aot.a`). Build-time compatibility patches in `deps/patch_ish.py` are released under GPL-3.0. |
| **OpenMinis** | [OpenMinis/OpenMinis](https://github.com/OpenMinis/OpenMinis) | **GPL-3.0** | Reference UI design and adapted iOS iSH kernel/shell bridge (`src/ios/iSH/`) and VT100/ANSI terminal emulator (`src/ios/iSH/Terminal/`). Modified files carry modification notices per GPL-3.0 §5(a). |
| **Rust core and compiler support** | [Rust 1.91.1](https://github.com/rust-lang/rust/tree/1.91.1) | [MIT](LICENSES/Rust-MIT.txt) or [Apache-2.0](LICENSES/Rust-Apache-2.0.txt) | The ZIP parser uses core without Cargo dependencies. The Rust toolchain supplies the static library's compiler support. |
| **Zig** | [Zig 0.14.1](https://github.com/ziglang/zig/tree/0.14.1) | [MIT](LICENSES/Zig-MIT.txt) | Builds the terminal scanner and UTF-8 validator used by the guest process bridge. The app uses the Zig standard library with no external Zig packages. |

The Rust and Zig source files in `src/native` are GPL-3.0-only. The combined iOS app uses iSH under GPLv3 and includes the permissive notices in `LICENSES/`. The GitHub Release source snapshot includes the app build scripts and the exact iSH, libapps and libarchive revisions used by the build. The iSH-specific App Store permission in `LICENSE.IOS` is scoped to the iSH copyright holders' contributions.

---

## 2. Bundled Guest Root Filesystem (Mere Aggregation — GPL-3.0 §5)

Public builds bundle an **Alpine Linux 3.24 (`aarch64`)** root filesystem. `deps/prepare_alpine_rootfs.sh` verifies the base image's SHA-256 and uses Alpine's repositories for the package set. The programs inside `alpine-rootfs.zip` execute as independent guest programs. This distribution treats the rootfs and iOS application as an aggregate under GPL-3.0 §5. Each guest package carries its own redistribution terms, including its own source and notice requirements.

| Guest Package Set | Upstream & Corresponding Source | License |
| --- | --- | --- |
| **Alpine base** | [Alpine aports 3.24-stable](https://gitlab.alpinelinux.org/alpine/aports/-/tree/3.24-stable) | The installed package inventory records the declared license of each component, including musl, BusyBox, apk-tools and OpenSSL. |
| **Guest tools and dependencies** | Each release includes `*-alpine-packages.json` with the exact package, version, origin, upstream address and the aports commit where available. Match the `origin` to its directory in aports and use that revision's APKBUILD to find the upstream source archives and Alpine patches. | Use each package's license expression from the inventory. |

The app and iSH source snapshot covers those projects. The Alpine inventory points to guest recipes and upstream sources. Redistributors should keep the corresponding guest source available under the applicable package terms, including when an upstream file moves.

---

## 3. Proprietary External Runtime (Not Bundled in Public Releases)

| Component | Official Source | License / Terms | Distribution Policy |
| --- | --- | --- | --- |
| **Google Antigravity CLI (`agy`)** | [antigravity.google](https://antigravity.google) | Proprietary — governed by [Google Antigravity Terms of Service](https://antigravity.google/terms) | **Not bundled or redistributed** in public GitHub Release IPAs (`BUNDLE_AGY=0`). Users download the unmodified official `linux_arm64_musl` binary directly from Google onto their own device (with SHA-512 verification) inside the app or Alpine shell, subject to Google's Terms of Service. |

---

## 4. Apple System Libraries

The iOS app links Apple SDK system frameworks (`SwiftUI`, `UIKit`, `Foundation`, `Network`, `Compression`, `SafariServices`, `PhotosUI`, `Speech`, `AVFoundation`, `UserNotifications`, `SystemConfiguration`, `Security`, `CryptoKit`, `libsqlite3`, `libresolv`, `libz`), which are excluded from Corresponding Source as **System Libraries** under GPL-3.0 §1.

---

## 5. Trademark & Affiliation Notice (GPL-3.0 §7(e))

**Antigravity for iOS** is an independent open-source project maintained by **Jay-Void-BA**. It is **not** affiliated with, sponsored by, or endorsed by Google LLC or the OpenMinis team. **Antigravity** and **Gemini** are trademarks of Google LLC; **iOS**, **iPadOS**, and **App Store** are trademarks of Apple Inc.
