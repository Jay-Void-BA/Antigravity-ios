# Antigravity for iOS

[English](README.md)

**Antigravity for iOS** 是一套开源、完全运行在 iOS / iPadOS 本地的 **Google Antigravity CLI (`agy`)** 客户端方案。底层集成 [OpenMinis/ish-arm64](https://github.com/OpenMinis/ish-arm64) 在设备端运行完整的 **Alpine Linux 3.21 (`aarch64`)** 环境，前端采用参考 [OpenMinis](https://github.com/OpenMinis/OpenMinis) 设计的原生 **SwiftUI** 界面。

无需远程 Mac、无需 SSH 服务器、无需越狱 —— 官方 `agy` (`linux_arm64_musl`) 可执行程序、Shell 工具链、工作区文件与 Alpine Linux 均在你的 iPhone / iPad 本地运行。

---

## 核心架构

- **原生 SwiftUI 前端**：支持 iPad 分栏与 iPhone 导航布局、悬浮快捷按钮（新建会话 / 终端）、Markdown 代码块渲染、折叠思考过程、工具调用胶囊与审批卡片、`/` 命令与 `@` 路径引用、图片/文档附件与语音听写。
- **Antigravity 协议引擎**：原生对接最新 `agy acp`（基于 stdio 的双向 JSON-RPC 2.0 协议），并支持 `agy --output-format stream-json` 无头模式回退与终端内直接运行交互式 `agy`。
- **OpenMinis/ish-arm64 后端**：内置 Alpine Linux 3.21 `aarch64` fakefs、AOJIT 加速、动态内存上限与 Jetsam 监控、温控 fork 限流、后台闭环 CPU 调速器与沙盒化 Unix Socket / DNS 挂载。
- **完整保留 OpenMinis 本地 Linux 工具能力**：
  - 全功能交互式 Alpine Linux 终端（支持中文 IME、快捷键栏、物理键盘 Ctrl/Alt 组合键、链接点击跳转）
  - Linux 文件管理器与内置文本编辑器（导入/导出/新建目录）
  - iOS 外部文件夹安全挂载（`/mnt/<name>`）
  - Rootfs 管理（容量统计、ZIP 备份/恢复、重置与重装）
  - Alpine APK / pip / npm 镜像测速与一键切换
  - AOJIT 开关与实时运行报告
  - 自动 / 自定义容器 DNS（支持 Google / Cloudflare / 阿里 / 腾讯 DNS）
  - MCP 服务器配置、Skills & Rules (`AGENTS.md` / `GEMINI.md`) 管理与自定义环境变量注入
  - 应用内 `agy` 版本检查与 SHA-512 校验升级

---

## 安装方式（未签名 IPA）

每次发版均由 GitHub Actions 在 Apple Silicon Runner 上自动编译、执行 iSH-ARM64 客体机冒烟测试并发布至 **[Releases](https://github.com/Jay-Void-BA/Antigravity-ios/releases)**。

1. 前往 [Releases](https://github.com/Jay-Void-BA/Antigravity-ios/releases) 下载 `Antigravity-<version>-<build>-unsigned.ipa`。
2. 使用 **SideStore**、**AltStore** 或 **Sideloadly** 自签安装（巨魔用户可直接使用 **TrollStore** 安装）。
3. 首次启动会自动在本地解压内置的 Alpine Linux `aarch64` + `agy` 镜像（约 20–40 秒）。
4. 进入 **设置 → Antigravity 账号**，使用 Google OAuth（内置 Safari 自动回跳或手动粘贴授权码）、Gemini API Key 或导入凭证完成登录。

---

## CI/CD 与源码构建

- **`.github/workflows/ci.yml`**：自动编译 `ish-arm64` 静态库、构建 Alpine 3.21 + 最新 `agy` rootfs、在原生 `ish-arm64` 内验证 `agy --version` 与 `agy acp` 握手、通过 XcodeGen 生成工程并打包验证未签名 iOS Archive。
- **`.github/workflows/release.yml`**：一键打包未签名 `.ipa`、生成 `.sha256` 校验与发布清单 JSON、自动打 Tag 并发布 GitHub Release。

---

## 许可证与致谢

本项目基于 **GNU General Public License v3.0 (GPL-3.0)** 开源，详见 [LICENSE](LICENSE) 与 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)。

- 感谢 **[OpenMinis/ish-arm64](https://github.com/OpenMinis/ish-arm64)** 与 **[OpenMinis](https://github.com/OpenMinis/OpenMinis)** 提供的优秀开源 ARM64 iSH 引擎及设计参考。
- 维护者：**Jay-Void-BA**。
