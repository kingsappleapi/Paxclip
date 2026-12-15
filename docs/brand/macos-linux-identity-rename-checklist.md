# Paxclip —— macOS / Linux 图标与身份标识改名清单

> **状态更新（2026-12-14）**：项目尚未对外发布任何版本，第三节「阶段 C 高风险」的兼容顾虑已不成立，本清单中的大写 `ClipVault` 标识已在第二轮全量改为 `Paxclip`；小写 `clipvault`（二进制名、数据文件名、Bundle ID、App Group 等）仍待单独一批处理。执行记录见 `Assets/brand/BRAND-RENAME-NOTES.md` 第 8 节。

> 生成日期：2026-12-13
> 范围：macOS 客户端、macOS 服务端外壳、Linux 客户端。Android / iOS / Windows / 服务端内部标识不在本清单内，见 `Assets/brand/BRAND-RENAME-NOTES.md` 第 4、5 节。
> 结论前置：当前三处仍沿用旧名 `ClipVault / clipvault` 的图标资源与应用身份标识。本清单按「图标资产 → 显示名 → 内部身份」三层拆分，**越往后风险越高**；在未完成对应平台真实工具链构建、旧数据迁移与重新签名前，不要直接改第三层。

## 0. 现状与证据口径

### 0.1 已完成（不重复改动）

- Windows 旧二进制图标 `clipvault-icon.png` / `clipvault.ico` 已清理并改指新 Paxclip 资产（提交 `0844372`）。
- 新品牌资产位于 `Assets/brand/`：
  - SVG 母版：`paxclip-app-icon.svg`、`paxclip-mark.svg`、`paxclip-mark-dark.svg`、`paxclip-mark-light.svg`、`paxclip-logo-horizontal.svg`。
  - 位图 / 打包资产：`icons/paxclip.ico`、`icons/paxclip.icns`、`icons/paxclip-icon-256.png`、`icons/paxclip-icon-1024.png`、`icons/paxclip-mark-512.png`、`icons/paxclip-logo-horizontal-1024.png`。
- 可见层（菜单标题、窗口标题、关于页、帮助文案、无障碍标签、中文手册）已替换为 Paxclip。

### 0.2 磁盘上仍存在的旧名图标（A 级：已逐个核对文件）

| 平台 | 旧名图标路径 | 备注 |
| ---- | ---- | ---- |
| macOS 客户端 | `ClipmanMac/Sources/Clipman/Resources/ClipVault.icns` | 被 `package-release.sh`、`build-dev-app.sh` 复制进 `.app` |
| macOS 服务端外壳 | `ClipmanServerMac/Resources/ClipVaultServer.icns` | 被服务端打包脚本复制进 `ClipVault Server.app` |
| Linux 客户端 | `ClipmanLinux/app.clipvault.linux.png` | 被 `install.sh`、`build.sh` 安装到 `icons/hicolor/256x256/apps/` |

> A 级：直接读到实现代码或文件；B 级：由打包脚本 / 配置推导；C 级：需在对应真实工具链或实机上验证。

### 0.3 本机工具链限制（C 级）

本机为 Windows 11，**无 Xcode / SwiftPM、无 GTK4 / PyGObject、无 Linux 打包环境**；Go 1.23.12、Node v22.23.2。因此本清单只做静态梳理，所有第三层改动必须在对应平台真实工具链内编译、出包并验证。

---

## 1. 目标命名基线（建议）

以下为建议目标值，定稿前需在 ADR 中确认。显示名一律用 **Paxclip**；服务端外壳显示名 **Paxclip Server**。

| 维度 | 当前（旧） | 建议目标 | 说明 |
| ---- | ---- | ---- | ---- |
| macOS 显示名 | `ClipVault` | `Paxclip` | `CFBundleName` / `CFBundleDisplayName` |
| macOS 服务端显示名 | `ClipVault Server` | `Paxclip Server` | 托盘外壳，`LSUIElement=true` |
| macOS 可执行名 / `.app` | `ClipVault` / `ClipVault.app` | `Paxclip` / `Paxclip.app` | 第三层，影响升级接管与快捷方式 |
| macOS 服务端可执行名 | `ClipVault Server` | `Paxclip Server` | 第三层 |
| macOS Bundle ID | `app.clipvault.mac`、`app.clipvault.mac.dev`、`app.clipvault.server` | `app.paxclip.mac`、`app.paxclip.mac.dev`、`app.paxclip.server` | 第三层，改动后系统视为新身份 |
| macOS 登录项标签 | `app.clipvault.login` | `app.paxclip.login` | 第三层 |
| Linux 桌面应用 ID | `app.clipvault.linux` | `app.paxclip.linux` | `.desktop` / metainfo / `APP_ID` 三者一致 |
| Linux 可执行二进制 | `clipvault-linux` | `paxclip-linux` | 第三层 |
| Linux 后端二进制 | `clipvault-gui-backend` | `paxclip-gui-backend` | Go 后端 |
| Linux 数据 / 配置目录 | `clipvault-linux`、`~/.clipvault` | `paxclip-linux`、`~/.paxclip` | 第三层，需旧目录读取与迁移 |
| Linux Python 类名 | `ClipVaultApplication` | `PaxclipApplication` | 代码内部标识 |
| Swift 模块 / 可执行目标 | `ClipVault` | `Paxclip` | `Package.swift` 与全部 `@testable import` |
| macOS 安装包名 | `ClipVault-macOS-<ver>.zip`、`ClipVault-macOS-Intel-<ver>.zip` | `Paxclip-macOS-<ver>.zip`、`Paxclip-macOS-Intel-<ver>.zip` | 更新器按资产名匹配，需同步 |
| Linux 安装包名 | `ClipVault-Linux-GUI-<ver>-linux-<arch>.tar.gz` | `Paxclip-Linux-GUI-<ver>-linux-<arch>.tar.gz` | 更新器按前缀匹配，需同步 |

### 1.1 保持兼容、不随品牌改名的项（沿用备忘第 4 节口径）

- 数据 / 配置文件名：`clipvault-history.clipdb`、`clipvault-settings.json`、`clipvault-server-settings.json`、`clipvault-shared-state*.json` 等。
- 深链 / MIME：`application/x-clipman-server-connection`；配置后缀 `.clpconf`。
- 签名 Team：macOS `83NN3HS237`；iOS `8W266H5Z24`，iOS App Group `group.app.paxclip.ios`（本清单不涉及）。
- Go module 路径、C# namespace、Android namespace / applicationId（跨端另案）。

> 若未来连数据文件名、MIME、scheme、Team 也要改，属于跨端大迁移，需另立 ADR 并配套旧版本读取、密钥串迁移与重新签名方案。

---

## 2. 分层改造计划

### 2.1 阶段 A —— 仅替换图标资产（低风险，可先行）

只换图标文件与图标引用，**不改** Bundle ID、可执行名、显示名、数据目录。

#### 2.1.1 macOS 客户端

| 步骤 | 文件 / 位置 | 当前值（行号） | 动作 |
| ---- | ---- | ---- | ---- |
| A1 | 图标母版导出 | `Assets/brand/icons/paxclip.icns`（159 KB） | 从 `paxclip-app-icon.svg` 重新导出一份完整多尺寸 ICNS（16/32/64/128/256/512/1024 @1x@2x），核对尺寸档位齐全 |
| A2 | 资源落点 | `ClipmanMac/Sources/Clipman/Resources/` | 放入新 `paxclip.icns`，删除旧 `ClipVault.icns` |
| A3 | `Scripts/package-release.sh` | L98 `ICON="$ROOT/Sources/Clipman/Resources/ClipVault.icns"`；L103 `cp "$ICON" "$APP/Contents/Resources/ClipVault.icns"` | 路径改为 `paxclip.icns`；复制目标改为 `paxclip.icns` |
| A4 | `Scripts/package-release.sh` Info.plist | L113 `CFBundleIconFile = ClipVault` | 改为 `paxclip`（**不带扩展名**，macOS 会自动补 `.icns`） |
| A5 | `Scripts/build-dev-app.sh` | L38 `ICON=.../ClipVault.icns`；L43 复制目标 `ClipVault.icns`；L53 `CFBundleIconFile = ClipVault` | 同 A3/A4，改指 `paxclip.icns` / `paxclip` |

> 注意：`CFBundleIconFile` 的值必须与 `Resources/` 内实际图标文件名（去扩展名）一致；只换文件不改该字段会导致图标不显示（B 级，属 macOS 打包约定）。

#### 2.1.2 macOS 服务端外壳

| 步骤 | 文件 / 位置 | 当前值（行号） | 动作 |
| ---- | ---- | ---- | ---- |
| A6 | 图标母版导出 | 旧 `ClipVaultServer.icns`（1.24 MB） | 从 `paxclip-app-icon.svg`（或服务端专用变体）导出完整多尺寸 ICNS；**当前 `paxclip.icns` 仅 159 KB，需先确认其尺寸档位覆盖服务端所需**，不足则重新栅格化 |
| A7 | 资源落点 | `ClipmanServerMac/Resources/` | 放入新 `paxclip-server.icns`（或复用 `paxclip.icns`），删除旧 `ClipVaultServer.icns` |
| A8 | `Scripts/package-release.sh` | L49 `cp "$SERVER_ROOT/Resources/ClipVaultServer.icns" "$RESOURCES/ClipVaultServer.icns"`；L59 `CFBundleIconFile = ClipVaultServer` | 路径 / 复制目标 / `CFBundleIconFile` 同步改为新文件名（去扩展名） |

#### 2.1.3 Linux 客户端

| 步骤 | 文件 / 位置 | 当前值（行号） | 动作 |
| ---- | ---- | ---- | ---- |
| A9 | 图标母版导出 | 旧 `ClipmanLinux/app.clipvault.linux.png`（69 KB） | 从 `Assets/brand/paxclip-app-icon.svg` 栅格化 256×256 PNG（桌面入口用 256；如打包其他尺寸档位需一并补 `hicolor/<size>/apps/`） |
| A10 | 资源落点 | `ClipmanLinux/` | 新图标建议命名 `app.paxclip.linux.png`；旧 `app.clipvault.linux.png` 在阶段 C 改完桌面 ID 后再删除，阶段 A 可先保留旧名覆盖 |
| A11 | `install.sh` | L35 安装 `app.clipvault.linux.png` 到 `icons/.../app.clipvault.linux.png` | 与阶段 C 桌面 ID 同步改；图标文件名必须与 `.desktop` 的 `Icon=` 值一致 |
| A12 | `build.sh` | L627 打包 staging 复制 `app.clipvault.linux.png` | 同步新文件名 |
| A13 | `uninstall.sh` | L10 删除旧 PNG | 同步新文件名 |

> 阶段 A 只换图标内容时，可暂不改动 `.desktop` 的 `Icon=` 与文件命名；若直接改文件名，`Icon=` 必须同改，否则桌面入口图标落空（B 级）。

### 2.2 阶段 B —— 面向用户的显示名（中风险）

只改用户在系统界面看到的名称，**不改** Bundle ID、可执行名、二进制名、数据目录、类名。需在阶段 A 完成后进行。

#### 2.2.1 macOS 客户端

| 位置 | 文件 | 当前值（行号） | 目标 |
| ---- | ---- | ---- | ---- |
| Info.plist 显示名 | `Scripts/package-release.sh` | L117 `CFBundleName=ClipVault`；L119 `CFBundleDisplayName=ClipVault` | `Paxclip` |
| 权限描述 | 同上 | L131 `ClipVault needs access to...` | 文案改为 `Paxclip needs access to...` |
| Info.plist 显示名 | `Scripts/build-dev-app.sh` | L57 / L59 `ClipVault` | `Paxclip` |
| 权限描述 | 同上 | L69 | 同 L131 |
| 菜单 / 窗口 / 关于文案 | `Sources/Clipman/**`（Swift） | 残留的大写 `ClipVault` 面向用户字符串 | 已在可见层替换，阶段 B 做回归复核 |

> 阶段 B 保留 `CFBundleExecutable=ClipVault`、`CFBundleIdentifier=app.clipvault.mac`，因此已安装版本的升级、数据目录、钥匙串项不受影响。

#### 2.2.2 macOS 服务端外壳

| 位置 | 文件 | 当前值（行号） | 目标 |
| ---- | ---- | ---- | ---- |
| Info.plist 显示名 | `ClipmanServerMac/Scripts/package-release.sh` | L63 `CFBundleName=ClipVault Server`；L65 `CFBundleDisplayName=ClipVault Server` | `Paxclip Server` |

#### 2.2.3 Linux 客户端

| 位置 | 文件 | 当前值（行号） | 目标 |
| ---- | ---- | ---- | ---- |
| 桌面入口名 | `app.clipvault.linux.desktop` | L3 `Name=ClipVault` | `Paxclip` |
| 元数据名 | `app.clipvault.linux.metainfo.xml` | L4 `<name>ClipVault</name>`；L10 描述文案 | `Paxclip` / 描述改 Paxclip |
| GLib 应用名 | `clipman.py` | L142 `set_prgname("ClipVault")`；L143 `set_application_name("ClipVault")` | `Paxclip` |
| 窗口 / 状态 / 关于 | `clipman.py` | L1969 标题、L2038 状态、L2054 菜单项、L3212 标题、L6401 `program_name="ClipVault for Linux"`、L6446 诊断标题等 | 回归复核，面向用户文案为 Paxclip |
| 安装 / 卸载提示 | `install.sh` L43、`uninstall.sh` L16 | `ClipVault installed...` / `ClipVault was removed...` | `Paxclip` |

> 阶段 B 保留 `APP_ID`、`Exec=clipvault-linux`、二进制名、数据目录名；`set_prgname` 改变的是进程显示名，不改变 `APP_ID` 与桌面匹配关系。

### 2.3 阶段 C —— 内部身份标识（高风险，需 ADR + 工具链构建 + 重签 + 迁移）

这一层改动会改变安装身份、升级接管、数据落点与签名校验，**必须**在对应平台真实环境出包验证，并先制定旧版本数据 / 钥匙串迁移方案。

#### 2.3.1 macOS 客户端：Swift 模块与可执行目标

| 位置 | 文件 | 当前值（行号） | 目标 |
| ---- | ---- | ---- | ---- |
| 产品可执行名 | `Package.swift` | L11 `.executable(name: "ClipVault", ...)` | `Paxclip` |
| 可执行目标名 | `Package.swift` | L28–L42 `.executableTarget(name: "ClipVault", ...)` | `Paxclip`（路径 `Sources/Clipman` 可保留） |
| 测试依赖 | `Package.swift` | L67 `testTarget(name: "ClipmanAppTests", dependencies: ["ClipVault"])` | 依赖名改 `Paxclip` |
| 测试导入 | `Tests/ClipmanAppTests/*.swift` | `@testable import ClipVault`（`UpdateServiceTests`、`FileRestoreAccessTests`、`LegacyMigrationTests`、`UniversalClipboardTests`、`ContextHelpTests`、`FileHistorySelectionTests` 等） | `@testable import Paxclip` |
| 打包脚本可执行 | `Scripts/package-release.sh` | L93 `cp "$BIN_DIR/ClipVault" ".../MacOS/ClipVault"`；L94 lipo 校验；L103 资源 | 可执行名改 `Paxclip` |
| 打包脚本可执行 | `Scripts/build-dev-app.sh` | L34 复制；L84/85 `pkill` / `open` 路径 | 同步改 `Paxclip` |
| 临时 `.app` 路径 | `build-dev-app.sh` L7；`package-release.sh` L8 | `ClipVault.app` | `Paxclip.app` |
| ditto 父目录名 | `package-release.sh` | L163、L268 `--keepParent "ClipVault.app"` | `Paxclip.app` |
| 测试脚本 | `Scripts/test-startup-service.sh` | L31 `ClipVault.app`；L59 `app.clipvault.login.plist` | 同步新身份 |

#### 2.3.2 macOS 客户端：Bundle ID、登录项、签名校验

| 位置 | 文件 | 当前值（行号） | 目标 / 备注 |
| ---- | ---- | ---- | ---- |
| 发布版 Bundle ID | `package-release.sh` | L115 `app.clipvault.mac` | `app.paxclip.mac` |
| 开发版 Bundle ID | `build-dev-app.sh` | L55 `app.clipvault.mac.dev` | `app.paxclip.mac.dev` |
| Bundle ID 兜底 | `Sources/Clipman/AppController.swift` | L221 `Bundle.main.bundleIdentifier ?? "app.clipvault.mac"` | `app.paxclip.mac` |
| 登录项标签 | `Sources/Clipman/StartupService.swift` | L18 `label = "app.clipvault.login"` | `app.paxclip.login` |
| 更新签名校验 | `Sources/Clipman/UpdateService.swift` | L284 requirement `identifier "app.clipvault.mac"` | 与新 Bundle ID 一致；**签名校验不匹配会拒绝更新**（C 级，需实机验证） |
| 应用安装路径 | `UpdateService.swift` | L205 `/Applications/ClipVault.app`；L295 遍历 `lastPathComponent == "ClipVault.app"` | `Paxclip.app` |
| 更新暂存 / 脚本名 | `UpdateService.swift` | L189 `ClipVaultMac-<ver>.zip`；L206 `install-clipvault-update.zsh`；L181 暂存目录 | 同步新名 |
| 钥匙串服务名 | `AppController.swift` L19；`KeychainPasswordStore.swift` L9/10/15 | `ClipVault.server.token`、`ClipVault.clipdb.password` | 新增 `Paxclip.*` 服务名，并在迁移映射表中保留 `ClipVault.* → Paxclip.*` 兜底读取旧项 |
| 派发队列标签 / NSError 域 | `FileHistoryStore.swift` L13、`UpdateService.swift` L115/267/277/284、`PinnedHTTPTransport.swift` L104 | `ClipVault.FileHistoryStore`、`ClipVaultUpdate`、`app.clipvault.website-title-connection` | 内部标识可随新名；标签仅用于调试，不影响数据兼容 |
| User-Agent | `ServerStorageClient.swift` | L68 `ClipVaultMac/<version>` | `PaxclipMac/<version>`（服务端若按 UA 统计需同步） |
| 应用支持 / 缓存 / 日志目录 | `ClipmanSettings.swift` L193、`SettingsStore.swift` L13、`RuntimeLogger.swift` L17、`EmbeddedImagePasteboardFile.swift` L37 | `ClipVault` 目录段、`ClipVault Clipboard Files` | 改目录段需配套旧目录读取与迁移；缓存目录可直接更名 |
| 更新资产名选择器 | `MacReleaseAssetSelector.swift` L44/46；`Tests/.../MacReleaseAssetSelectorTests.swift` | `ClipVault-macOS-<ver>.zip`、`ClipVault-macOS-Intel-<ver>.zip` | 改 `Paxclip-*`，并同步测试样例 |
| 公证配置 | `package-release.sh` | L37 `NOTARY_PROFILE=ClipVaultNotary` | 改为新公证 profile（本机无 Xcode，C 级；需在 Apple 开发者账号内确认 profile 存在） |

#### 2.3.3 macOS 服务端外壳

| 位置 | 文件 | 当前值（行号） | 目标 / 备注 |
| ---- | ---- | ---- | ---- |
| `.app` 名 | `ClipmanServerMac/Scripts/package-release.sh` | L8 `$DIST/ClipVault Server.app` | `Paxclip Server.app` |
| 可执行名 | 同上 | L27 `swiftc -o "$MACOS/ClipVault Server"` | `Paxclip Server` |
| `CFBundleExecutable` | 同上 | L57 `ClipVault Server` | `Paxclip Server` |
| Bundle ID | 同上 | L61 `app.clipvault.server` | `app.paxclip.server` |
| 版本 / 手册路径 | 同上 | L12 `$ROOT/ClipVaultServer/version.txt`；L47 `$ROOT/ClipVaultServer/Manual.html` | **先核对实际目录名**（仓库服务端目录为 `ClipmanServer`），当前脚本路径与目录名是否一致需在 macOS 工具链内确认（B/C 级） |
| 打包 ZIP | 同上 | L82 `ClipmanServerMac-$VERSION.zip` | 可保留目录名前缀，或改 `PaxclipServerMac-$VERSION.zip`；与更新器匹配规则同步 |

#### 2.3.4 Linux 客户端：桌面 ID、二进制、数据目录

| 位置 | 文件 | 当前值（行号） | 目标 |
| ---- | ---- | ---- | ---- |
| 应用 ID | `clipman.py` | L32 `APP_ID = "app.clipvault.linux"` | `app.paxclip.linux` |
| 桌面入口文件 | `app.clipvault.linux.desktop` | L1 文件名；L3 `Name`；L5 `Exec=clipvault-linux %U`；L6 `Icon=app.clipvault.linux` | 文件改 `app.paxclip.linux.desktop`；`Name=Paxclip`；`Exec=paxclip-linux`；`Icon=app.paxclip.linux` |
| 元数据文件 | `app.clipvault.linux.metainfo.xml` | L3 `<id>`；L8 `developer id`；L12 `desktop-id`；L14 `<provides><binary>` | 桌面 ID、二进制名同步新值；`developer id` 与仓库主体一致 |
| MIME 说明文件 | `app.clipvault.linux.xml` | 文件名；L4 `<comment>` | 文件名随桌面 ID；MIME type `application/x-clipman-server-connection` **保留不改** |
| 安装脚本 | `install.sh` | L4 数据根 `clipvault-linux`；L29 `clipvault-linux`；L30 `clipvault-gui-backend`；L34–L37 桌面包 / 图标 / 元数据 / MIME | 全部改 `paxclip-linux` / `paxclip-gui-backend` / `app.paxclip.linux.*` |
| 卸载脚本 | `uninstall.sh` | L6–L12 目录、二进制、桌面、图标、元数据、MIME；L16 提示 | 同步新路径与新名；需保留对旧目录 `clipvault-linux`、旧 `~/.clipvault` 的清理或迁移说明 |
| 构建脚本 | `build.sh` | L7 临时目录；L12 staging `ClipVault-Linux-GUI`；L25 归档名；L31 后端输出；L626 二进制复制；L627 桌面包 / 图标；L632/633 校验；L634 后端可执行；L639/643 tar 条目 | 全部改 `paxclip-linux` / `paxclip-gui-backend` / `Paxclip-Linux-GUI`；归档名前缀与更新器一致 |
| Python 类名 | `clipman.py` | L6573 `ClipVaultApplication()`；测试 `test_content_features.py` L114/297、`test_context_help.py` L28/33/42/48/60/70/77/83/199/202、`test_content_features.py` L297 | 类名改 `PaxclipApplication`，测试引用同步 |
| 数据 / 配置 / 缓存目录 | `clipman.py` | L589 `clipboard-images`；L1357 `settings.json`；L1715 `sounds`；L1769 `clipvault-viewer`；L6431 `~/.clipvault`；L6364/6389 `update-result.json`；`clipman-updater.py` L33/6363/6364/6374/6389 | 目录段改 `paxclip-linux` / `~/.paxclip` / `paxclip-viewer`；**需旧目录读取与一次迁移** |
| 后端二进制 | `ClipmanLinuxBackend/**`（Go） | 后端输出名 `clipvault-gui-backend`；`clipman.py` L1527/1528 查找 | 二进制名改 `paxclip-gui-backend`；Go module 路径保留 |
| 更新器 | `update_service.py` | L61/127 UA；L94 资产前缀 `clipvault-linux-gui-`；L122 临时前缀；L162 后端名；`clipman-updater.py` L33/76 单元名 | UA、资产前缀、临时前缀、后端名同步新值 |
| 自动启动项 | `clipman.py` | L6405/6407 `autostart/app.clipvault.linux.desktop` | 随桌面 ID 改 |
| 关于页外链 | `clipman.py` L6401；`metainfo.xml` L13 | `https://github.com/OnjLouis/Clipman` | 改指 Paxclip 仓库 `https://github.com/kingscodesforyou/Paxclip`（与备忘第 4 节署名溯源区分：`SECURITY.md`、`CODE_SIGNING_POLICY.md` 保留上游署名） |

#### 2.3.5 阶段 C 必须配套的迁移项

1. **旧数据读取**：新版本首次启动时读取旧目录（macOS 应用支持目录 `ClipVault`、Linux `~/.config/clipvault-linux`、`~/.clipvault`），迁移到新目录后再写入；保留旧目录只读兜底一个版本周期。
2. **钥匙串迁移**：macOS 新增 `Paxclip.*` 服务名，读取时依次尝试 `Paxclip.* → ClipVault.* → Clipman.*`；`KeychainPasswordStore.swift` 迁移映射表补充新条目。
3. **升级接管**：macOS 替换 `/Applications/ClipVault.app` → `Paxclip.app`；Linux 替换 `~/.local/bin/clipvault-linux`；更新器资产名前缀、签名校验 requirement、Bundle ID 必须三者一致，否则升级被拒或安装后出现双份应用。
4. **重新签名 / 公证**：macOS 改 Bundle ID 后需用开发者账号重新签名并公证；Team `83NN3HS237` 是否沿用需在 ADR 确认。
5. **测试同步**：Swift `@testable import`、Python 类名、Go 后端名、资产名样例（`MacReleaseAssetSelectorTests`、`test_context_help.py`、`test_content_features.py`、`build.sh` 内联校验）全部同步，避免编译 / 测试引用悬空。

---

## 3. 推荐执行顺序

1. **ADR 定稿**：确认目标 Bundle ID、可执行名、数据目录、二进制名、是否沿用签名 Team；明确数据迁移与回退策略。
2. **阶段 A（图标）**：三平台从 SVG 母版重新导出图标，先只换图标内容与图标引用；分别在 macOS / Linux 环境出开发包确认图标显示。
3. **阶段 B（显示名）**：改 `.desktop` Name、Info.plist 显示名、GLib 应用名、关于页与提示文案；回归检查可见层无残留旧名。
4. **阶段 C（身份）**：按平台分批推进，建议顺序：macOS 客户端 → macOS 服务端外壳 → Linux；每完成一个平台即在真实工具链内 `swift build` / `go build` / Python 测试 + 出包验证。
5. **跨端一致性核对**：更新器资产名、UA、桌面 ID、二进制名、签名 requirement 在客户端与服务端两侧对齐。

## 4. 出包验证清单（每平台）

### 4.1 macOS

- [ ] `swift build`、`swift test` 通过，无未解析 `@testable import`。
- [ ] `.app/Contents/Info.plist` 中 `CFBundleExecutable`、`CFBundleIconFile`、`CFBundleIdentifier`、`CFBundleName/DisplayName` 一致。
- [ ] `Resources/` 内图标文件名与 `CFBundleIconFile`（去扩展名）匹配，Dock / Launchpad / 关于页显示 Paxclip 图标。
- [ ] 已装旧版本升级后：历史记录可见、历史口令与服务端 token 可解锁（钥匙串迁移命中）。
- [ ] 更新替换后旧 `.app` 残留被清理，无双份应用；签名校验 requirement 通过。
- [ ] 公证 profile 有效，`spctl` / Gatekeeper 允许打开。

### 4.2 Linux

- [ ] `go build ./...`（后端）、Python 导入与 `test_*.py` 通过。
- [ ] `desktop-file-validate`、`appstreamcli validate` 通过。
- [ ] 桌面入口名称、图标、`Exec`、`Icon` 与安装路径一致；`gtk-update-icon-cache` 后图标显示。
- [ ] 旧版本升级后：`~/.config/clipvault-linux`、`~/.clipvault` 数据被迁移到新目录；旧二进制被替换。
- [ ] 卸载脚本清理新目录、新二进制、新桌面入口、新图标、新元数据 / MIME 文件。
- [ ] 后端 `paxclip-gui-backend` 被前端按相邻路径或 `PATH` 正确拉起。

## 5. 风险与回退

| 风险 | 触发条件 | 后果 | 缓解 |
| ---- | ---- | ---- | ---- |
| 系统视为新应用 | 改 Bundle ID / 桌面 ID 但未迁移旧数据 | 历史、配置、钥匙串项不可见，出现双份入口 | 阶段 C 先落地旧数据 / 钥匙串迁移，再发新版 |
| 更新被拒 | 更新器资产名前缀、签名 requirement、Bundle ID 任一不一致 | 升级包安装失败或校验失败 | 2.3.5 第 3 条三方对齐，实机跑一次升级链路 |
| 图标不显示 | 图标文件名与 `CFBundleIconFile` / `Icon=` 不匹配 | 桌面 / Dock 回退默认图标 | 按 2.1.1 / 2.1.3 核对文件名去扩展名一致性 |
| 编译 / 测试悬空 | 改 Swift 模块名 / Python 类名未同步测试 | 构建失败或测试引用旧名 | 阶段 C 第 5 条测试同步清单逐项过 |
| 签名失效 | 改 Bundle ID 后未重新签名 / 公证 | Gatekeeper 拦截，无法打开 | 在 macOS 工具链内重新签名、公证 |

> 回退原则：阶段 A、B 未改身份标识，可直接回退图标 / 文案提交；阶段 C 任一平台验证不通过，回退该平台提交，保留旧身份标识与旧数据路径，待迁移方案补齐后再推进。

## 6. 待核对项（C 级，进入对应平台环境前确认）

- [ ] `ClipmanServerMac/Scripts/package-release.sh` L12 / L47 引用的 `$ROOT/ClipVaultServer/` 与仓库实际服务端目录名是否一致。
- [ ] `Assets/brand/icons/paxclip.icns` 尺寸档位是否覆盖 macOS 服务端外壳所需；不足则从 SVG 母版重新导出完整 ICNS。
- [ ] Linux 256px PNG 是否需要补其他 `hicolor/<size>/apps/` 档位。
- [ ] 签名 Team `83NN3HS237` 是否在 Paxclip 品牌下沿用，或更换为新主体开发者账号。
- [ ] 各平台更新器对资产名前缀、UA、桌面 ID 的匹配规则，服务端一侧是否需要同步放宽或更名。

## 7. Phase C 落地状态（本次提交）

> 工具链现状：本机 Go 1.23.12、Python 3.13.16 可校验；**无 Xcode/SwiftPM、无 GTK4/PyGObject**，Swift 与 Linux GTK 运行时未在此机出包验证。

### 7.1 已改名（身份标识 / 出包命名 / UA）

- **Linux 客户端**：桌面 ID `app.paxclip.linux`；桌面包 `app.paxclip.linux.{desktop,metainfo.xml,xml,png}`；启动二进制 `paxclip-linux`；后端 `paxclip-gui-backend`；归档 `Paxclip-Linux-GUI`；更新资产前缀 `paxclip-linux-gui-`；UA `paxclip-linux/`、`paxclip-linux-gui/`；关于页 / 外链指向 `kingscodesforyou/Paxclip`；临时单元前缀 `paxclip-linux-restart-`。
- **macOS 客户端**：Swift 可执行 target / 产物 `Paxclip`；`Paxclip.app`；Bundle ID `app.paxclip.mac` / 开发版 `app.paxclip.mac.dev`；登录项 `app.paxclip.login`；公证 profile `PaxclipNotary`；ZIP `Paxclip-macOS-*.zip`；UA `PaxclipMac/`；更新器应用路径、签名 requirement、资产选择器 `Paxclip-macOS-*.zip` 同步；`@testable import Paxclip`。
- **macOS 服务端外壳**：`Paxclip Server.app`；可执行 `Paxclip Server`；Bundle ID `app.paxclip.server`；ZIP `PaxclipServerMac-*.zip` / 组合包 `PaxclipServer-*.zip`；登录项 `app.paxclip.server.plist`；更新资产名 `PaxclipServer-<ver>.zip`；修正失效的 `$ROOT/ClipVaultServer/` 路径为实际目录 `$ROOT/ClipmanServer/`。
- **图标**：`ClipVault.icns`、`ClipVaultServer.icns` 已移除，替换为品牌母版导出的 `Paxclip.icns` / `PaxclipServer.icns`。

### 7.2 刻意保留（兼容旧配置 / 历史，本轮未改）

- 磁盘数据 / 配置目录段：Linux `clipvault-linux`、`~/.clipvault`、`clipvault-viewer`；macOS 应用支持目录 `ClipVault` / `ClipVault Clipboard Files`；服务端 `ClipVault Server` 目录段。
- 历史库与配置文件名：`clipvault-history.clipdb`、`clipvault-server-settings.json`、`clipvault-server-connection.txt`、`clipvault-server-setup-link.json`、`clipvault-server-wrapper.log` 等。
- 环境变量 `CLIPVAULT_*` / `CLIPMAN_*`；MIME `application/x-clipman-server-connection`；`.clpconf` 后缀。
- 钥匙串服务名 `ClipVault.clipdb.password` / `ClipVault.server.token` 及其到 `Clipman.*` 的遗留映射；Go module 路径；C# namespace；Python 类名 `ClipmanApplication`；签名 Team `83NN3HS237`。
- 内部调试标识：派发队列标签、NSError 域、`ClipVaultServerUpdate`、隐藏暂存 / 回滚目录 `.clipvault-server-update-` / `.clipvault-server-rollback-`、内部方法名与临时目录名。

### 7.3 待办 / 延后项

- **数据目录段更名**：若最终改为 `paxclip-*` / `~/.paxclip`，必须先补旧目录读取与一次性迁移兜底（见 2.3.5），否则旧配置与历史不可见。
- **钥匙串新服务名**：macOS 尚未新增 `Paxclip.*` 服务名并补充 `Paxclip.* → ClipVault.* → Clipman.*` 读取链。
- **Windows 外壳**：组合脚本中 `ClipVault Server.exe` 文件名、Windows 客户端二进制 / 互斥体 / 目录名本轮未改，属独立 Windows 改名批次。
- **Android / iOS / CLI / ServerLinux 内部标识**：清单范围外，仍保留 `ClipVault` / `clipvault` 内部 ID。
- **Swift 出包验证**：需在装有 Xcode/SwiftPM 的 macOS 环境跑 `swift build` / `swift test`，核对 Info.plist、签名 requirement、公证 profile 与升级链路。
