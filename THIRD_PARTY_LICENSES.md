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

---

## 2. Bundled Guest Root Filesystem (Mere Aggregation — GPL-3.0 §5)

Public builds bundle an **Alpine Linux 3.21 (`aarch64`)** root filesystem archive (`alpine-rootfs.zip`) built reproducibly by `deps/prepare_alpine_rootfs.sh`. The programs inside `alpine-rootfs.zip` are independent Linux executables invoked as separate guest processes inside the emulated Alpine environment and are **not** linked into the iOS host binary; under GPL-3.0 §5 they constitute a mere aggregate, so GPL-2.0-only guest binaries (such as BusyBox and Git) do not conflict with the GPL-3.0 host application.

| Guest Package Set | Upstream & Corresponding Source | License |
| --- | --- | --- |
| **Alpine Linux 3.21 (`aarch64`) base (`musl`, `busybox`, `apk-tools`, `ca-certificates`, `openssl`)** | [alpinelinux.org](https://alpinelinux.org) — Corresponding source: [Alpine aports 3.21-stable](https://gitlab.alpinelinux.org/alpine/aports/-/tree/3.21-stable) | MIT (`musl`), GPL-2.0-only (`busybox`, `apk-tools`), Apache-2.0 (`openssl`) |
| **Preinstalled CLI tools (`bash`, `curl`, `git`, `jq`, `openssh-client`, `python3`, `py3-pip`, `ripgrep`, `tar`, `gzip`)** | Exact installed package versions are recorded in `alpine-packages.txt` bundled inside the app and release manifest; corresponding sources are published at [Alpine aports 3.21-stable](https://gitlab.alpinelinux.org/alpine/aports/-/tree/3.21-stable) and each upstream project. | GPL-3.0-or-later (`bash`, `tar`, `gzip`), GPL-2.0-only (`git`), MIT/curl (`curl`, `jq`, `ripgrep`), BSD (`openssh`), PSF-2.0 (`python3`) |

---

## 3. Proprietary External Runtime (Not Bundled in Public Releases)

| Component | Official Source | License / Terms | Distribution Policy |
| --- | --- | --- | --- |
| **Google Antigravity CLI (`agy`)** | [antigravity.google](https://antigravity.google) | Proprietary — governed by [Google Antigravity Terms of Service](https://antigravity.google/terms) | **Not bundled or redistributed** in public GitHub Release IPAs (`BUNDLE_AGY=0`). Users download the unmodified official `linux_arm64_musl` binary directly from Google onto their own device (with SHA-512 verification) inside the app or Alpine shell, subject to Google's Terms of Service. |

---

## 4. Apple System Libraries

The iOS app links Apple SDK system frameworks (`SwiftUI`, `UIKit`, `Foundation`, `Network`, `Compression`, `SafariServices`, `PhotosUI`, `Speech`, `AVFoundation`, `UserNotifications`, `SystemConfiguration`, `Security`, `CryptoKit`, `libsqlite3`, `libresolv`), which are excluded from Corresponding Source as **System Libraries** under GPL-3.0 §1.

---

## 5. Trademark & Affiliation Notice (GPL-3.0 §7(e))

**Antigravity for iOS** is an independent open-source project maintained by **Jay-Void-BA**. It is **not** affiliated with, sponsored by, or endorsed by Google LLC or the OpenMinis team. **Antigravity** and **Gemini** are trademarks of Google LLC; **iOS**, **iPadOS**, and **App Store** are trademarks of Apple Inc.
