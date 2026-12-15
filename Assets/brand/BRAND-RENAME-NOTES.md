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
| 签名 Team | macOS：`83NN3HS237`；iOS：`8W266H5Z24`（2026-12-14 起） |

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

## 8. 2026-12-14 可见层残留复查（服务端 / CLI / 安装脚本 / Docker）

第 3 节声称的「可见层已全部替换」漏掉了 Linux 服务端（Python）、CLI 手册页、安装脚本与 Docker 产物，本轮逐处复查后补齐。

### 8.1 本轮改为 Paxclip 的位置

- **Linux 服务端 `clipman_server.py`**：启动 / 停止 / 端口 / 证书 / 数据锁 / 备份清理等日志与错误文案，`--version`、`--help` 说明，首次连接引导页（标题、下载按钮、"Get Paxclip"、App Store 条目、按 User-Agent 给出的平台提示），以及 `description` 与模块 docstring。
- **`clipman_server_updater.py`**：全部面向用户的提示与 `argparse` 描述。
- **安装脚本**：`install-clipman-server.sh`、`install-clipman-server-system-helper.sh` 的 `echo` 文案与 systemd `Description=`。
- **Docker**：`Dockerfile`、`Dockerfile.package` 的 OCI `title` / `description` 标签，`docker-entrypoint.sh` 的提示。
- **CLI**：`clipman-cli.1` 手册页（标题、简介、交互说明、屏幕阅读器说明，以及 Windows 配置目录 `%LOCALAPPDATA%\Paxclip CLI\config.toml`——与 `paths_windows.go` 的实际值对齐）；`skills/clipman-history/agents/openai.yaml` 的显示名与简介；`clipman-web-preview` 的错误提示。
- **Windows 客户端**：`Localization.T("ClipVault updater")` → `"Paxclip updater"`（`Paxclip updater` 键在语言包中早已存在），`locales/zh-CN.json` 删除废弃键，`tools/check-localization.py` 的 `IGNORED` 同步收窄。
- **iOS / Android**：分享扩展 `PRODUCT_NAME` 改为 `Share to Paxclip`（与 `project.yml` 一致）；导出连接文件的默认名 `ClipVault Server.clpconf` → `Paxclip Server.clpconf`，导出历史备份的默认名 `ClipVault History.clipdb` → `Paxclip History.clipdb`（仅默认文件名，不影响导入 / 恢复）。
- **其他**：`LICENSE.txt` 版权署名、`ClipmanServer/clipman-server-settings.example.jsonc` 说明性注释、`SyncRulesWindowController.swift` 注释、`build_web.py` 构建输出、GitHub 页面/组合包相关脚本里的文案。

### 8.2 顺带修掉的三处不一致

1. `clipman_server_updater.py` 校验 `manifest.json` 的 `Name` 时仍比对 `ClipVault Server`，而组合包早已写出 `Paxclip Server` —— 会导致服务端在线更新被判为非法包。
2. `Build-ServerBundle.ps1` 从 macOS 侧取的是 `ClipVaultServer-<ver>.zip` 与 `ClipVault Server.app`，而 `package-combined-server.sh` / `package-release.sh` 实际产出 `PaxclipServer-<ver>.zip`、`Paxclip Server.app` —— 组合包构建会中途失败；已按实际产物名对齐（含 `$windowsWrapperDist` 误改回 `ClipVault Server.exe` 的还原）。
3. Windows 服务端更新失败弹窗标题仍是 `ClipVault Server updater`，与同文件其它弹窗的 `Paxclip Server` 不一致。

### 8.3 内部标识全量改名（同日第二轮，前提：尚无对外发布的版本）

确认项目还没有发布过任何版本、不存在需要兼容的旧安装后，此前「因兼容性不能改」的判断前提消失，剩余的大写 `ClipVault` 一次性全部改为 `Paxclip`：**260 处 / 88 个文件**。

- **Windows 客户端**：单实例互斥体与 8 个请求事件名（`Local\Paxclip*`）、注册表启动值 `Paxclip`、临时与工作目录、线程名、User-Agent、更新包前缀 `Paxclip-Windows-x64-`、`Paxclip Updater.exe`、`PaxclipUpdater-*` 暂存目录。
- **Windows 服务端外壳**：互斥体 `Local\PaxclipPythonServerWrapper`、注册表路径 `Software\Paxclip Server`、启动值、日志域名、可执行文件 `Paxclip Server.exe`（含组合包清单里的 `WindowsApp`）。
- **macOS 客户端**：钥匙串服务名改为 `Paxclip.clipdb.password` / `Paxclip.server.token` / `Paxclip.filetransfer.identity`（历史映射表仍指向 `Clipman.*`）、应用支持 / 缓存 / 日志目录段、`Paxclip Clipboard Files`、NSError 域、派发队列标签、`handlePaxclipShortcut` 等方法名。
- **iOS**：模块名 `PRODUCT_NAME` 与全部 `@testable import Paxclip`、App 入口 / 委托 / App Intents 结构名、容器目录段、图标文件名 `Paxclip-AppIcon.png`。
- **Android**：Keystore 别名 `PaxclipAndroid.Settings.v1`、User-Agent、线程名、APK 资产名 `Paxclip-Android-*`。
- **服务端**：数据目录段 `Paxclip Server`、`X-Paxclip-Web` 请求头、证书 CN。
- **CLI / 构建脚本**：`PaxclipCli-<ver>` 包名、构建临时目录。

测试代码里的临时目录名、断言样例资产名一并同步，避免测试继续引用旧名。

### 8.4 同批修正的既有缺陷

1. `project.yml` 与 `project.pbxproj` 的 `TEST_HOST` 指向 `Clipman.app/Clipman`，而应用名早已是 Paxclip —— 单元测试根本起不来；已改为 `Paxclip.app/Paxclip`。
2. `package-combined-server.sh` 取 Windows 外壳的默认路径写成不存在的 `ClipVaultServerWindows`（实际目录 `ClipmanServerWindows`）。
3. `web_browser_fixture.py` 的 HMAC 口径写成 `ClipVault.ServerDatabaseId.v1`，与所有实现（`Clipman.ServerDatabaseId.v1`）不一致，夹具算出的 bucket 与真实客户端不同，浏览器联调会直接 404；已对齐实现口径。

### 8.5 仍是小写 `clipvault` 的部分（本轮未动）

- 数据 / 配置文件名：`clipvault-history.clipdb`、`clipvault-settings.json`、`clipvault-server-settings.json`、`clipvault-server-connection.{txt,clpconf}`、`.clipvault-part`、`clipvault-shared-state*.json`、`~/.clipvault`。
- 可执行 / 二进制名：`clipvault.exe`、`clipvault-cli`、`clipvaultserver`、`clipvault-linux`、`clipvault-gui-backend`。
- 环境变量与协议：`CLIPVAULT_HOME` / `CLIPVAULT_CONFIG`、`application/x-clipvault-server-connection`、`application/x-clipman-server-connection`、`.clpconf`、HMAC 口径 `Clipman.ServerDatabaseId.v1`。
- 平台身份：Android `applicationId = app.clipvault`、Linux 桌面 ID 与 systemd 单元名。iOS 已于 2026-12-14 改为 Bundle ID `app.paxclip.ios` / `app.paxclip.ios.share`（测试 `app.paxclip.ios.tests`）、App Group `group.app.paxclip.ios`、Keychain 访问组 `8W266H5Z24.app.paxclip.shared`，团队 `8W266H5Z24`。
- 依赖名：Go module `github.com/OnjLouis/Clipman/ClipmanCli`、C# namespace `Clipman`。

其中 iOS 的 App ID 与 App Group 已在 Apple 开发者后台（`8W266H5Z24` 团队）注册完成，Xcode 已添加 Keychain Sharing 能力；Windows 可执行名与 Android 包名改完还需同步发布产物名与更新器期望名，建议作为独立一批处理。

### 8.6 待定夺：服务端发布资产名尚未统一

| 位置 | 期望名 |
| ---- | ---- |
| `ClipmanServerMac/Scripts/package-combined-server.sh`（实际产物） | `PaxclipServer-<ver>.zip` |
| `Build-ServerBundle.ps1`（已对齐实际产物） | `PaxclipServer-<ver>.zip` |
| `ClipmanServerWindows/Program.cs`（Windows 在线更新） | `PaxclipServer-<ver>.zip` |
| `clipman_server_updater.py`（Linux 在线更新） | `ClipmanServer-<ver>.zip` |
| `.github/workflows/pages.yml`（下载页校验） | `ClipmanServer-<ver>.zip` |

发布侧仍是 `ClipmanServer-`，与打包产物 `PaxclipServer-` 不一致，需在下次服务端发布前统一（属发布流水线改名，本轮未擅自改动）。

### 8.7 验证状态（2026-12-14）

- **Python**：`ClipmanServerLinux` 83 个用例通过（协议、更新器、安装器、Web 客户端）。
- **Go**：`ClipmanCli`、`ClipmanLinuxBackend` 的 `go vet` / `go build` 通过。
- **C#**：`Build.ps1` 编译通过；`tests/Run-WindowsRegressionTests.ps1` 全量通过（含本地化、文件传输、更新包名匹配）。
- **Swift / Kotlin**：本机无 Xcode / Android SDK，未编译验证，出包前必须在对应工具链内构建。