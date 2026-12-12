# Paxclip 品牌改名备忘与待复核清单

> 最后更新：2026-12-12
> 状态：**可见层品牌已替换；源码内部标识存在被误改，需在各平台真实工具链中复核与恢复。**

## 1. 项目定名

| 项目 | 内容 |
| ---- | ---- |
| 品牌名称 | **Paxclip** |
| 品牌口号 | **One Clip. Every Device.** |
| 产品定位 | 跨设备剪贴板与文件传输工具；不仅同步文本和图片，还支持在不同设备之间直接复制、粘贴文件和文件夹。 |
| GitHub 仓库名 / 应用名 / 品牌视觉 | 后续统一以 Paxclip 为基础 |

> 商标、域名、应用商店名称在正式发布前仍需单独完成官方核验，见第 6 节。

## 2. 已交付品牌资产

工作品牌目录：`Assets/brand/`

| 文件 | 说明 |
| ---- | ---- |
| `paxclip-mark.svg` | 彩色链环图形标（v2 母版） |
| `paxclip-mark-dark.svg` | 单色深色图形标 |
| `paxclip-mark-light.svg` | 单色浅色图形标 |
| `paxclip-logo-horizontal.svg` | 横向主标志（图形标 + 字标 + 口号） |
| `paxclip-app-icon.svg` | 应用图标 SVG 母版 |
| `brand-guidelines.html` | 自包含品牌视觉规范（内联 CSS，无外部 CDN，相对路径引用同目录 SVG） |
| `BRAND-GUIDELINES.md` | 品牌规范 Markdown 简版（色板、留白、最小尺寸、UI 语言、图标适配） |
| `README.txt` | 品牌目录说明 |
| `icons/paxclip.ico` | Windows 多尺寸 ICO（16/24/32/48/64/128/256） |
| `icons/paxclip.icns` | macOS ICNS |
| `icons/paxclip-icon-256.png`、`paxclip-icon-1024.png` | 通用位图 |
| `icons/paxclip-mark-512.png`、`paxclip-logo-horizontal-1024.png` | 文档 / 预览位图 |
| `preview/paxclip-app-icon-preview.png`、`paxclip-logo-preview.png`、`paxclip-mark-preview.png` | 母版预览图 |

母版 SVG、规范文档与预览图均位于 `Assets/brand/`（预览 PNG 在 `preview/` 子目录）。

### 2.1 品牌色板（v2）

| 颜色 | HEX | 用途 |
| ---- | ---- | ---- |
| Sky Blue | `#38BDF8` | 渐变起点 |
| Primary Blue | `#3B82F6` | 主按钮、品牌强调 |
| Deep Blue | `#2563EB` | 渐变中段 |
| Accent Violet | `#8B5CF6` | 渐变终点、辅助强调 |
| Teal | `#10B981` | 成功、连接状态 |
| Navy | `#0F172A` | 标题、正文 |
| Slate | `#334155` | 次级文字 |
| Off-white | `#F8FAFC` | 页面背景 |

主渐变：135° `#38BDF8 → #2563EB（48%）→ #8B5CF6`；应用图标渐变终点另用深 Violet `#6D28D9`。

## 3. 本轮已替换的可见层

- **应用图标**：Windows ICO/PNG、macOS ICNS、Android 五密度 mipmap、iOS 1024 通用图标、文档用 mark/logo PNG（旧 launcher 图标文件被覆盖，文件名保留以避免改动内部引用）。
- **清单 / 配置显示名**：
  - Android `AndroidManifest.xml`：`android:label` → Paxclip。
  - iOS `project.yml`：`PRODUCT_NAME` → Paxclip；分享扩展名 → "Share to Paxclip"。
  - 两个 iOS `Info.plist`：大写显示名 → Paxclip。
  - Windows `AssemblyInfo.cs`：Title / Product → Paxclip。
  - `Build-ServerBundle.ps1`：程序集 Title / Description / Product → Paxclip Server。
- **文档与本地化**：全部 `.md` / `.html` 与 `locales/zh-CN.json` 中大写 `ClipVault` → Paxclip（小写 `clipvault-*` 标识未动）。
- **源码 UI 字符串**：`.kt/.cs/.go/.swift` 中面向用户的菜单标题、提示、错误信息、帮助文案、无障碍标签已改为 Paxclip。

## 4. 刻意保留、不得改动的内部标识

以下属于应用安装身份、数据连续性与协议层，**本轮按「仅品牌可见层」范围保持现状**，不要随品牌名一起改：

| 类别 | 当前值 |
| ---- | ---- |
| Android namespace | `me.onj.clipman` |
| Android applicationId | `app.clipvault`（开发后缀 `.dev`） |
| iOS bundleId 前缀 | `me.onj`（`me.onj.clipman.ios` / `.ios.share`） |
| Go module | `github.com/OnjLouis/Clipman/ClipmanCli` |
| C# namespace | `Clipman` / `ClipmanServerWrapper` |
| 数据文件 | `clipvault-history.clipdb`、`clipvault-settings.json`、`clipvault-server-settings.json`、`.clipvault` |
| 深链 / MIME | `application/x-clipman-server-connection` |
| 配置文件后缀 | `.clpconf` |
| iOS App Group | `group.app.clipvault.ios` |
| 签名 Team | `83NN3HS237` |

> 若后续要把内部标识也改为 Paxclip（包名、命名空间、模块名、数据目录、CLI 名、scheme、App Group 等），属于另一次迁移：需要各平台真实工具链构建验证、旧版本数据迁移方案与重新签名，不能在本机盲改。

## 5. 内部标识恢复记录

> 基线口径：**对齐未改动平台的 ClipVault/clipvault 内部标识**；面向用户的界面文案保留 Paxclip。

### 5.1 已恢复的内部标识类别

批量改名时被误改成 Paxclip 的内部字符串字面量，已按 ClipVault 基线逐类恢复：

- **数据 / 配置文件名**：`clipvault-history.clipdb`、`clipvault-shared-state*.json`、`clipvault-export.clipdb`、`.clipvault-part`、`clipvault-server-connection.clpconf` / `.txt`、`clipvault-server-settings.json`、`clipvault-server-wrapper.log`、`clipvault-server-setup-link.json`。
- **可执行 / 更新包名**：`clipvault.exe`、`clipvault-restart-helper.exe`、`ClipVault Updater.exe`、`ClipVaultServerUpdater-*` 暂存目录、`ClipVault-Android-*.apk`、`ClipVault-macOS-*.zip`、`ClipVault-Windows-x64-*` 包前缀、`.app` 路径与 `CFBundleExecutable`。
- **互斥体 / 事件名**：`Local\ClipVault...PortableSingleInstance` 与各类 `...Request` 事件名。
- **钥匙串服务名 / 键名**：`ClipVault.clipdb.password`、`ClipVault.server.token`，旧版迁移映射表保留指向 `Clipman.*` 兜底。
- **应用支持目录 / 粘贴板缓存目录 / 派发队列标签 / 临时目录名**：均恢复为 ClipVault / clipvault 段。
- **NSError 域名 / 更新暂存目录 / User-Agent**：`ClipVaultUpdate`、`ClipVaultServerUpdate`、`ClipVault/`、`clipvault-Android/`、`clipvault-linux/`、`clipvault-linux-gui/`、`ClipVault updater`。
- **环境变量**：`CLIPVAULT_HOME`、`CLIPVAULT_CONFIG`（并保留 `CLIPMAN_HOME` / `CLIPMAN_CONFIG` 兜底读取）。
- **CLI 二进制名与用法串**：`clipvault-cli`。
- **注册表值名 / 注册表路径**：`ClipVault Server`、`Software\ClipVault Server`。
- **类型 / 方法等内部代码标识**：驼峰段已随基线统一为 ClipVault（如 `ClipVaultAppDelegate`、`ClipVaultSceneDelegate`、各 Intent 结构名）。

### 5.2 验证状态

- **Go**：`ClipmanCli` 与 `ClipmanLinuxBackend` 两个模块 `go vet ./...` 与 `go build ./...` 均通过（本机 Go 1.23.12）。
- **C# / Kotlin / Swift**：本机无 .NET / Android SDK / Xcode 工具链，**尚未编译验证**。出包前必须在对应工具链内构建并确认无未解析引用、无签名 / 数据路径问题。

### 5.3 仍需在真实工具链内复核

1. 安装 / 升级后旧历史可见、口令可解锁（钥匙串迁移兜底是否命中）。
2. 快捷方式、分享扩展、服务端更新接管、文件发现与配对可用。
3. 各平台产物名 / 包名 / `.app` 路径与更新校验签名一致。
4. 服务端包装器托盘 / 弹窗 / 气泡可见文案为 Paxclip Server，内部互斥体、注册表项、日志与配置文件名为 ClipVault/clipvault。

## 6. 发布前待办

- [ ] **商标核验**：检索目标市场（中国 / 美国 / 欧盟等）是否已有相同或近似注册商标，必要时提交注册。
- [ ] **域名核验**：本轮初查 `paxclip.com` / `.app` / `.dev` / `.io` 均未解析；正式注册前仍需在域名注册商处二次确认占用与可用性。
- [ ] **应用商店名称核验**：在 Google Play、App Store、Microsoft Store 等目标渠道检索同名 / 近似名，确认可使用。
- [ ] **源码内部标识定稿**：当前内部标识恢复为 ClipVault/clipvault 基线；若后续要整体迁移到 Paxclip（包名、命名空间、模块名、数据目录、CLI 名、scheme、App Group 等），需另立 ADR 并制定数据迁移 / 重签方案。macOS / Linux 侧的图标、显示名与身份标识逐项改动清单见 `docs/brand/macos-linux-identity-rename-checklist.md`。
- [ ] **跨平台构建验证**：Windows、macOS、Android、iOS、Linux、服务端分别出包，按 5.3 清单验证。

## 7. 名称占用初查结论（2026-12-12）

- GitHub：未发现同名仓库。
- 全网：未发现同名软件；仅见 `PAX Clip-In` 一类医疗收纳包硬件，分词与产品名不同。
- 域名：`paxclip.com` / `.app` / `.dev` / `.io` 当时未解析；以上均为初查，**不构成正式商标 / 域名可用性结论**。
