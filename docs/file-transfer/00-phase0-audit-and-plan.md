# Clipman 跨设备文件剪贴板 —— Phase 0 代码审计报告与增量开发计划

> **历史文档说明（2026-12-18）**：本文是 Phase 0 审计时的快照（基线 `d342385`，2026-12-12），保持原样仅作历史记录。文中提到的 `ClipmanServer*`、服务端同步、`Build-ServerBundle.ps1`、Sync Rules 等均已随 `5146f3b`（仅局域网无服务端架构，见 `docs/adr/0008-local-network-only-serverless-architecture.md` 与 `docs/lan-only-migration-plan.md`）删除或改写； Relay / 中转方案也已作废。当前状态与待办以 `15-handoff-prompt.md` 为准。

- 审计对象：`E:/workspace/ideaProject/clipman/Clipman`（分支 `main`，HEAD `d342385`，工作树干净）
- 审计日期：2026-12-12
- 阶段：Phase 0（审计阶段未修改核心代码；后续 Phase 1–3 的实现与结果见 `01`–`04` 文档）
- 结论摘要：仓库是一个**成熟的多端剪贴板管理器**，五个客户端用五种技术栈实现，文件历史目前是**机器本地**的（只存路径、不传内容），跨设备同步只同步文本/链接/富文本 `.clipdb` 桶。真正的跨设备文件粘贴**完全不存在**，需要新增引擎与协议；但各平台均已具备可复用的「文件路径 → 剪贴板」写入能力，因此第一阶段 Windows ↔ Windows 的现实成本可控。

---

## 0. 审计范围、方法与证据等级

### 0.1 实际检查过的内容

| 范围 | 检查对象 |
| --- | --- |
| 文档 | `README.md`、`Manual.html`、`GettingStarted.html`、`SECURITY.md`、`CODE_SIGNING_POLICY.md`、`sync-rules-spec.md`、`clipman-cli-spec.md`、`ClipmanMac/README.md`、`ClipmanServer/Manual.html` |
| 构建 / CI | `Build.ps1`、`Build-ServerBundle.ps1`、`.github/workflows/*.yml`、`ClipmanMac/Scripts/package-release.sh`、`ClipmanMac/Package.swift`、`ClipmanAndroid/app/build.gradle.kts`、`ClipmanLinux/install.sh`、`ClipmanServerDocker/*` |
| Windows 客户端 | `src/` 全部 69 个 `.cs` 文件（28,828 行，重点精读 8 个） |
| macOS 客户端 | `ClipmanMac/Sources/**`（Swift，约 20,948 行，重点精读 6 个） |
| Linux 客户端 | `ClipmanLinux/clipman.py`（5,669 行，GTK4）+ `ClipmanLinuxBackend/**`（Go，约 12,500 行含测试） |
| Android 客户端 | `ClipmanAndroid/app/src/main/**`、`app/src/test/**`、`AndroidManifest.xml`、`build.gradle.kts` |
| iOS 客户端 | `ClipmanIOS/**`（Swift，约 15,664 行含测试）、`Info.plist`、entitlements、Share Extension |
| 服务端 | `ClipmanServerLinux/clipman_server.py`（111,468 字节，权威实现）、`ClipmanServerWindows/Program.cs`、`ClipmanServerMac/Sources/ClipmanServer/main.swift`（均为 Python 服务的托盘外壳） |
| 测试 | `tests/Run-WindowsRegressionTests.ps1` + `tests/WindowsRegressionTests.cs`（3,962 行）、`ClipmanMac/Tests/**`、`ClipmanLinux/test_*.py`、`ClipmanLinuxBackend/**/**_test.go`、`ClipmanAndroid/app/src/test/**`（22 个文件）、`ClipmanIOS/ClipmanIOSTests/**`（21 个文件）、`ClipmanServerLinux/test_*.py` |

### 0.2 方法与证据等级

本次审计是**静态源码阅读**。当前环境是 Linux 沙箱，**没有执行任何平台构建、单元测试或实机剪贴板实验**。因此报告中每一条结论都标注等级：

- **【A】** 直接读到实现代码，行为可确证（如「文件历史上限 200 条」）。
- **【B】** 从构建脚本/配置/清单推导（如「macOS 应用未启用 App Sandbox」）。
- **【C】** 待验证：需要实机、特定系统版本或运行时才能确认（如 TLS 1.3 在 .NET Framework 上是否协商成功）。**本报告不会把 C 级结论当成已可用。**

### 0.3 已知的仓库内规格写作惯例

`sync-rules-spec.md` 已确立本项目规格文档的写法：编号小节、跨客户端测试向量（token/password 固定样例）、`Known limitations (accepted)` 专节。新增的 `file-transfer/1` 协议文档（Phase 1 交付）将沿用同一惯例，便于后续 review 与回归。

---

## 1. 项目架构

### 1.1 仓库布局

```
Clipman/
├─ src/                    Windows 客户端（WinForms，C#，.NET Framework）
├─ ClipmanMac/             macOS 客户端（Swift 6 / AppKit，SwiftPM）
├─ ClipmanLinux/           Linux 客户端 GUI（Python 3 + GTK4）
├─ ClipmanLinuxBackend/    Linux 客户端后端（Go，通过 stdin/stdout JSON 行协议通信）
├─ ClipmanAndroid/         Android 客户端（Kotlin + Jetpack Compose）
├─ ClipmanIOS/             iOS 客户端（SwiftUI）+ ClipmanShareExtension + Shared
├─ ClipmanServerLinux/     Clipman Server 权威实现（Python 3 标准库 http.server）
├─ ClipmanServerWindows/   Windows 托盘外壳（C#，启动/更新 Python 服务）
├─ ClipmanServerMac/       macOS 外壳（Swift，启动/更新 Python 服务）
├─ ClipmanServerDocker/    容器化发布
├─ ClipmanCli/             命令行伴侣（Go，面向 AI agent / 脚本）
├─ tests/                  Windows 回归测试（csc 编译的独立 exe）
├─ tools/ClipmanFixtures/  跨客户端测试固件生成器
├─ Assets/                 共享 SQLite 定义、音效
├─ Build.ps1               用 csc.exe 打包 Windows 便携版
└─ *.html, *.md            文档站点源（GitHub Pages）
```

### 1.2 各平台技术栈与版本基线

| 平台 | 语言 / UI | 版本 | 最低系统 | 构建方式 | 依赖策略 |
| --- | --- | --- | --- | --- | --- |
| Windows | C# 5 / WinForms | 3.1.15 | 未声明（依赖系统 .NET Framework 4.x） | `Build.ps1` → `csc.exe`（`Framework64\v4.0.30319`），**无 csproj、无 NuGet** | 仅 GAC 程序集（System.Web、System.Drawing…） |
| macOS | Swift 6 / AppKit | 3.1.15 | macOS 13.0 | SwiftPM + `package-release.sh`（Developer ID 签名 + 公证） | **零第三方依赖**（仅系统框架 + 自带 C shim） |
| Linux | Python 3 / GTK4 (`gi`) + Go 后端 | 3.1.9 | 未声明（GTK4 需较新发行版） | `build.sh` / `install.sh` | Python 仅标准库 + PyGObject；Go 仅 `golang.org/x/{net,sys,image}` + tcell |
| Android | Kotlin / Jetpack Compose | 3.1.6 (versionCode 34) | **minSdk 26**，target/compileSdk 35 | Gradle + Kotlin 插件 | androidx + kotlinx.serialization |
| iOS | Swift / SwiftUI | 3.1.11 (build 311101) | **iOS 16.0** | Xcode 工程 + Share Extension | 系统框架，零第三方依赖 |
| Server | Python 3 标准库 | 2.7.2 | — | 单文件脚本 + 安装器 | 仅标准库（`http.server`、`ssl`、`hashlib`、`hmac`） |
| CLI | Go 1.26 | 0.10.0 | — | `go build` | tcell、x/net、x/sys |

> 版本存在跨平台落差（Linux 3.1.9 / Android 3.1.6 / iOS 3.1.11 / Windows·Mac 3.1.15）。这意味着**新协议必须自带版本协商**，并且**旧客户端不感知新功能时不能报错**。

### 1.3 运行模型

| 平台 | 进程模型 | 剪贴板访问模型 | 数据位置 |
| --- | --- | --- | --- |
| Windows | 单进程 WinForms，`Mutex Local\\ClipmanPortableSingleInstance` 保证单实例（`src/Program.cs:146`）；隐藏 message window 接收 `WM_CLIPBOARDUPDATE` | **事件驱动**（`AddClipboardFormatListener`，`src/ClipmanApplicationContext.cs:125`） | 便携目录 `Settings\`（`clipman-settings.json`、`clipman-history.clipdb`、`<机器名>-file-history.clipdb`、`<机器名>-secrets.clipdb`） |
| macOS | 单 app（LSUIElement 式菜单栏），`@MainActor` + 专用 `DispatchQueue` 做磁盘 IO | **轮询** `NSPasteboard.changeCount`，0.6 s（ClipMerge 开启时 0.1 s）（`ClipboardMonitor.swift:70`） | 用户自选数据文件夹；Application Support 只存指针 |
| Linux | 双进程：GTK4 GUI（Python） ⇄ Go 后端（stdin/stdout 的**每行一个 JSON** RPC，`clipman.py:1363 Backend`、`main.go:143` bufio.Scanner） | GTK4 `Gdk.Clipboard` 的 `changed` 信号 + 去抖轮询（`clipman.py:2161`） | 后端进程管理 `.clipdb` 与文件历史 |
| Android | 单 Activity（Compose），无常驻服务 | **仅前台读取**（`ClipboardManager.primaryClip`，`RichTextClipboard.read`），无后台监听 | `AtomicFile` 本地 `.clipdb` + `SecureSettings` |
| iOS | 单 App + Share Extension（app group `group.me.onj.clipman.ios`） | `UIPasteboard`，仅前台；**不支持文件类型** | App 沙盒 + app group 容器 |

### 1.4 数据契约（不可破坏的部分）

- 文本/链接/富文本历史容器：`CLIPDB1`（gzip）或 `CLIPDB2`（PBKDF2-HMAC-SHA256 150,000 次 → AES-CBC + HMAC-SHA256 加密封装）。实现见 `src/ClipDatabaseFile.cs:206-300`，三端（Swift/Kotlin/Go）各有对等实现。
- 上限：本地文件 ≤ 272 MiB、解压后 ≤ 256 MiB、服务端默认 `MaxDatabaseBytes` 64 MiB。
- **文件历史是独立容器**（`<机器名>-file-history.clipdb`），不是共享文本库的一部分 → 本次新增绝不需要动 `.clipdb` 结构（符合任务书「不得直接修改原有数据库格式」）。
- 新增状态（配对设备、传输队列、缓存索引）应使用**新的独立 JSON 文件**，不写入 `.clipdb`。

---

## 2. 各平台剪贴板实现位置

| 平台 | 变更监听 | 捕获文件路径 | 写入文件到剪贴板 | Copy/Cut 识别 | 自写抑制 |
| --- | --- | --- | --- | --- | --- |
| Windows | `AddClipboardFormatListener` + `WM_CLIPBOARDUPDATE` → `HandleClipboardUpdate`（`ClipmanApplicationContext.cs:125, 817, 3366`） | `ReadClipboardEventSummary`（`:1333`），`DataFormats.FileDrop`（CF_HDROP）→ `string[]` | `WriteMergedFilesToClipboard`（`:1206`）：`DataObject.SetFileDropList` + `Preferred DropEffect` | `ClipboardDropEffect`（`:1368`）/ `DescribeDropEffect`（`:1385`）读 `Preferred DropEffect` 位标志 | `SetClipboardIgnoringNotification` + `ClipboardNotificationState.Ignore/ShouldProcess`（`src/ClipboardNotificationState.cs`） |
| macOS | `Timer` 轮询 `changeCount`（`ClipboardMonitor.swift:70-84`） | `filePaths(from:)`（`:590-618`）读 `public.file-url` / `NSFilenamesPboardType` | `writeInternalFiles(_:includeText:)`（`:167-179`）`pasteboard.writeObjects([NSURL])` | 无（Finder 拖放语义未读取；ClipMerge 的 Cut 仅通过读文本判断） | `ignoredChangeCount` + `suppressRemoteEchoText`（`:181`） |
| Linux | GTK4 `clipboard.connect("changed")` → 100 ms 去抖 → `read_text_async`（`clipman.py:2143-2186`） | `parse_file_clipboard_payload`（`:819`）解析 `text/uri-list` / `x-special/gnome-copied-files` / `x-special/nautilus-clipboard` | `_set_file_clipboard(paths, operation)`（`:3407-3418`）：三格式联合 `Gdk.ContentProvider`（含 `copy\n`/`cut\n` 前缀） | 同上，首行 `copy`/`cut` 标记 → `"Copy"`/`"Move"` | `own_clipboard_files` 签名比对（`is_companion_file_clipboard_text`，`:811`） |
| Android | **无**（仅前台/分享 Intent 读取） | 无（`AndroidImageClipboard` 只处理图片 `ClipData`） | `AndroidImageClipboard.createNativeClip`（`ClipData.newUri` + `ClipDescription`） | 无 | 无（前台读取天然无回环） |
| iOS | **无**（系统不允许后台读剪贴板） | **不支持**（`UIPasteboard` 无文件类型语义） | **不支持** | 无 | 无 |

要点：
1. **Windows / macOS / Linux 三端已经能把「本地文件路径」写进系统剪贴板，并被文件管理器正常粘贴**——这正是远程接收阶段最后一公里的关键能力，可直接复用。
2. Android 的 `ClipData.newUri` 路径已存在（当前只用于单张图片），是文件剪贴板的基础。
3. iOS 的 `UIPasteboard` 无法承载文件；iOS 端只能做到「接收 + 保存到 Files + 系统分享」。

---

## 3. 现有文件历史实现机制

| 维度 | Windows | macOS | Linux | Android / iOS |
| --- | --- | --- | --- | --- |
| 类 | `FileClipboardEventStore`（573 行） | `FileHistoryStore`（411 行） | `backend/file_history.go` | **无** |
| 容器 | `<机器名>-file-history.clipdb`，`Version=1` | 同名同结构 | 同容器 | — |
| 模型 | `ClipboardEventSummary { Id, CapturedAt, Source, Operation, SourceMachine, ContainsText, FileCount, Files[], Formats[], Pinned, ManualOrder }`（`src/Models.cs`） | `FileClipboardEvent`（等价字段） | 等价 | — |
| 内容 | **仅存路径字符串**，不存文件字节 | 同 | 同 | — |
| 上限 | 200 条（`MaxEvents`），超出裁剪未固定条目 | 200 条 | 200 条（`maxFileEvents`，`file_history.go:20`） | — |
| 加密 | 与文本历史同一密码（`ClipDatabaseFile`） | 同 | 同 | — |
| 跨进程刷新 | `FileSystemWatcher` + 500 ms 去抖重载 | 文件夹监听 | 后端 `revision` 比对 | — |
| 跨设备同步 | **不同步**（README 明确：桌面文件历史保留在本机，因为路径只对本机有意义） | 同 | 同 | — |
| 失效清理 | 可选 `AutoRemoveUnavailableFileHistoryEvents` | 同 | 同 | — |

**审计结论**：现有文件历史是「本机路径清单」，不可用于跨设备（目标机没有这些路径）。跨设备必须传输**文件内容**，并为每条远程事件建立独立的「远程文件事件」概念，避免污染本机路径历史语义。同理，`Files[]` 中若混入缓存路径，`RemoveUnavailableEvents` 会在清理缓存后删除记录——新增缓存引用保护时必须区分这两类事件。

---

## 4. 现有服务器同步机制

### 4.1 形态

- 权威实现唯一：`ClipmanServerLinux/clipman_server.py`（`http.server.ThreadingHTTPServer`，HTTP/1.1，可选 TLS，`ssl.SSLContext`）。
- Windows / macOS 的「Clipman Server.app/exe」只是**托盘外壳**：定位 Python、启动/重启/更新脚本、生成证书、写连接文件（`ClipmanServerWindows/Program.cs:921 PythonLauncher`、`ClipmanServerMac/main.swift:37 scriptURL`）。

### 4.2 接口（`Handler.route`，`clipman_server.py:1869-1926`）

| 方法 | 路径 | 作用 |
| --- | --- | --- |
| GET/HEAD | `/` | 存活探测文本 |
| GET | `/api/v1/health` | 状态 JSON（免鉴权） |
| HEAD | `/api/v1/database/{id}` | 取 `X-Clipman-Revision` / `ETag` + 长度 |
| GET | `/api/v1/database/{id}` | 下载整桶 |
| PUT | `/api/v1/database/{id}` | 上传整桶（`If-Match` 乐观并发 / `If-None-Match: *` 仅创建） |
| GET | `/api/v1/backups`、POST `/api/v1/restore?name=` | 备份列表与恢复 |
| GET | `/web[/...]`、`/setup/{code}` | 可选浏览器界面、临时上手链接 |

### 4.3 鉴权与信任

- `Authorization: Bearer <AuthToken>`，`hmac.compare_digest` 恒定时间比较（`:1937`）。
- 桶标识 = `ServerDatabaseIdentity.FromTokenAndPassword(token, password)`（客户端计算，服务端不可解密历史）。
- TLS 可选：`CaFile/CertFile/KeyFile`；客户端把私有 CA PEM 写进连接文件，`ServerStorageClient.ValidatePrivateAuthority` 做**证书链 + 根公钥比对**（`src/ServerStorageClient.cs:160-210`）；macOS 侧 `PinnedHTTPTransport` 用 `Network.framework` 手工组 HTTP 并校验叶子证书。
- 默认 `Host=127.0.0.1`、`Port=49152`；公网明文 HTTP 被拒绝，除非显式 `AllowInsecureRemote`。

### 4.4 同步方式

- **轮询**：客户端 `ClipStore` 用 `System.Threading.Timer` 按自适应间隔 HEAD → 变化则 GET → 三方合并 → PUT（`src/ClipStore.cs:1453-1700`）。**服务端没有任何推送/长连接**。
- 冲突解决：`SyncConflictResolver` + `DeletedEntries` 墓碑 + `ModifiedUnixMs` + 按设备排序规则。
- 频道（Sync Rules）：同一 token/password 下按组/来源/图片分桶，见 `sync-rules-spec.md`。

### 4.5 结论

服务端**没有**设备注册表、在线状态、推送通道、文件通道。它不能作为文件传输的传输面，最多作为「配对信息交换」的可选辅助（例如把一个 `.clpconf` 里的配对邀请发给另一台设备）。因此：

- 文件数据**必须设备直连**（符合任务书「文件数据优先通过设备间直连传输」）。
- **不得改动**上述任何端点/字段；新增能力不进入 `/api/v1/*`。

---

## 5. 可直接复用的类与方法

### 5.1 Windows（C#）

| 组件 | 位置 | 用途 |
| --- | --- | --- |
| `ClipboardNotificationState`（`Ignore` / `ShouldProcess`） | `src/ClipboardNotificationState.cs` | 远程写入剪贴板后抑制自身回环（**关键**：否则 A→B 接收后 B 会再次广播） |
| `SetClipboardIgnoringNotification` | `src/ClipmanApplicationContext.cs:658, 742, 751` | 同上的一致封装，已处理 `GetClipboardSequenceNumber` 竞争 |
| `ReadClipboardEventSummary` + `ClipboardDropEffect` | `:1333-1393` | 文件事件捕获与 Copy/Cut 判定，直接作为 FileManifest 扫描触发点 |
| `WriteMergedFilesToClipboard` | `:1206-1224` | 写入 CF_HDROP + `Preferred DropEffect` 的可复用模板 |
| `RichImageFileDropData` | `src/RichImageFileDropData.cs` | **临时文件缓存范式**：`Guid` 子目录、24 h TTL、8 MiB/16 目录上限、原子写 + 时间戳、后台 `Cleanup`。`TransferCache` 应沿用同一模型（但需加入「被剪贴板引用则跳过清理」） |
| `ClipDatabaseFile.SaveAtomic` | `src/ClipDatabaseFile.cs:66` | 原子提交（写 `.tmp` → 替换）范式，可用于传输状态文件与分块落盘 |
| `SettingsStore` | `src/SettingsStore.cs` | 设置读写、默认值、未知字段容忍 → 新增设置项天然向后兼容 |
| `JsonUtil` / `Program.WriteRuntimeLog` | `src/JsonUtil.cs`、`src/Program.cs` | JSON 序列化（JavaScriptSerializer）与运行时日志 |
| `SoundService` | `src/SoundService.cs` | 完成/失败音效 |
| `PreferencesForm` 的 Tab 模式 | `src/PreferencesForm.cs:92-407` | 新增「File transfer」页与无障碍标签的既有范式 |
| `NetworkSecurity.EnableModernTls` | `src/NetworkSecurity.cs` | 已有 TLS 1.2/1.3 协商开关（注意：它为 `ServicePointManager` 服务，`SslStream` 需另行设置） |

### 5.2 macOS / iOS（Swift）

| 组件 | 位置 | 用途 |
| --- | --- | --- |
| `ClipboardMonitor.writeInternalFiles` | `ClipboardMonitor.swift:167` | 文件 URL 写入剪贴板（Finder 可直接 ⌘V） |
| `ClipboardMonitor.filePaths` | `:590` | 文件 URL 捕获 |
| `PasteboardSnapshot` | `:4-34` | 写剪贴板后恢复用户原内容（Quick Paste 用），远程发布可借鉴「先快照后写」 |
| `ignoredChangeCount` / `suppressRemoteEchoText` | `:181` | 自写抑制与远程回显抑制 |
| `PinnedHTTPTransport`（450 行） | `PinnedHTTPTransport.swift` | **TLS 连接 + 证书校验 + 手工 HTTP 解码**的现成范式（`NWConnection` + `sec_protocol_options_set_peer_authentication_required`），是 macOS/iOS 直连传输的最佳起点 |
| `FileRestoreAccess` | `FileRestoreAccess.swift` | 网络卷/TCC 权限探测，粘贴前预检路径可读性 |
| `FileHistoryStore` | `FileHistoryStore.swift` | 后台队列 + 原子写 + 变更回调范式 |
| `KeychainPasswordStore` | `KeychainPasswordStore.swift` | 设备私钥存储（Keychain）范式 |
| `ClipDatabaseFile`（`ClipmanCore`） | `Sources/ClipmanCore/ClipDatabaseFile.swift` | 容器编解码（本任务不需要修改） |

### 5.3 Linux（Python + Go）

| 组件 | 位置 | 用途 |
| --- | --- | --- |
| `parse_file_clipboard_payload` | `clipman.py:819` | 解析 `text/uri-list`、`x-special/*-copied-files`，已含 copy/cut |
| `_set_file_clipboard` | `:3407` | 多格式联合 ContentProvider 写入，**已在 Nautilus 等生效** |
| `is_file_manager_clipboard_payload` / `is_companion_file_clipboard_text` | `:801, 811` | 回环抑制 |
| `ImageClipboardCache`（TTL + 过期回调） | `:586-640` | 缓存生命周期范式 |
| `Backend.call` JSON 行 RPC | `:1363-1430` | GUI ⇄ 后端通信，文件传输引擎应放在**后端**（Go 有 `crypto/tls`、`crypto/ecdh`、`encoding/binary`；Python 端无 ECDH 能力，仅标准库） |
| Go `internal/server/client.go` | 后端 | 现有 HTTPS 客户端与证书处理范式 |
| Go `file_history.go` / `transfer.go` | 后端 | 文件事件模型与「传输槽位」命名可复用 |

### 5.4 Android / iOS

| 组件 | 位置 | 用途 |
| --- | --- | --- |
| `AndroidImageClipboard.createNativeClip` | `AndroidImageClipboard.kt:98-115` | `ClipData.newUri` + 多 MIME 的现成写法，扩展到多文件只需多个 `ClipData.Item` |
| `FileProvider`（`update_file_paths.xml`） | `AndroidManifest.xml` | 现有 `content://` 出口；需新增 `<cache-path>`/专用子目录条目 |
| `RichTextClipboard.read` | `RichTextClipboard.kt` | `ClipDescription` 过滤范式 |
| `LocalHistoryStore`（`AtomicFile`） | `LocalHistoryStore.kt` | 原子落盘范式 |
| `ClipmanShareExtension/ShareViewController.swift` | iOS | 接收外部文件的现成入口（当前只处理图片/文本，可扩展为 `public.item`） |
| `LSSupportsOpeningDocumentsInPlace` + `CFBundleDocumentTypes` | `Info.plist` | App 已能接收/暴露文档；保存到 Files 走 `UIDocumentPickerViewController` |

---

## 6. 需要新增的模块

新增一个**独立的 File Transfer Engine**，位于现有同步体系之外；每个平台各自实现，但共享同一份协议与测试向量。

| 模块 | Windows | macOS | Linux | Android | iOS |
| --- | --- | --- | --- | --- | --- |
| `FileManifest`（扫描/树/大小/SHA-256/空目录/特殊文件/符号链接防护） | `src/FileTransferManifest.cs` | `Sources/Clipman/FileTransfer/FileTransferManifest.swift`（或 `ClipmanCore`） | 后端 Go `internal/filetransfer/manifest.go` | `java/me/onj/clipman/filetransfer/FileTransferManifest.kt` | `ClipmanIOS/Core/FileTransfer/Manifest.swift` |
| `DeviceDiscovery`（mDNS/DNS-SD，服务名 `_clipman-file._tcp.local.`） | `src/FileTransferDiscovery.cs`（Win10 1809+ `dnsapi.dll` P/Invoke **或** 自研最小 mDNS） | `FileTransferDiscovery.swift`（`NetServiceBrowser`/`NWBrowser`） | Go `internal/filetransfer/mdns.go`（`golang.org/x/net/ipv4` 已在依赖中） | `NsdManager` | `NWBrowser` + `NSBonjourServices` |
| `DeviceSecurity`（设备密钥、配对、信任库、TLS 对端校验） | `src/FileTransferIdentity.cs` / `FileTransferTrustStore.cs` | 同（Keychain 存私钥） | Go `internal/filetransfer/identity.go` | `KeyStore`（EC P-256） | Keychain（Secure Enclave 可选） |
| `FileTransferEngine`（任务、分块、并发、进度、续传、重试、取消、校验） | `src/FileTransferEngine.cs` + `FileTransferProtocol.cs` | `FileTransferEngine.swift` | Go `internal/filetransfer/engine.go` | `FileTransferService.kt` | `FileTransferService.swift` |
| `TransferCache`（临时区、配额、TTL、引用保护、磁盘检查） | `src/FileTransferCache.cs` | `FileTransferCache.swift` | Go `internal/filetransfer/cache.go` | `TransferCache.kt` | `TransferCache.swift` |
| `RemoteClipboard`（远程事件、发布、过期、冲突） | `src/FileTransferClipboardBridge.cs` | `FileTransferClipboardBridge.swift` | Go + GTK 回调 | `RemoteClipboardService.kt` | `RemoteInbox.swift`（受限） |
| `PlatformClipboardAdapter` | `src/ClipboardFileAdapter.cs` | `ClipboardFileAdapter.swift` | GUI 侧 `clipman.py`（读） + 后端（写请求回调） | `ClipboardFileAdapter.kt` | **仅收件箱 + 保存/分享** |
| 配对与传输 UI | `PreferencesForm` 新页 + 传输历史对话框 | `PreferencesWindowController` 新页 | GTK 首选项新页 | Compose 设置页 | SwiftUI 设置页 |

**跨语言一致性是最大风险**：同一份协议要在 5 种语言里实现，必须有**共享测试向量**（JSON manifest / 分块哈希 / 状态机迁移表），放在 `tools/ClipmanFixtures/` 旁新增 `file-transfer-vectors/`，由 Windows 回归测试、Swift XCTest、Go test、Kotlin JUnit、XCTest 五端同时校验（沿用现有跨客户端固件惯例）。

---

## 7. 需要修改的文件

### 7.1 Windows（改动最小路径）

| 文件 | 改动 | 影响面 / 兼容性 |
| --- | --- | --- |
| `src/Models.cs` | `AppSettings` 增加文件传输设置字段 + 新增 `FileTransferSettings`、`PairedDeviceRecord`、`TransferTaskRecord` 模型 | 设置 JSON 由 `JavaScriptSerializer` 读取，**旧版本读新文件会忽略未知字段**；新版本读旧文件走默认值 → 双向兼容 |
| `src/SettingsStore.cs` | 新增默认值、路径（缓存目录、`paired-devices.json`、`transfer-state.json`）、规范化 | 仅追加，不改既有键 |
| `src/ClipmanApplicationContext.cs` | ① `HandleCapturedFileEvent`（`:1121`）后挂接「Copy 事件 → 创建传输任务」；② 远程完成后写入剪贴板（复用 `SetClipboardIgnoringNotification`）；③ 托盘菜单/状态；④ 生命周期 Dispose | 需保证**文本/链接/图片/文件历史路径完全不变**；新增逻辑全部包在 `settings.FileTransferEnabled` 之后，默认关闭 |
| `src/JsonUtil.cs` | 若 `TransferTaskRecord` 需要数组/字典等 `JavaScriptSerializer` 支持的类型则无需改动；若需要忽略未知字段的严格契约，在此补充容错 | `JavaScriptSerializer` 默认忽略未知 JSON 成员（**需在 Phase 1 用回归测试确认**，这是「新版本设置被旧版本读取」的前提） |
| `src/PreferencesForm.cs` | 新增 `File transfer` TabPage（启用、自动接收、发现、缓存目录/上限/保留、并发、设备管理、传输历史、清缓存） | 复用现有控件工厂与 `ContextHelp` 无障碍说明；`LastPreferencesTab` 索引会变（Clamp 已做保护，见 `:407`） |
| `src/ContextHelp.cs` | 为新设置项补帮助文本（现有测试 `PreferencesHaveContextHelp` 会检查覆盖率） | 该测试是既有红线，新控件必须同步加说明 |
| `src/NativeMethods.cs` | 如采用 `dnsapi.dll` 方案则追加 P/Invoke；如第二阶段做虚拟文件，追加 COM 互操作声明 | 追加式，不影响现有导出 |
| `tests/Run-WindowsRegressionTests.ps1` | **必须改**：`Get-ChildItem src -Filter *.cs` 是**非递归**（第 26 行）；`Build.ps1:150` 同样非递归 | 两种选择：把所有新 `.cs` 平铺在 `src/`（**推荐**，零脚本改动），或把两个脚本改成 `-Recurse`（增加构建风险）。本计划选择**平铺 + 文件名前缀 `FileTransfer*`** |
| `tests/WindowsRegressionTests.cs` | 追加传输核心单元测试 | 现有 3,962 行测试必须继续全绿 |

### 7.2 macOS

| 文件 | 改动 |
| --- | --- |
| `ClipmanMac/Sources/Clipman/ClipmanSettings.swift`、`SettingsStore.swift` | 新增设置项与默认值（JSON 解码需容忍缺字段——现有实现已用 `decodeIfPresent`） |
| `ClipmanMac/Sources/Clipman/AppController.swift` | 挂接发现/引擎/远程发布；`didCaptureFiles` 分支创建任务 |
| `ClipmanMac/Sources/Clipman/PreferencesWindowController.swift` | 新增 File transfer 面板（沿用现有可访问性标签范式） |
| `ClipmanMac/Sources/Clipman/ClipboardMonitor.swift` | 仅**追加** `writeInternalFiles` 的引用计数保护（缓存文件被剪贴板引用期间不可清理），不改现有行为 |
| `ClipmanMac/Scripts/package-release.sh` | `Info.plist` 增加 `NSBonjourServices`（`_clipman-file._tcp`）与本地网络用途说明（当前只有 `NSNetworkVolumesUsageDescription`） |
| `ClipmanMac/Package.swift` | 如新代码放入独立 target（建议放 `Clipman` target，避免影响 `ClipmanCore` 契约；纯协议逻辑可进 `ClipmanCore` 以便 XCTest） |

### 7.3 Linux

| 文件 | 改动 |
| --- | --- |
| `ClipmanLinuxBackend/internal/filetransfer/*`（新包） | 引擎、发现、身份、缓存、协议 |
| `ClipmanLinuxBackend/cmd/clipman-gui-backend/main.go` | 新增 RPC 动作（`file_transfer_*`、`pair_*`、`cache_*`），只追加 `case` 分支 |
| `ClipmanLinux/clipman.py` | 首选项页新增「File transfer」；剪贴板写入请求（后端 → GUI 回调）与回环标记；传输状态列表 |
| `ClipmanLinuxBackend/go.mod` | 原则上**无需新增依赖**（`x/net/ipv4` 已用于组播） |
| `ClipmanLinux/install.sh` | 如需要，声明 D-Bus/组播相关说明；不新增系统包依赖 |

### 7.4 Android

| 文件 | 改动 |
| --- | --- |
| `ClipmanAndroid/app/src/main/java/me/onj/clipman/filetransfer/**`（新） | 引擎、NSD 发现、密钥（`KeyStore`）、缓存、前台服务 |
| `AndroidManifest.xml` | 追加：`FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_DATA_SYNC`、专用 `ContentProvider`（`exported=false`, `grantUriPermissions=true`）、`NSD` 无需权限；**不新增** `READ_CLIPBOARD`（系统不允许） |
| `app/src/main/res/xml/*_paths.xml` | 新增缓存目录出口供 `FileProvider`/专用 Provider 使用 |
| `build.gradle.kts` | 不新增第三方依赖（用 `java.net` / `javax.net.ssl` / `NsdManager`） |
| `app/src/main/java/me/onj/clipman/MainActivity.kt`、设置 UI | 新设置页、传输历史、保存/分享动作 |

### 7.5 iOS

| 文件 | 改动 |
| --- | --- |
| `ClipmanIOS/ClipmanIOS/Core/FileTransfer/**`（新） | 收件箱、缓存、引擎（前台/后台任务内）、发现（`NWBrowser`） |
| `ClipmanIOS/ClipmanIOS/Support/Info.plist` | 追加 `NSBonjourServices`（`_clipman-file._tcp`）；`UIBackgroundModes` **不新增**（避免审核与耗电风险，改用 `beginBackgroundTask` 限时） |
| `ClipmanIOS/ClipmanShareExtension/**` | 扩展接收类型，支持把收到的文件分享给 Clipman |
| `ClipmanIOS/ClipmanIOS/Views/SettingsView.swift` | 新设置页与「收件箱」 |
| `ClipmanIOS/ClipmanIOS.xcodeproj/project.pbxproj` | 新增文件引用（需注意 PBX 组结构） |

### 7.6 严禁改动的部分（回归红线）

`src/ClipDatabaseFile.cs` 的容器格式、`ServerStorageClient` 的端点与头、`clipman_server.py` 的 `route()` 分支、`SyncConflictResolver`、`ClipMerge` 的击键语义、各平台既有快捷键与 `Quick Paste/Quick Clip` 流程。

---

## 8. 平台 API 兼容性矩阵

图例：**✅ 已有代码佐证【A】** / **🟡 平台支持但需实现【B】** / **🔴 平台不支持** / **❓ 待验证【C】**

| 能力 | Windows | macOS | Linux | Android | iOS |
| --- | --- | --- | --- | --- | --- |
| 捕获「文件被复制」 | ✅ CF_HDROP + `WM_CLIPBOARDUPDATE`（已实现） | ✅ `public.file-url`（已实现） | ✅ `text/uri-list` + `gnome-copied-files`（已实现） | 🔴 无后台监听；🟡 仅前台可读 `ClipData` | 🔴 无后台监听；🔴 系统无文件剪贴板 |
| 把文件路径写入剪贴板供系统粘贴 | ✅ `SetFileDropList`（Explorer ⌘V 可用，已用于图像/合并） | ✅ `writeObjects([NSURL])`（Finder ⌘V 可用） | ✅ `_set_file_clipboard`（Nautilus 已验证于图像路径） | 🟡 `ClipData.newUri` + 专用 Provider（需实机验证跨应用 URI 授权） | 🔴 |
| 识别 Copy vs Cut | ✅ `Preferred DropEffect` | 🟡 需读 `NSPasteboard` 的 `NSDragOperation` 语义（当前未实现） | ✅ `copy`/`cut` 前缀 | 🔴 | 🔴 |
| 后台常驻传输 | ✅ WinForms 常驻 | ✅ 菜单栏常驻 | ✅ 常驻（GUI + 后端） | 🟡 前台服务（Android 14 需 `dataSync` 类型与用户可见通知） | 🔴 仅 `beginBackgroundTask` 短时窗口 |
| mDNS/DNS-SD 广播与浏览 | ❓ `dnsapi.dll`（Win10 1809+）或自研最小 mDNS | ✅ Bonjour（`NetService`/`NWBrowser`） | 🟡 自研最小 mDNS（`x/net`）或 Avahi D-Bus | ✅ `NsdManager`（API 16+） | 🟡 `NWBrowser` + `NSBonjourServices` |
| TLS 1.3 | ❓ `SslStream` + `SslProtocols.Tls13` 需 .NET Framework 4.8.1 且 Win11 | ✅ 系统 TLS | ✅ OpenSSL 1.1.1+ | ❓ API 29+（API 26-28 无 1.3） | ✅ 系统 TLS（1.3） |
| ECDH P-256 设备密钥 | ✅ `ECDiffieHellmanCng`（CNG） | ✅ CryptoKit | ✅ Go `crypto/ecdh` | ✅ `KeyPairGenerator("EC")` + `KeyStore` | ✅ CryptoKit |
| 证书固定（自签对端） | ✅ 模式已在 `ServerStorageClient.ValidatePrivateAuthority` | ✅ 模式已在 `PinnedHTTPTransport` | ✅ Go `tls.Config.VerifyPeerCertificate` | ✅ `X509TrustManager` 自定义 | 🟡 `sec_protocol_options_set_verify_block` |
| 沙盒限制 | 无（`asInvoker`） | **无 App Sandbox**（仅 hardened runtime）【B】 | 无（Flatpak/Snap 未发行） | scoped storage（SAF） | 沙盒 + TCC；网络需 `NSLocalNetworkUsageDescription`（已有） |
| 打开接收到的文件 | ✅ 但**禁止自动打开** | ✅ 同左 | ✅ 同左 | 🟡 `FileProvider` URI 交给外部应用 | 🟡 `UIDocumentPicker`/分享 |

**必须在 Phase 0 就承认的三条硬限制**：

1. **iOS 无法把文件放进系统剪贴板**，也无法在后台读剪贴板 → iOS 只能「接收 + 存 Files + 分享」，「在别的 App 里 ⌘V」不可实现。这是系统限制，不可用私有 API 绕过。
2. **Android 8/9 无 TLS 1.3**（API 26-28），**.NET Framework 依赖系统 Schannel** → 若坚持「强制 TLS 1.3 唯一」，Windows 需 Win11 + 4.8.1 且 Android 8/9 直接不支持。
3. **Linux Wayland 的剪贴板由合成器持有**；GUI 进程退出后内容可能失效 → 缓存文件与进程存活期必须被显式建模。

---

## 9. 技术风险（按严重度）

| # | 风险 | 级别 | 说明 | 缓解 |
| --- | --- | --- | --- | --- |
| R1 | 跨语言协议实现漂移 | **高** | 五端各写一遍分块/状态机/哈希，极易不一致 | Phase 1 先定稿协议 + 共享测试向量；所有实现以向量为验收门槛 |
| R2 | 剪贴板回环（A→B→A 无限传输） | **高** | 远程写入再被本机监听捕获 | 复用 `ClipboardNotificationState.Ignore` / `ignoredChangeCount` / `own_clipboard_files`，并在 manifest 中携带 `origin_device_id` 与 `transfer_id` 去重 |
| R3 | 缓存清理与剪贴板引用竞争 | **高** | Explorer/Finder 粘贴时才读文件；若此时被清理 → 粘贴失败 | 引用计数 + 「最近被写入剪贴板的路径」白名单 + 清理前探测可读性（`FileRestoreAccess` 同思路）；原子提交（临时名 → 校验 → 重命名） |
| R4 | TLS 1.3 不可得（Windows/旧 Android） | 中 | 见 §8 | 协商策略：优先 1.3、允许 1.2 + AEAD 套件；身份靠**证书固定**而非版本；在文档中记录 |
| R5 | mDNS 在 Windows 上实现成本 | 中 | `dnsapi.dll` P/Invoke 结构复杂；自研 mDNS 需正确实现 5353 组播、TTL、冲突处理 | Phase 2 先用「手填 IP/端口 + 手动配对」跑通传输核心，再补自动发现；发现失败不影响核心可用性 |
| R6 | Windows 构建脚本非递归 glob | 中 | 新文件放子目录会**静默不参与编译** | 全部平铺 `src/FileTransfer*.cs`（本计划已采用） |
| R7 | 大文件/海量小文件内存与句柄 | 中 | 任务书明确禁止整文件入内存 | 固定 4 MiB 分块流式读写 + `FileOptions.SequentialScan`；并发任务上限 2；每任务单文件串行 |
| R8 | 路径穿越 / 符号链接逃逸 | **高（安全）** | 恶意 manifest | 规范化后校验前缀、拒绝绝对路径/`..`/NTFS 保留名/ADS `:`、`O_NOFOLLOW` 语义、跨设备名比较、深度/数量/大小上限 |
| R9 | 无线网络切换导致连接中断 | 中 | 笔记本休眠、AP 漫游 | 断点续传（已接收分块位图）+ 指数退避重连 + 任务 `PAUSED` 状态 |
| R10 | 现有功能回归 | **高** | 剪贴板链路是共享的 | 每个 Phase 后跑 Windows 回归套件 + 各端测试；新逻辑默认关闭（opt-in），先灰度 |
| R11 | Android 前台服务政策（FGS 类型） | 中 | Android 14 起 `dataSync` 前台服务有 6 小时/日上限与用户可见通知要求 | 传输结束即停服务；长任务提示用户 |
| R12 | iOS 后台暂停导致传输半途终止 | 中 | 系统挂起 App | 任务持久化 + 恢复；提示「请保持 Clipman 在前台」 |
| R13 | Windows 虚拟文件（CFSTR_FILEDESCRIPTORW） | 低（延后） | 需 COM `IDataObject` 延迟渲染，Explorer 兼容性复杂 | 明确**不阻塞**第一阶段；第二阶段单独立项 |
| R14 | 配对码被中间人窃取 | 中 | 首次配对 | 6 位码 + ECDH 绑定 + 双向确认哈希 + 双方指纹显示；配对只在用户显式操作时开启 60 s 窗口 |

---

## 10. 推荐开发顺序（与任务书 Phase 对齐）

> 每个 Phase 结束必须产出：修改文件清单、测试报告、文档更新，并**等待确认**后再进入下一个 Phase。

| Phase | 范围 | 关键验收 | 不做的事 |
| --- | --- | --- | --- |
| **0（本次）** | 审计 + 计划 + 协议草案 + 决策确认 | 本文档 + 用户确认 §11 | 不改任何核心代码 ✅ |
| **1 传输核心** | `FileManifest`、分块、SHA-256、状态机、`TransferCache`、续传、路径安全；**纯逻辑，无网络** | 单元测试：单文件/多文件/空目录/深层/中文/特殊字符/大文件/海量小文件/路径穿越/符号链接/超限；状态迁移表全绿；跨端测试向量固件生成 | 不碰剪贴板、不碰网络 |
| **2 局域网通信** | mDNS 发现、配对（6 位码 + ECDH）、TLS 直连、分块传输、续传、取消、过期；两个测试客户端互传 | 两台 Windows 间跑通 1 GB 文件、断网续传、篡改分块被拒、未配对被拒 | 不接系统剪贴板 |
| **3 Windows** | CF_HDROP 捕获 → 自动发送；接收 → 校验 → 写 CF_HDROP；W→W 真实 Ctrl+C/Ctrl+V | Explorer 真粘贴（单文件/多文件/文件夹/空目录）；回环为 0；既有功能回归全绿 | 不做虚拟文件；不做 Cut 跨设备删除 |
| **4 macOS** | NSPasteboard 捕获/写入；W↔Mac、Mac↔Mac | Finder ⌘V 真粘贴；TCC/网络卷权限提示正确 | 不做虚拟文件 |
| **5 Linux + Android** | Linux：GTK 捕获 + 后端引擎 + `_set_file_clipboard` 发布；Android：NSD + 前台服务 + 收件箱 + `ClipData` Provider + SAF 保存/分享 | Linux 三个文件管理器粘贴验证（Nautilus/Dolphin/Thunar）；Android 收文件并可保存/分享 | Android 不承诺「后台监听剪贴板」 |
| **6 iOS** | 收件箱、Files 保存、分享扩展扩展 | iOS 16/17/18 真机接收 Windows 文件并保存 | 不承诺剪贴板粘贴（系统限制） |
| **7 整体** | 性能、安全、兼容、稳定性；文档收口 | 任务书 §11 全矩阵；性能数据；已知限制说明 | — |

**Phase 1 的排序理由**：协议与安全校验是唯一「一处写错、五处复制」的部分，必须先固化为可测纯逻辑；否则 Phase 2 之后任何修复都要改 5 份代码。

---

## 11. 需要你确认的 5 个决策（默认建议已给）

> **确认记录（2026-12-12）**
> - **D1 已确认**：(b) 优先 TLS 1.3、允许 1.2 + AEAD 回退；身份安全由设备公钥固定 + 配对码绑定保证。
> - **D2 已确认**：(b) 默认只发给一台首选设备，另提供「广播到所有已配对设备」开关（默认关闭）。
> - **D3–D7 尚未逐条答复**：Phase 1 是纯逻辑（不涉及网络、发现、剪贴板），不受 D3/D4/D5 影响，因此先按「建议值」执行；任一项若被否决，最晚在受影响的 Phase 开始前调整即可（D3→Phase 5、D4→Phase 2、D5→Phase 6）。

| # | 决策 | 选项 | 我的建议 |
| --- | --- | --- | --- |
| D1 | **TLS 版本策略** | (a) 强制 TLS 1.3；(b) 优先 1.3、允许 1.2 + AEAD | ✅ **已确认 (b)**。理由：.NET Framework 需 4.8.1+Win11 才有 1.3【C】，Android 8/9 不可能 1.3。身份安全由**设备公钥固定 + 配对码绑定**保证，不依赖版本号。文档中明确记录该偏离。 |
| D2 | **多设备在线时的发送策略** | (a) 发给所有在线已配对设备；(b) 只发给「当前目标设备」（可配置） | ✅ **已确认 (b) 默认单目标**（最近一次主动配对的/用户选定的首选设备），另有「广播到所有已配对设备」开关，默认关闭。符合「不允许向所有未授权设备广播」的精神。 |
| D3 | **Linux 引擎落点** | (a) Python GUI 进程；(b) Go 后端 | **(b)**。Python 端仅标准库，无 ECDH；Go 已有 `crypto/tls`、`crypto/ecdh`、`x/net/ipv4`。GUI 只负责剪贴板读写与 UI。 |
| D4 | **mDNS 实现方式** | (a) 各平台手写最小 mDNS（Windows C#、Go）；(b) 引入第三方库 | **(a) + 平台原生**：macOS/iOS 用 Bonjour，Android 用 `NsdManager`，Windows 先做「手填地址 + 手动配对」再评估 `dnsapi.dll`。**不在 Phase 2 前引入新依赖**。 |
| D5 | **iOS 的验收口径** | (a) 视为「未实现」；(b) 标注「部分完成 / 受系统限制」 | **(b)**，并且 UI 与文档都明说：iOS 收件箱 + Files + 分享可用，系统剪贴板文件粘贴不可用。 |

另外两个**执行层面的默认约定**（如无异议我按此执行）：

- **D6**：所有新 C# 文件**平铺**在 `src/`，文件名统一 `FileTransfer*` 前缀，避免改 `Build.ps1` 与测试脚本的非递归 glob。
- **D7**：所有新功能**默认关闭**（`FileTransferEnabled=false`），设置项 opt-in；不改变任何既有默认行为。

---

## 12. 附录

### A. `file-transfer/1` 协议草案（Phase 1 定稿）

**传输面**：单条 TLS/TCP 长连接承载一个任务；控制消息为 JSON，文件数据为二进制帧。不使用 Base64。

```
Frame := uint32_be length | uint8 type | payload[length-1]
type: 1 HELLO 2 HELLO_ACK 3 MANIFEST 4 MANIFEST_RESULT 5 CHUNK_REQUEST
      6 CHUNK_DATA 7 CHUNK_RESULT 8 ENTRY_COMPLETE 9 TASK_STATE 10 CANCEL
      11 ERROR 12 PING 13 PONG
约束: control JSON ≤ 1 MiB；CHUNK_DATA payload = 4 MiB + 32 字节头；单帧 ≤ 4 MiB + 4 KiB
```

**Manifest（JSON）**

```json
{
  "protocol": "file-transfer/1",
  "transfer_id": "8f2c...（uuid4）",
  "source_device_id": "did:clipman:p256:<base64url-公钥指纹>",
  "source_device_name": "DESKTOP-7F3A",
  "operation": "copy",
  "root_name": "项目资料",
  "total_files": 12,
  "total_directories": 4,
  "total_bytes": 1288490188,
  "chunk_size": 4194304,
  "created_unix_ms": 1765000000000,
  "expires_unix_ms": 1765086400000,
  "entries": [
    {"entry_id":"d1","relative_path":"项目资料","type":"directory"},
    {"entry_id":"d2","relative_path":"项目资料/空目录","type":"directory"},
    {"entry_id":"f1","relative_path":"项目资料/说明.txt","type":"file",
     "size":1234,"sha256":"<hex64>","modified_time":1764000000}
  ]
}
```

规则：`relative_path` 一律相对且使用 `/`；**不含**绝对路径、`..`、盘符、NTFS 保留名；`root_name` 提供顶层容器名以支持「复制一个文件夹」。

**状态机**（禁止跳步；`VERIFYING` 必须在 `COMPLETED` 之前）

```
CREATED → MANIFEST_SENT → ACCEPTED → TRANSFERRING → VERIFYING → COMPLETED → CLIPBOARD_READY
                │              │           │             │
                ├→ FAILED      ├→ CANCELLED├→ PAUSED ────┤
                └→ EXPIRED     └→ EXPIRED  └→ FAILED     └→ FAILED
```

**续传**：接收端按 `entry_id` 维护「已确认分块位图」并在 `MANIFEST_RESULT.received` 中回传；发送端只补发缺口。分块确认携带该块 SHA-256，接收端据此拒绝篡改。

**取消/过期**：`CANCEL` 双向有效；`expires_unix_ms` 到期由接收端清理缓存并置 `EXPIRED`。

### B. 默认参数（全部可配置）

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `chunk_size` | 4 MiB | 协议声明值，接收端可下调 |
| 最大并发任务 | 2 | `MaxConcurrentTransfers` |
| 缓存上限 | 5 GB | `TransferCacheMaxBytes`，超限按 LRU + 引用保护淘汰 |
| 缓存保留 | 24 h | `TransferRetentionHours` |
| 单任务最大文件数 | 10,000 | `MaxFilesPerTransfer` |
| 单文件最大 | 20 GB | `MaxFileBytes` |
| 单任务最大字节 | 50 GB | `MaxTransferBytes` |
| 目录深度上限 | 64 | `MaxPathDepth` |
| 单次重试 | 5 次，指数退避 1s→30s | 连接级与分块级分别计数 |
| 配对窗口 | 60 s | 超时作废配对码 |
| 端口 | 动态（mDNS 通告） | 不固定端口，避免冲突 |

### C. 新增文件落点（概览）

```
src/FileTransferProtocol.cs, FileTransferManifest.cs, FileTransferEngine.cs,
src/FileTransferCache.cs, FileTransferIdentity.cs, FileTransferTrustStore.cs,
src/FileTransferDiscovery.cs, FileTransferClipboardBridge.cs, ClipboardFileAdapter.cs,
src/FileTransferHistoryForm.cs, FileTransferDevicesForm.cs
src/FileTransferSettingsPage.cs（或并入 PreferencesForm）

ClipmanMac/Sources/Clipman/FileTransfer/*.swift
ClipmanLinuxBackend/internal/filetransfer/*.go  +  cmd/.../file_transfer.go
ClipmanAndroid/app/src/main/java/me/onj/clipman/filetransfer/*.kt
ClipmanIOS/ClipmanIOS/Core/FileTransfer/*.swift

tools/file-transfer-vectors/*.json          （跨端共享测试向量）
tests/FileTransferTests.cs                  （并入现有 Windows 回归套件）
docs/file-transfer/01-protocol.md, 02-platforms.md, 03-known-limitations.md（后续 Phase 产出）
```

### D. 测试落点（沿用现有结构，不新建框架）

| 平台 | 现有机制 | 新测试放置 |
| --- | --- | --- |
| Windows | `tests/Run-WindowsRegressionTests.ps1` → csc 编译 `src/*.cs` + `WindowsRegressionTests.cs` 为独立 exe | 新建 `tests/FileTransferTests.cs`，并在脚本的 sources 列表中加入该文件（脚本本身需加一行，属最小改动） |
| macOS | SwiftPM `ClipmanCoreTests` / `ClipmanAppTests` | 协议逻辑放 `ClipmanCore` 可测；传输集成放新 `FileTransferTests` |
| Linux | `python -m unittest test_*.py` + Go `go test ./...` | Go 单测 `internal/filetransfer/*_test.go`；GUI 侧仅轻量 `test_file_transfer_ui.py` |
| Android | JUnit `app/src/test` | `filetransfer/` 纯逻辑 JUnit + 1 个 `androidTest` 验证 Provider 授权 |
| iOS | XCTest `ClipmanIOSTests` | `FileTransferManifestTests`、`TransferCacheTests` |
| 跨端 | `tools/ClipmanFixtures` | 新增 `tools/file-transfer-vectors` 生成器与校验器 |

---

## 13. Phase 0 结论

1. **技术上可行**，且第一阶段（Windows ↔ Windows）成本可控：捕获（CF_HDROP）与真实粘贴（`SetFileDropList`）两端的底层能力**已经存在并在生产使用**，缺的是「内容传输」与「远程事件发布」。
2. **不需要修改任何数据库格式**：文件历史本来就是独立容器，新增状态用独立 JSON 文件。
3. **不需要修改 Clipman Server**：文件数据走设备直连；服务器现有端点保持原样。
4. **三处必须在设计上让步**（不是代码问题）：iOS 剪贴板文件粘贴、Android 8/9 的 TLS 1.3、以及 Windows 虚拟文件第二阶段。
5. **最大工程风险不在功能，而在跨五端的一致性**，因此 Phase 1 必须先固化协议与共享测试向量。

**下一步**：D1/D2 已确认。请给出「进入 Phase 1」的确认后，我只做传输核心与单元测试（Manifest / 分块 / 哈希 / 状态机 / 缓存 / 续传 / 路径安全），不触碰网络、剪贴板与 UI；期间会先落定 `file-transfer/1` 协议文档与跨端测试向量。
