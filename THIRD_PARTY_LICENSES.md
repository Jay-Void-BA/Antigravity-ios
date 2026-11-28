# Third-Party Licenses & Acknowledgements

Antigravity for iOS is licensed under the **GNU General Public License v3.0** (`LICENSE`),
because it statically links the iSH-ARM64 userspace Linux emulator (`deps/ish`) and adapts
iSH/terminal integration code from OpenMinis, both licensed under GPLv3.

| Component | Upstream | License | Usage |
| --- | --- | --- | --- |
| **iSH-ARM64** | [OpenMinis/ish-arm64](https://github.com/OpenMinis/ish-arm64) (fork of [ish-app/ish](https://github.com/ish-app/ish)) | GPL-3.0 (+ `LICENSE.IOS`) | Submodule at `deps/ish`, compiled and statically linked into the app as `libish.a`, `libish_emu.a`, `libfakefs.a` |
| **OpenMinis** | [OpenMinis/OpenMinis](https://github.com/OpenMinis/OpenMinis) | GPL-3.0 | Reference UI design and adapted iOS iSH bridge / VT100 terminal emulator components |
| **Alpine Linux** | [alpinelinux.org](https://alpinelinux.org) | MIT / GPL / BSD (per package) | AArch64 minirootfs and APK packages bundled inside `alpine-rootfs.zip` |
| **Google Antigravity CLI (`agy`)** | [antigravity.google](https://antigravity.google) | Google Terms of Service | Official `linux_arm64_musl` binary fetched at build time (or updated on-device) from Google's official release manifest |
