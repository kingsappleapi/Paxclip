# Paxclip 跨设备文件剪贴板（Cross-device File Clipboard）项目审查与最小改动设计报告

> **历史设计说明（2026-12-18）**：本报告是 `1e767b4` 时的审查与设计快照，保持原样仅作历史记录。其中「Paxclip Server 端到端加密中转」「`/api/v2/relay/*`」「Remote Pairing 二维码」「跨网配对」以及引用的 ADR-0002/0007、`13-relay-contract.md` 均已作废并随 `5146f3b` 删除；当前架构为仅局域网无服务端（见 `docs/adr/0008-local-network-only-serverless-architecture.md`），剩余待办以 `15-handoff-prompt.md` 为准。

- **审查基线**：`main` @ `1e767b4`（基于实际源码静态审计；未修改任何业务源代码）
- **定位与前提**：本项目是在成熟多端剪贴板管理器 Paxclip（衍生自 Clipman）上的**功能增量演进**，而非重写工具
- **权威术语表**：[GLOSSARY.md](../../GLOSSARY.md)
- **核心架构决策**：[docs/adr/0001–0007](../adr/)

---

## 1. 执行摘要与已拍板决策总表

### 1.1 代码审查最关键发现

在修改任何代码前对全仓库源码核查后，确认仓库**并非零基础**，而是呈现出鲜明的“桌面领先、移动端与服务端中转空白、且既有自动策略与新需求存在 6 处冲突”的现状：

1. **桌面三端已落地两套局域网文件传输实现**：
   - `src/`（Windows C# 5）已有 41 个 `FileTransfer*.cs` 文件；
   - `ClipmanMac/Sources/`（macOS Swift）已有 38 个 `FileTransfer*.swift` 文件；
   - `ClipmanLinuxBackend/internal/filetransfer/`（Go）已完成 `file-transfer/1` 与 `file-transfer/2` 协议内核与后端 RPC（[ClipmanLinux/clipman.py](../../ClipmanLinux/clipman.py) 已接通 v1 UI，v2 直传对话框尚未接入）。
2. **移动端与 Server 中转目前为零**：
   - `ClipmanAndroid`（Kotlin / Compose）仅有基于 `FileProvider` 的单张图片剪贴板与分享（[AndroidImageClipboard.kt](../../ClipmanAndroid/app/src/main/java/me/onj/clipman/AndroidImageClipboard.kt)、[AndroidImageEntryActions.kt](../../ClipmanAndroid/app/src/main/java/me/onj/clipman/AndroidImageEntryActions.kt)），**没有任何文件传输、NSD 发现、设备身份或跨设备文件缓存代码**。
   - `ClipmanIOS`（SwiftUI + Share Extension）**没有任何文件传输代码**，且受系统 `UIPasteboard` 限制无法写入通用文件。
   - [ClipmanServerLinux/clipman_server.py](../../ClipmanServerLinux/clipman_server.py) 仅有 `.clipdb` 整桶轮询端点（`HEAD/GET/PUT /api/v1/database/{id}`，默认单桶上限 `MaxDatabaseBytes = 64 MiB`），**没有任何文件中转或事件信令端点**。
3. **既有 `file-transfer/1` 与本次产品目标存在 6 处核心冲突**：
   - `file-transfer/1` 默认全量推送（单文件 20 GB / 单任务 50 GB）且**默认递归文件夹**；新需求要求**小文件（默认 20 MB）自动缓存 + 大文件元数据先行按需拉取 + 文件夹默认不自动递归**。
   - `file-transfer/1` 中的 `CHUNK_REQUEST`（帧 5）目前写死返回 `pull_unsupported`；新需求要求真正的**按需拉取**。
   - [FileTransferClipboardAdapter.cs](../../src/FileTransferClipboardAdapter.cs#L28) 在构造 `CF_HDROP` 时同时调用了 `data.SetText(...)` 写入本地路径字符串（且 [FileTransferTests.cs](../../tests/FileTransferTests.cs#L656) 断言存在 `UnicodeText`），可能导致微信桌面版等目标软件误贴成纯文本路径。
   - `file-transfer/1` 收完文件后无条件写剪贴板，且缺少**防过期任务覆盖用户新剪贴板**的 `Clipboard Guard`。
   - 桌面端缓存默认 **5 GB / 24 小时**，缺少按内容 `SHA-256` 去重与引用计数；新需求建议 **1 GB / 7 天** 与去重/一致性自检。
   - 传输前敏感文件过滤、单设备接收权限与撤销即时失效、以及主历史界面的一级文件操作入口均需补齐或重构。

### 1.2 三轮拷问已拍板决策总表（Q1–Q18）

| 问题 | 决策摘要 | 对应 ADR / 规范 |
| --- | --- | --- |
| **Q1** 演进路线 | 保留 `file-transfer/2`（Direct Send）原样用于手动另存目录；演进既有底座（身份/配对/发现/TLS/分帧/缓存）支撑 Cross-device File Clipboard | [ADR-0001](../adr/0001-evolve-file-transfer-keep-direct-send.md) |
| **Q2** 传输面 | 优先局域网 TLS 直连 + 可选 Paxclip Server 端到端加密分块中转；抽象传输接口，跨网 NAT 穿透 P2P 延后 | [ADR-0002](../adr/0002-lan-direct-plus-e2ee-server-relay.md) |
| **Q3** 交付顺序 | 契约与平台接口覆盖五端；实施上 **M1 优先打通 Windows ↔ Android + Server Relay**（含真机微信 PDF 验证），M2 同步补齐 macOS / Linux / iOS | §6 实施计划 |
| **Q4** 权限边界 | 以加密证书固定的 **Trusted Device**（扩展 `paired-devices.json`）作为唯一文件权限与撤销边界，不复用 `sync-rules-spec.md` 频道 | [ADR-0003](../adr/0003-trusted-devices-as-file-auth-boundary.md) |
| **Q5** 主 UI 入口 | 跨设备文件条目纳入主剪贴板历史，与本机路径历史（Local File History）明确分区/区分，不另建复杂网盘 | §3.8 |
| **Q6** 文档治理 | 根目录建立权威 [GLOSSARY.md](../../GLOSSARY.md)，`docs/adr/` 精炼记录不可逆决策，本报告作为设计基线 | [GLOSSARY.md](../../GLOSSARY.md) |
| **Q7** 哈希时机 | 小文件（≤ 阈值）流式预算 `SHA-256` 支持秒级去重；大文件元数据不预读盘，`sha256` 留空立即公告，按需拉取时用 **Rolling Digest** 端到端校验 | [ADR-0004](../adr/0004-lazy-hash-and-rolling-digest-for-large-clips.md) |
| **Q8** 中转加密 | 每次中转随机 256-bit `CEK` 加密元数据与分块，并用各允许接收的 Trusted Device 公钥（ECDH P-256）分别包裹 `wrapped_key`；撤销设备立即失能 | [ADR-0005](../adr/0005-envelope-encryption-for-server-relay.md) |
| **Q9** 中转与配额 | 小文件支持离线预上传中转；大文件跨网按需中转（不偷传，等待来源在线边传边下）；Server 默认 TTL 24h、总配额 2 GB、全员签收即清 | §3.5 |
| **Q10** 多文件/文件夹 | 一次复制多个普通文件视为一条 **File Clip**（同时校验单文件与批次总大小）；文件夹及混合选区自动跳过，用户明确发送时走 Direct Send 保留目录结构 | §3.6 |
| **Q11** 粘贴与防覆盖 | 自动写剪贴板默认关闭；开启后用剪贴板序号/时间戳做 **Clipboard Guard**；移除 Windows `CF_HDROP` 附带的纯文本路径；Android 用 `content://` URI + 一级分享/打开/SAF 保存并真机实测微信 | [ADR-0006](../adr/0006-native-file-clipboard-without-text-path-fallback.md) |
| **Q12** 过滤与缓存 | 传输前过滤（隐藏/系统文件、默认敏感扩展名黑名单、目录、来源应用、手动排除）；新默认值 **20 MB / 1 GB / 7 天**；按 `SHA-256` 去重 + 引用计数 + 一致性自检 | §3.6 |
| **Q13** 跨网配对 | 保留局域网免码确认配对，同时新增 **Remote Pairing**（二维码 / 短期配对令牌经 Relay 双向固定公钥与证书指纹） | §3.4 |
| **Q14** 中转通信 | 纯 HTTP/1.1 `/api/v2/relay/*`：自适应轮询或可选 Long-Poll（`?wait=25`）+ 流式二进制分块，零外部依赖且兼容反代 | [ADR-0007](../adr/0007-http11-relay-without-websockets.md) |
| **Q15** 类型+大小策略 | 「按文件类型自动缓存」= 类型白名单 **AND** 大小阈值；未命中自动缓存条件但通过敏感过滤的普通文件自动降级为 **On-demand Mode** | §3.6 |
| **Q16** 发送/状态语义 | 明确区分「发送到跨设备剪贴板（进 File Cache）」与「直传并另存到设备（Direct Send）」；7 状态严格联动可用操作，不可用项禁用/隐藏 | §3.3 / §3.8 |
| **Q17** 兼容降级 | Server 中转默认关闭（opt-in），由 `/api/v1/health` 暴露能力并平滑降级；遇旧 `file-transfer/1` 端严守新安全底线，不恢复自动递归文件夹 | §3.4 / §3.5 |
| **Q18** 交付顺序 | 先输出本审查与设计报告并经确认，再按 M1.0 → M1.1 → M1.2 → M1.3 → M2 分阶段实施 | §6 |

---

## 2. 当前项目全景审查（以实际代码为准）

### 2.1 技术栈、各平台结构与构建/测试体系

| 组件 | 实际目录 | 语言 / 框架 | 构建与依赖现状 | 测试现状 |
| --- | --- | --- | --- | --- |
| **Windows 客户端** | [src/](../../src/) | C# 5 / WinForms（.NET Framework 4.x） | [Build.ps1](../../Build.ps1) 直接调用 `Framework64\v4.0.30319\csc.exe`，**无 `.csproj`、无 NuGet**；**非递归**收集 `src/*.cs` | [tests/Run-WindowsRegressionTests.ps1](../../tests/Run-WindowsRegressionTests.ps1) 编译运行 7 个测试文件（149 项用例，含 `FileTransfer*Tests.cs`） |
| **Android 客户端** | [ClipmanAndroid/](../../ClipmanAndroid/) | Kotlin / Jetpack Compose（`minSdk 26`, `targetSdk 35`, `applicationId = app.clipvault`, `versionName = 3.1.6`） | Gradle Kotlin DSL（[build.gradle.kts](../../ClipmanAndroid/app/build.gradle.kts)），依赖 AndroidX / Biometric / DocumentFile / Coroutines / `kotlinx-serialization-json` | `app/src/test/` 下有 JUnit 单元测试 |
| **macOS 客户端** | [ClipmanMac/](../../ClipmanMac/) | Swift 6 / AppKit（最低 macOS 13.0，未启用 App Sandbox） | SwiftPM + `Scripts/package-release.sh`，**零第三方依赖** | `ClipmanMac/Tests/` 下含 XCTest（含 11 个 `FileTransfer*` 测试与共享向量校验） |
| **Linux 客户端** | [ClipmanLinux/](../../ClipmanLinux/) + [ClipmanLinuxBackend/](../../ClipmanLinuxBackend/) | Python 3 + GTK4（GUI） / Go（后端，stdin/stdout 每行 JSON RPC） | Python 仅标准库 + PyGObject；Go 依赖 `golang.org/x/{net,sys,image}` 与 `tcell` | `ClipmanLinux/test_*.py` 与 `ClipmanLinuxBackend/.../*_test.go`（`v2_vectors_test.go`、`directsend_test.go` 等） |
| **iOS 客户端** | [ClipmanIOS/](../../ClipmanIOS/) | Swift / SwiftUI + Share Extension（iOS 16.0+，App Group） | Xcode 工程，零第三方依赖 | `ClipmanIOS/ClipmanIOSTests/` 下有 21 个 XCTest |
| **Paxclip Server** | [ClipmanServerLinux/clipman_server.py](../../ClipmanServerLinux/clipman_server.py) + Win/Mac 外壳 + Docker | Python 3 标准库（`http.server.ThreadingHTTPServer`、`ssl`、`hashlib`、`hmac`） | 单文件脚本，**零第三方依赖**；Win/Mac 仅托盘启动外壳 | `ClipmanServerLinux/test_*.py` |
| **Paxclip CLI** | [ClipmanCli/](../../ClipmanCli/) | Go（与 `ClipmanLinuxBackend` 共享/分叉部分协议结构） | `go build` | Go 单元测试 |

### 2.2 当前系统架构图

```mermaid
flowchart TD
    subgraph "Desktop Clients (Windows / macOS / Linux)"
        WIN["Windows C# WinForms\n- Local File History\n- file-transfer/1 & 2 (LAN)"]
        MAC["macOS Swift AppKit\n- Local File History\n- file-transfer/1 & 2 (LAN)"]
        LNX["Linux GTK4 + Go Backend\n- Local File History\n- file-transfer/1 UI + v2 Go RPC"]
    end

    subgraph "Mobile Clients (No File Transfer Today)"
        AND["Android Kotlin Compose\n- Text / Links / RichText\n- Single Image ClipData & Share"]
        IOS["iOS SwiftUI + Share Ext\n- Text / Links / RichText\n- Images only (No File Paste)"]
    end

    subgraph "Paxclip Server (clipman_server.py)"
        SRV["HTTP/1.1 + Optional TLS\n- /api/v1/health\n- HEAD/GET/PUT /api/v1/database/{id}\n- /web & /setup/{code}\n(NO File Relay / NO Push)"]
    end

    WIN <-->|"LAN TLS/TCP (mDNS 5353/5399)\nfile-transfer/1 & file-transfer/2"| MAC
    MAC <-->|"LAN TLS/TCP"| LNX
    WIN <-->|"LAN TLS/TCP"| LNX

    WIN <-->|"Adaptive Poll CLIPDB1/2\nText/Links/RichText Only"| SRV
    MAC <-->|"Adaptive Poll CLIPDB1/2"| SRV
    LNX <-->|"Adaptive Poll CLIPDB1/2"| SRV
    AND <-->|"Adaptive Poll CLIPDB1/2"| SRV
    IOS <-->|"Adaptive Poll CLIPDB1/2"| SRV
```

### 2.3 现有剪贴板监听与写入机制

1. **Windows（[ClipmanApplicationContext.cs](../../src/ClipmanApplicationContext.cs)、[ClipboardNotificationState.cs](../../src/ClipboardNotificationState.cs)、[FileTransferClipboardAdapter.cs](../../src/FileTransferClipboardAdapter.cs)）**：
   - 监听：隐藏消息窗口调用 `AddClipboardFormatListener` 接收 `WM_CLIPBOARDUPDATE` 事件驱动捕获；通过 `ClipboardNotificationState` 记录 `GetClipboardSequenceNumber()` 实现自写回环抑制（`Ignore` / `ShouldProcess`）。
   - 文件捕获：`ReadClipboardEventSummary` 读取 `DataFormats.FileDrop`（`CF_HDROP`）数组与 `Preferred DropEffect` 位标志区分 `Copy` / `Move`。
   - 文件写入：`WriteReceivedFilesToClipboard` 调用 `FileTransferClipboardAdapter.BuildCopyDataObject(files)` 并通过 `SetClipboardIgnoringNotification` 写入系统剪贴板。**现存缺陷**：`BuildCopyDataObject` 第 28 行额外执行 `data.SetText(string.Join(Environment.NewLine, files), TextDataFormat.UnicodeText)`，导致部分应用将剪贴板内容识别为纯文本路径而非文件。
2. **Android（[RichTextClipboard.kt](../../ClipmanAndroid/app/src/main/java/me/onj/clipman/RichTextClipboard.kt)、[AndroidImageClipboard.kt](../../ClipmanAndroid/app/src/main/java/me/onj/clipman/AndroidImageClipboard.kt)、[AndroidManifest.xml](../../ClipmanAndroid/app/src/main/AndroidManifest.xml)）**：
   - 监听：无后台监听（Android 10+ 系统策略禁止后台读取剪贴板），仅在 App 前台读取 `ClipboardManager.primaryClip` 或通过 `ACTION_SEND` Intent 接收外部图片/文本。
   - 写入：`AndroidImageClipboard.createNativeClip` 已使用 `FileProvider.getUriForFile` + `ClipData(description, ClipData.Item(..., uri))` 写入单张缓存图片；[update_file_paths.xml](../../ClipmanAndroid/app/src/main/res/xml/update_file_paths.xml) 目前仅暴露 `updates/`、`shared-connections/`、`clipboard-images/`、`shared-images/` 四个 `<cache-path>`。尚无通用文件 `content://` Provider、批量文件 URI 写入及前台服务。
3. **macOS（[ClipboardMonitor.swift](../../ClipmanMac/Sources/Clipman/ClipboardMonitor.swift)）**：
   - 监听：定时器轮询 `NSPasteboard.general.changeCount`（0.6s，ClipMerge 时 0.1s），通过 `filePaths(from:)` 读取文件 URL，并用 `ignoredChangeCount` 抑制自写回环。
   - 写入：`writeInternalFiles(_:includeText:)` 通过 `pasteboard.writeObjects([NSURL])` 写入 Finder 可直接粘贴的文件 URL。
4. **Linux（[clipman.py](../../ClipmanLinux/clipman.py)）**：
   - 监听：`Gdk.Clipboard` `changed` 信号 + 100ms 去抖，通过 `parse_file_clipboard_payload` 解析 `text/uri-list`、`x-special/gnome-copied-files`、`x-special/nautilus-clipboard`（含 `copy`/`cut` 首行），用 `is_companion_file_clipboard_text` 抑制回环。
   - 写入：`_set_file_clipboard(paths, operation)` 构造联合 `Gdk.ContentProvider`。注意 Wayland 下剪贴板内容由进程持有，进程退出后失效。
5. **iOS（[Info.plist](../../ClipmanIOS/ClipmanIOS/Support/Info.plist)、Share Extension）**：
   - 系统不允许后台读取剪贴板，且 `UIPasteboard` 无跨应用通用文件剪贴板对象语义；目前已声明 `LSSupportsOpeningDocumentsInPlace` 与 `.clpconf` 文档类型。

### 2.4 现有文本/图片/富文本跨设备同步与安全机制

- **容器格式（[ClipDatabaseFile.cs](../../src/ClipDatabaseFile.cs)、[ClipDatabaseFile.kt](../../ClipmanAndroid/app/src/main/java/me/onj/clipman/ClipDatabaseFile.kt)）**：
  - 未设密码为 `CLIPDB1` + GZip JSON；
  - 设置历史密码为 `CLIPDB2`：PBKDF2-HMAC-SHA1（150,000 次迭代，16 字节随机盐）派生密钥，AES-256-CBC 加密 + HMAC-SHA256 认证。服务端仅看到不透明密文桶。
- **同步协议与频道（[clipman_server.py](../../ClipmanServerLinux/clipman_server.py)、[sync-rules-spec.md](../../sync-rules-spec.md)）**：
  - 全端通过自适应轮询 `HEAD /api/v1/database/{id}`，变更后 `GET`，三方合并（`SyncConflictResolver` + `DeletedEntries` 墓碑）再携带 `If-Match` / `If-None-Match: *` 执行 `PUT`。
  - Sync Rules 按 `Group`、`SourceMachine` 和内嵌图片分桶，**文档明确声明频道不是权限边界**（共享同一 Token 与密码的设备可访问全部分桶）。
  - TLS 私有 CA 验证在客户端通过证书链 + 根公钥固定完成；公网非 HTTPS 连接被拒绝。

### 2.5 现有文件处理与文件传输流程

当前桌面端同时存在三套与“文件”相关的逻辑，职责与缺陷如下：

| 机制 | 存储 / 传输载体 | 现有行为 | 与新需求的差异 |
| --- | --- | --- | --- |
| **本机文件历史**（Local File History） | `<机器名>-file-history.clipdb`（上限 200 条） | 仅保存本机路径字符串与 `CapturedAt/Source/Operation`，**不同步到其他设备** | 保持本机语义不变；需与跨设备条目严格分离 |
| **`file-transfer/1`（旧自动跟随）** | LAN TLS/TCP（端口动态，mDNS `5353/5399` 发现，帧 1–16） | 复制文件或**文件夹**后，预扫描整树并计算全量 `SHA-256`，自动推至首选设备或全部设备（上限 20 GB/文件、50 GB/任务），进 `FileTransferCache`（5 GB / 24h）后自动写入剪贴板 | 缺乏大小分层策略、不支持按需拉取（`CHUNK_REQUEST` 返回 `pull_unsupported`）、默认递归文件夹、无敏感过滤、无剪贴板防覆盖、无 Server 中转 |
| **`file-transfer/2`（Direct Send）** | LAN TLS/TCP（帧 21–25，[06-direct-send-adr.md](06-direct-send-adr.md)） | 显式选择设备发送 `OFFER`（stat 快照）→ 对端弹窗点「保存」选目录 → 窗口化清单 + 分块 + 滚动摘要直接落盘（不进缓存、不写剪贴板、无字节上限） | **保留原样**，专门服务手动大目录/大文件直接落盘场景 |

### 2.6 设备身份、UI、通知、本地缓存、迁移与测试基线

- **设备身份（[FileTransferIdentity.cs](../../src/FileTransferIdentity.cs)）**：每台设备生成自签 ECDSA P-256 证书，Windows 使用 DPAPI 加密私钥存为 `Identity/identity.bin`，`certificate_pin = hex(SHA-256(DER))`，`device_id = "did:clipman:cert:" + certificate_pin[0..32]`。信任库保存于 `paired-devices.json`。
- **现有 UI 与通知**：主历史窗口（[HistoryForm.cs](../../src/HistoryForm.cs)）含 4 个页签（Text / Links / Rich text / File history）；传输活动与历史日志藏在 [FileTransferPreferencesPage.cs](../../src/FileTransferPreferencesPage.cs) 打开的独立对话框 [FileTransferHistoryForm.cs](../../src/FileTransferHistoryForm.cs) 中；系统托盘使用 `NotifyIcon.ShowBalloonTip` 与 `SoundService`。
- **配置兼容与迁移**：Windows `SettingsStore` 通过 `JavaScriptSerializer` 序列化 JSON，Android 使用 `kotlinx.serialization`（`ignoreUnknownKeys = true`），新增字段均可向后兼容；**不可直接替换现有用户的自定义缓存配额，需通过版本标记仅对新安装或未定制配置应用新默认值（20 MB / 1 GB / 7 天）**。

---

## 3. 目标架构设计：Cross-device File Clipboard

### 3.1 目标逻辑架构图

```mermaid
flowchart LR
    CAP["Clipboard Capture\n(Win CF_HDROP / Android Foreground & Share)"] --> FLT["Sensitive File Filter\n(Pre-transfer: Hidden, Sys, Ext, Dir, App)"]
    FLT --> POL["Transfer Policy Engine\n(Auto-cache <=20MB / On-demand >20MB / Skip Folders)"]
    POL --> RTE["Trusted Device Router\n(paired-devices.json: Default / Allowed / Revoked)"]
    RTE --> TRN["Pluggable Transport"]

    subgraph "Pluggable Transport"
        LAN["LAN Direct TLS/TCP\n(file-transfer/3: Metadata + CHUNK_REQUEST Pull)"]
        RLY["Optional Server Relay\n(/api/v2/relay/* HTTP/1.1 + E2EE Envelope)"]
    end

    LAN --> CACHE["Deduplicated File Cache\n(SHA-256 RefCount + 1GB / 7d + Integrity Check)"]
    RLY --> CACHE
    CACHE --> GUARD["Clipboard Guard\n(SeqNo / Timestamp / Opt-in Auto-update)"]
    GUARD --> ADP["Platform Clipboard & File Adapter\n(Win CF_HDROP only / Android content:// + Share / Open / SAF)"]
    CACHE --> UI["Unified History UI & Accessible Notifications"]
```

### 3.2 核心业务时序图

#### 场景 A：小文件自动缓存（Windows 复制 5 MB PDF → Android 缓存并粘贴/分享）

```mermaid
sequenceDiagram
    participant Win as "Windows (Sender)"
    participant Filter as "Sensitive Filter & Policy"
    participant Net as "LAN TLS or Server Relay"
    participant And as "Android (Receiver)"
    participant App as "Target App (e.g. WeChat)"

    Win->>Filter: Capture CF_HDROP ("report.pdf", 5 MB)
    Filter->>Filter: Check hidden/ext/dir/app -> Pass
    Filter->>Filter: Size <= 20 MB -> Auto-cache Mode, stream SHA-256
    alt Target reachable on LAN
        Win->>Net: LAN TLS HELLO (file-transfer/3) + FILE_CLIP_META + CHUNK_DATA
    else Off-LAN or Target Offline
        Win->>Net: Wrap CEK per Trusted Device -> PUT /api/v2/relay/{id} (Metadata + Encrypted Chunks)
        And->>Net: Adaptive Poll / Long-Poll GET /api/v2/relay/events
    end
    Net->>And: Receive Metadata & Encrypted Chunks (Foreground Service dataSync)
    And->>And: Verify SHA-256, deduplicate into File Cache (state=Cached)
    And->>And: Check Clipboard Guard (opt-in auto-write disabled by default)
    And-->>And: Lightweight Notification: "report.pdf cached and ready"
    And->>App: User taps "Copy as File" (ClipData.newUri) OR "Share" (Intent + content://)
```

#### 场景 B：大文件按需传输（Windows 复制 500 MB 视频 → 元数据先行 → 接收端按需拉取）

```mermaid
sequenceDiagram
    participant Win as "Windows (Sender)"
    participant Relay as "LAN Direct / Server Relay"
    participant And as "Android (Receiver)"

    Win->>Win: Capture ("demo.mp4", 500 MB) -> Size > 20 MB -> On-demand Mode
    Note over Win: No pre-read SHA-256! Stat metadata only (zero UI/disk stall)
    Win->>Relay: Announce FILE_CLIP_META (sha256="", mode="on_demand")
    Relay->>And: Deliver metadata -> History shows "demo.mp4 (500 MB) · Waiting for download"
    Note over And: User browses other apps; later taps "Download" or "Prepare to Paste"
    And->>Relay: Request chunks (CHUNK_REQUEST / POST /api/v2/relay/{id}/pull)
    Win->>Relay: Stream chunks + compute Rolling Digest (source stat re-checked)
    Relay->>And: Stream chunks + verify per-chunk SHA-256 & Rolling Digest
    And->>And: Finalize cache entry, deduplicate if matching existing SHA-256, update state=Cached
```

### 3.3 统一状态机与操作联动

```mermaid
stateDiagram-v2
    [*] --> WaitingTransfer: "Queued (Sender / Offline)"
    [*] --> WaitingDownload: "Metadata Received (On-demand)"
    WaitingTransfer --> Transferring: "Transport Connected"
    WaitingDownload --> Transferring: "User Taps Download / Prepare Paste"
    Transferring --> Cached: "Integrity Verified & Committed"
    Transferring --> Failed: "Network / Source Changed / Hash Mismatch"
    WaitingTransfer --> Failed: "Auth Revoked / Cancelled"
    WaitingDownload --> Expired: "TTL Elapsed"
    Cached --> Cleaned: "User Delete / LRU Quota / Retention Sweep"
    Failed --> Transferring: "User Retries"
```

| UI 展示状态 | 触发条件 | 可用操作（不可用项一律禁用或隐藏） | 屏幕阅读器播报重点 |
| --- | --- | --- | --- |
| **等待传输** | 发送端排队或等待离线设备/中转就绪 | 取消传输、查看详情 | 文件名、目标设备、等待原因 |
| **正在传输** | 分块传输或拉取中（含百分比进度） | 取消传输 | 文件名、已传百分比与方向（辅助技术可轮询读取） |
| **等待下载** | 接收端已收到元数据，尚未拉取实体 | 下载文件、准备粘贴（下载后入剪贴板）、取消/移除 | 文件名、大小、来源设备、「需下载后使用」 |
| **已缓存** | 实体已校验落入 `File Cache` | 复制为系统文件剪贴板、打开文件、分享文件、保存到本地、删除缓存 | 文件名、大小、已缓存、来源设备 |
| **传输失败** | 校验失败、断线超限、权限被撤、源文件已变 | 重试传输/下载、查看失败原因、移除记录 | 失败原因摘要 |
| **已过期** | 超过保留期或中转/源端元数据已失效 | 查看详情、重新向在线来源请求（若可用）、移除记录 | 已过期状态 |
| **已清理** | 缓存实体已被自动配额回收或手动删除 | 查看历史摘要、重新下载（若来源仍在线）、移除记录 | 仅剩元数据，实体已清理 |

### 3.4 协议演进草案：`file-transfer/3` 与跨网配对

1. **局域网协议演进（`file-transfer/3`）**：
   - **完全兼容共存**：`HELLO` / `HELLO_ACK` 协商 `protocol = "file-transfer/3"`，携带能力集 `["metadata-first", "on-demand-pull", "multi-file-clip", "rolling-digest"]`；`file-transfer/2`（Direct Send）帧 21–25 保持一字不改；遇仅支持 `file-transfer/1` 的旧版设备时，仅在非文件夹、未命中敏感过滤的小文件场景兼容（绝不自动传文件夹或大文件）。
   - **新增控制帧（编号从 `26` 起，避开 v1 1–16 与 v2 21–25）**：
     - `26` `FILE_CLIP_META`：携带 `clip_id`、`source_device_id`、`created_unix_ms`、`expires_unix_ms`、`transfer_mode`（`auto_cache` | `on_demand` | `manual`）、`total_files`、`total_bytes`、`files[]`（每项含 `entry_index`、`relative_name`、`extension`、`mime_type`、`size`、`modified_unix_ms`、可选 `sha256`——仅小文件预填，大文件为空串）。**严禁携带本地绝对源路径**。
     - `27` `FILE_CLIP_META_ACK`：接收端返回已接受 / 拒绝原因（如 `receive_disabled`、`device_revoked`、`already_cached` 去重命中提示）。
     - 启用既有帧 `5` `CHUNK_REQUEST`：接收端在 **On-demand Mode** 下发送 `{transfer_id, entry_index, from_chunk, received_bitmap}` 拉取分块；发送端回推 `CHUNK_DATA`（6）并在单文件结束时发带滚动摘要的 `ENTRY_COMPLETE`（8，复用 v2 `sha256` / `size` / `modified_unix` 字段）。
2. **跨网配对（Remote Pairing）**：
   - 生成端创建一次性配对会话并展示二维码 / 短码，包含 `{version: 1, server_hint, device_id, device_name, public_key_spki_b64, cert_pin, pair_token, expires_unix_ms}`。
   - 扫码端通过 HTTPS + Bearer Token 向 Server 提交己方 `{device_id, device_name, public_key_spki_b64, cert_pin, proof}` 到 `POST /api/v2/relay/pairing/{pair_token}`，双方核对指纹确认后各自写入本地 `paired-devices.json`。

### 3.5 可选 Paxclip Server 端到端加密中转 API 草案

1. **能力发现与零破坏隔离**：
   - 现有 `/api/v1/database/*`、`/api/v1/backup*`、`/web`、`/setup/*` **零改动**。
   - `/api/v1/health` 返回 JSON 新增只读字段 `"RelayEnabled": bool`、`"RelayMaxTotalBytes": int`、`"RelayDefaultTtlHours": int`、`"RelayMaxChunkBytes": int`（默认 `4194304`）。
   - Server 配置文件默认 `"RelayEnabled": false`（opt-in），默认 `"RelayMaxTotalBytes": 2 * 1024 * 1024 * 1024`（2 GB），`"RelayDefaultTtlHours": 24`（可配 1–168 小时）。
2. **新增 `/api/v2/relay/*` HTTP/1.1 端点**（复用现有 Bearer Token + TLS 校验）：
   - `POST /api/v2/relay/envelopes`：提交加密 **Relay Envelope**（`transfer_id`、`sender_device_id`、`target_device_ids[]`、`recipients[{device_id, wrapped_cek_b64, ephemeral_pub_b64}]`、`encrypted_meta_b64`、`mode`、`total_bytes`、`ttl_hours`）。服务端仅校验设备 ID 格式与配额，看不到任何文件名与明文内容。
   - `GET /api/v2/relay/events?device_id={id}&since={cursor}&wait={0..25}`：自适应轮询或 Long-Poll（最长阻塞 25 秒），接收新投递信封与发往本机的按需拉取请求（`pull_requested`）。
   - `PUT /api/v2/relay/transfers/{id}/chunks/{entry}/{index}`：流式写入加密分块（AES-256-GCM 或 AES-256-CBC+HMAC-SHA256，带 AAD 绑定 `transfer_id | entry | index`），不使用 Base64。
   - `GET /api/v2/relay/transfers/{id}/chunks/{entry}/{index}`：流式读取加密分块（支持断点续传）。
   - `POST /api/v2/relay/transfers/{id}/pull`：接收端通知跨网发送端「我请求下载此大文件」，Server 投递 `pull_requested` 事件给发送端并协调按需分块上传。
   - `POST /api/v2/relay/transfers/{id}/ack`：目标设备签收（`completed` / `declined` / `cancelled`）。当所有 `target_device_ids` 签收完成或被取消时，Server **立即清理该中转全部加密块与信封**；超时或超配额由后台清理线程按过期优先 + LRU 回收。
3. **端到端信封加密细节（ADR-0005）**：
   - 每个任务生成随机 32 字节 `CEK`；对于每个允许接收的 **Trusted Device**，发送端使用临时 ECDH P-256 私钥与目标设备的固定证书公钥协商共享密钥（HKDF-SHA256 / SHA-256 派生），包裹 `CEK`。
   - 撤销某台设备后，该设备从授权列表移除；后续任何新建任务的信封不再包含其 `wrapped_cek`，使其彻底无法解密新任务元数据与数据块。

### 3.6 文件安全、传输前敏感过滤、缓存去重与一致性自检

1. **传输前敏感文件过滤（发送端拦截，不事后删除）**：
   - 按顺序校验：① **文件夹 / 重解析点 / 符号链接 / 特殊文件**：自动模式整批跳过；② **隐藏或系统属性文件**：默认跳过（Windows `FileAttributes.Hidden | System`，Unix `.` 前缀文件，可配）；③ **来源应用黑名单**：复用现有忽略应用列表；④ **排除目录前缀**：用户配置的敏感目录（如 `.ssh`、工作私密目录）；⑤ **扩展名黑名单**：默认内置 `.key`、`.pem`、`.p12`、`.pfx`、`.kdbx`、`.env`、`.ppk`、`.ovpn`、`.tmp`（支持用户增删）；⑥ **单条手动排除**：用户可在历史或托盘中将特定条目标记为禁止同步。
2. **传输策略判断（模式 A / B / C）**：
   - 策略选项：`关闭自动缓存` | `仅自动缓存小文件`（默认）| `按文件类型自动缓存`（类型分类：文档 / 图片 / 音频 / 视频 / 压缩包 / 代码与配置 + 自定义后缀）。
   - 大小阈值：默认 **20 MB**（单文件且整批总大小均受限，用户可修改）。选择「按文件类型自动缓存」时与大小阈值取 **AND** 交集。未满足自动缓存条件但通过敏感过滤的合法文件，统一进入 **On-demand Mode**（只发元数据）。
   - **Manual Send（模式 C）**：用户可在历史中选择单设备或「全部允许接收的设备」发起传输，仍受 `Trusted Device` 规则与敏感过滤约束。
3. **路径与落盘安全**：
   - 沿用并加强 `FileTransferPathPolicy`：拒绝绝对路径、`..`、保留名、NTFS ADS、符号链接追踪；文件名净化后落入 `File Cache` 的内容寻址/隔离目录；接收文件严格禁止自动执行；分块先写 `.clipvault-part`，整文件滚动摘要与长度校验通过后原子提交；拉取途中若源文件被修改（大小/修改时间变化）或删除，立即中止并报 `source_changed` / `source_missing`。
4. **内容去重、引用计数与一致性自检**：
   - 缓存区分为「元数据条目索引（`file-clips.json`）」与「内容实体池（`blobs/<sha256>` + `blob-index.json`）」：相同 `SHA-256` 的文件仅存一份物理副本，通过 `ref_count` 追踪引用；删除单条历史只减 `ref_count`，归零且无保护锁时才删除物理文件。
   - **默认缓存配额**：新安装默认 **1 GB 上限 / 7 天（168 小时）保留期**。清理器执行 **LRU + 过期清理**时跳过：① 正在传输中的任务；② 正在被当前系统剪贴板引用的路径；③ 永不触碰用户原始文件或用户另存到外部目录的导出文件。
   - 启动时与定时维护周期运行**索引一致性检查**：孤儿实体（无索引引用且超保护期）回收；索引指向缺失实体时将条目标记为 `已清理`，保持界面真实准确。

### 3.7 平台剪贴板适配接口与 Android（含微信）实机验证方案

定义统一的跨平台抽象接口 `IPlatformFileClipboardAdapter`（各端按语言惯例对应命名）：

- `HasClipboardChangedSince(token)` / `CaptureClipboardToken()`：用于 **Clipboard Guard**。
- `WriteFilesToClipboard(paths)`：仅写入原生文件格式，**严禁附带纯文本路径**。
- `ReadCurrentFileSelection()`：捕获复制事件的文件路径列表及 Copy/Cut 语义。
- `CanWriteClipboardInBackground()`：标识平台能力（Windows/macOS 支持；Android 后台受限；iOS 不支持）。

各平台适配要点：

| 平台 | 捕获与后台能力 | 系统剪贴板写入与防覆盖 | 替代 / 兜底入口 |
| --- | --- | --- | --- |
| **Windows** | `WM_CLIPBOARDUPDATE` + `CF_HDROP` + `Preferred DropEffect` | 移除 `SetText`！仅写 `DataFormats.FileDrop` + `Preferred DropEffect (Copy)`；对比 `GetClipboardSequenceNumber()` 做 **Clipboard Guard** | 打开文件、打开所在文件夹、另存为、Direct Send |
| **Android** | 无后台剪贴板监听（系统限制）；接收传输使用 `ForegroundService`（`foregroundServiceType="dataSync"`，传完即停）；支持 `ACTION_SEND` / `ACTION_SEND_MULTIPLE` 分享接入 | 缓存写入 `cacheDir/file-clipboard-cache/`，经专用 `<cache-path>` `FileProvider`（或受控 `ContentProvider`）生成 `content://` URI；**仅用户显式点击「复制为文件剪贴板」或前台允许更新时调用 `ClipData.newUri`**（绝不塞纯文本路径） | **一级入口并列**：① 分享文件（直调 `Intent.ACTION_SEND` / `SEND_MULTIPLE` 给微信等）；② 打开文件（`ACTION_VIEW`）；③ 保存到本地（SAF `ACTION_CREATE_DOCUMENT` / MediaStore） |
| **macOS** | 轮询 `NSPasteboard.changeCount` | `writeObjects([NSURL])`（移除多余文本）；对比 `changeCount` 做 **Clipboard Guard** | 打开、Finder 显示、NSSharingServicePicker |
| **Linux** | `Gdk.Clipboard` `changed` 信号 + 去抖 | `_set_file_clipboard` 联合 `ContentProvider`（进程退出失效提示） | 打开、系统分享/文件管理器 |
| **iOS** | 无后台监听；Share Extension 扩展接收 `public.item` | `UIPasteboard` **不支持通用文件粘贴**（明确标注平台限制） | 收件箱 + 保存到 Files（`UIDocumentPicker`）+ 系统分享（`UIActivityViewController`） |

**Android 微信 PDF 实机验证矩阵（M1.2 必测并填写实测结论）**：

1. 测试链路：`Windows 11 复制 test.pdf (≤20MB 与 >20MB 各一例) → Android 接收并缓存 → 点击「复制为文件剪贴板」写入 ClipData.newUri → 切到微信聊天输入框尝试长按粘贴 → 再尝试通过「分享文件」直接发送给微信好友`。
2. 必须使用**真实 Android 物理机**验证并按厂商系统（如原生 Pixel / MIUI-HyperOS / ColorOS / HarmonyOS-EMUI）记录：① Android 10–15 后台写入剪贴板拦截表现；② 微信输入框是否支持读取 `application/pdf` 的 `content://` `ClipData`；③ 若微信仅支持图片粘贴而忽略文档 URI，记录为平台/目标应用限制，验证「分享文件」直达微信发送 PDF 100% 畅通，**绝不用复制文件路径文本冒充成功**。

### 3.8 UI / UX、隐私设置与无障碍规范

1. **主剪贴板历史融合与明确区分**：
   - Windows [HistoryForm.cs](../../src/HistoryForm.cs) 保留原有 `File history` 页签标注为**本机文件历史（仅本机路径）**，并新增/升级**跨设备文件剪贴板**视图（或清晰分区），直接替换深藏在设置页的只读日志窗口作为主操作入口；Android 在主历史页提供筛选标签（全部 / 文本 / 链接 / 图片 / 跨设备文件）。
   - 每条跨设备文件条目展示：文件类型图标/缩略图、文件名、大小、数量、来源设备、复制时间、缓存状态与传输状态（7 状态徽标+文字，**不依赖颜色作为唯一提示**）。
   - 发送操作入口明确区分：**「发送到跨设备剪贴板…」**（走 File Cache 模式）与**「直传并另存到设备…」**（走 `file-transfer/2` Direct Send，支持文件夹与无体积上限另存）。
2. **跨设备文件剪贴板设置项**：
   - 总开关（默认关闭）；自动缓存策略（关闭 / 仅小文件 / 按类型+大小）；单文件与批次大小上限（默认 20 MB）；缓存最大空间（默认 1 GB）与保留期限（默认 7 天）及立即清理/按来源设备清理；
   - 设备规则管理（默认接收设备、单设备允许接收开关、是否允许发送至全部设备、撤销设备）；
   - 敏感文件过滤（扩展名黑名单、排除目录、忽略应用、排除隐藏/系统文件）；
   - **自动更新系统剪贴板**独立开关（默认关闭，开启即激活 `Clipboard Guard`）；
   - **可选 Server 中转开关**与远程二维码/短码配对入口。
3. **轻量通知与无障碍**：
   - 通知遵循低打扰原则：仅在开始发送、缓存可用、等待按需下载、传输失败、缓存空间不足时发轻量系统通知/托盘提示（Android 使用通知渠道区分进度与结果，支持静音）。
   - 全控件具备 `AccessibleName` / `AccessibleDescription`（Windows 同步覆盖 `ContextHelp` 检查）与 Compose `semantics { contentDescription; stateDescription; liveRegion }`；传输进度变化以结构化状态文本暴露给屏幕阅读器，支持全键盘操作（Tab、快捷键、Enter 激活、上下文菜单）。

---

## 4. 模块复用、扩展与新增清单（最小改动映射）

> **回归红线（严禁破坏）**：`src/ClipDatabaseFile.cs` 与各端 `.clipdb` 容器/PBKDF2/AES-CBC+HMAC 格式、`ClipmanServerLinux/clipman_server.py` 现有 `/api/v1/database/*` 与 `/api/v1/backup*` 路由、`sync-rules-spec.md` 频道逻辑、`file-transfer/2` Direct Send 线缆契约与 `tools/file-transfer-vectors/` 现有向量。

### 4.1 可直接复用的模块

| 模块 / 组件 | 所在文件 | 复用方式 |
| --- | --- | --- |
| **设备身份与证书固定** | `src/FileTransferIdentity.cs`、`FileTransferKeyAgreement.cs`、`FileTransferCertificate.swift`、`identity.go` | 直接复用 ECDSA P-256 身份生成、`device_id` 派生与证书 pin，同时供 LAN TLS 与 Server Relay 信封加密使用 |
| **局域网发现与配对窗口** | `src/FileTransferDns.cs`、`FileTransferDiscovery.cs`、`FileTransferPairingSession.cs` | 复用 mDNS（5353/5399）发现与请求式确认配对 |
| **路径安全与分块流式传输** | `src/FileTransferPathPolicy.cs`、`FileTransferFrames.cs`、`FileTransferHashing.cs`、`FileTransferStreamScanner.cs` | 复用路径遍历/重解析点防护、4 MiB 二进制分帧、Rolling Digest 边传边算校验 |
| **`file-transfer/2` 直传** | `src/FileTransferOffer*.cs`、`FileTransferDirect*.cs`、`FileTransferStreamSpill.cs` | 完整保留，专用于文件夹或超大文件「直传并另存到设备」 |
| **Server TLS / 私有 CA / 鉴权** | `src/ServerStorageClient.cs`、`ClipmanAndroid/.../ServerStorageClient.kt`、`clipman_server.py` | 复用 Bearer Token 鉴权与私有 CA TLS 固定逻辑构建 `/api/v2/relay/*` 客户端 |
| **Android `FileProvider` 与音频/设置底座** | `AndroidImageEntryActions.kt`（`ACTION_SEND`/MediaStore 范式）、`SecureSettings.kt`、`AndroidSoundPlayer.kt` | 复用安全文件导出与系统分享 Intent 构造范式 |

### 4.2 需要扩展的模块

| 模块 | 改动位置 | 最小改动内容 |
| --- | --- | --- |
| **Windows 剪贴板适配器** | [src/FileTransferClipboardAdapter.cs](../../src/FileTransferClipboardAdapter.cs) & [tests/FileTransferTests.cs](../../tests/FileTransferTests.cs#L656) | 移除 `data.SetText` 路径文本回落并更新对应断言；在 `ClipmanApplicationContext.cs` 加入 `Clipboard Guard`（比对 `GetClipboardSequenceNumber`）与默认关闭自动覆盖开关 |
| **Windows 传输服务与策略** | [src/FileTransferService.cs](../../src/FileTransferService.cs)、`FileTransferScanner.cs`、`FileTransferEndpoint.cs`、`FileTransferSession.cs`、`FileTransferReceiverSession.cs` | 接入传输前 `Sensitive File Filter`；文件夹默认跳过；20 MB / 类型分流（`Auto-cache` vs `On-demand`）；实现 `CHUNK_REQUEST` 拉取；接入可选 Relay 传输通道 |
| **Windows 信任库与缓存** | `src/FileTransferIdentity.cs`（`FileTransferTrustStore`）、[src/FileTransferCache.cs](../../src/FileTransferCache.cs) | `paired-devices.json` 扩展每设备接收权限与默认设备字段；`FileTransferCache` 增加 `SHA-256` 实体去重、`ref_count`、新安装默认 1 GB / 7 天与启动一致性校验 |
| **Windows 设置与主历史 UI** | [src/Models.cs](../../src/Models.cs)、`SettingsStore.cs`、[src/FileTransferPreferencesPage.cs](../../src/FileTransferPreferencesPage.cs)、[src/ContextHelp.cs](../../src/ContextHelp.cs)、[src/HistoryForm.cs](../../src/HistoryForm.cs) | 新增设置项（阈值、过滤规则、自动更新剪贴板、Relay 开关、配置版本标记）；主历史界面接入跨设备文件剪贴板分区与 7 状态动态操作 |
| **Paxclip Server** | [ClipmanServerLinux/clipman_server.py](../../ClipmanServerLinux/clipman_server.py) | `/api/v1/health` 暴露 Relay 能力；新增独立 `/api/v2/relay/*` 路由（仅 `RelayEnabled=true` 时激活）、加密信封与二进制分块存储、配额/TTL/签收清理器、跨网配对令牌中继 |
| **Android 清单与路径配置** | [AndroidManifest.xml](../../ClipmanAndroid/app/src/main/AndroidManifest.xml)、[update_file_paths.xml](../../ClipmanAndroid/app/src/main/res/xml/update_file_paths.xml)、`MainActivity.kt` | 新增 `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_DATA_SYNC` + `POST_NOTIFICATIONS`（API 33+）；扩展 `file-clipboard-cache/` 路径；主历史筛选与设置页入口 |

### 4.3 需要新增的模块

| 端 | 建议文件 / 模块 | 职责 |
| --- | --- | --- |
| **共享契约与向量** | `tools/file-transfer-vectors/`（`v3-meta-cases.json`、`filter-cases.json`、`relay-envelope-cases.json`） | 跨 Windows / Android / Server / macOS / Linux 共享测试向量 |
| **Windows（平铺 `src/`）** | `src/FileTransferPolicy.cs`、`src/FileTransferRelayClient.cs`、`src/FileTransferRemotePairing.cs` | 传输前敏感文件过滤与策略判定；`/api/v2/relay/*` + 信封加密客户端；二维码/短码跨网配对 |
| **Android（`me.onj.clipman.filetransfer`）** | `FileTransferIdentity.kt`、`FileTransferTrustStore.kt`、`FileTransferDiscovery.kt`（`NsdManager`）、`FileTransferProtocol.kt`、`FileTransferTlsClient.kt`、`FileTransferCache.kt`、`FileTransferRelayClient.kt`、`FileTransferForegroundService.kt`、`FileClipboardAdapter.kt`、`FileTransferUi.kt` | Android 端完整跨设备文件剪贴板引擎、去重缓存、前台服务、`ClipData.newUri` + 分享/打开/SAF 保存适配与 Compose UI |
| **macOS / Linux / iOS（M2）** | Swift / Go+GTK 对等文件 | 按共享向量补齐策略过滤、按需拉取、`RelayClient`、主历史分区与 iOS 收件箱 |

---

## 5. 潜在技术风险与缓解措施

| 风险 | 严重度 | 具体技术成因与缓解措施 |
| --- | --- | --- |
| **Android 微信等应用拒收 `ClipData.newUri` 粘贴非图片文件** | **高** | Android 第三方 App 对输入框粘贴多仅处理文本或 `image/*`，对 `application/pdf` 等文档可能忽略。**缓解**：绝不用文本路径冒充成功；将「分享文件（直接调起微信）」「打开文件」「保存到本地」做为与粘贴并列的一级按钮，并在 M1.2 用真机完成兼容矩阵实测 |
| **Android 后台限制与 14+ 前台服务配额** | **高** | Android 10+ 禁止后台读剪贴板，Android 14+ 对 `dataSync` 前台服务有运行时长限制且必须常驻通知。**缓解**：仅在活跃传输时启动前台服务、完成后立即 `stopSelf()`；不承诺后台静默监听剪贴板，明确通过主界面与系统分享入口交互 |
| **Windows 既有回归测试断言冲突** | **中** | [FileTransferTests.cs:656](../../tests/FileTransferTests.cs#L656) 当前明确断言 `BuildCopyDataObject` 包含 `DataFormats.UnicodeText`。**缓解**：在 M1.1 修改 `FileTransferClipboardAdapter.cs` 时同步将其改为断言**不含** `UnicodeText`，防止回归误报 |
| **大文件按需拉取途中源文件被修改或删除** | **中** | 模式 B 元数据公告后，用户可能在数分钟后才点击下载，期间源端文件可能被编辑或移走。**缓解**：每次读取分块前对比 `stat`（大小 + 修改时间），不一致立刻中止并向接收端报告 `source_changed` / `source_missing` |
| **缓存去重并发删改导致实体误删** | **中** | 多条历史或剪贴板同时引用同一 `SHA-256` 实体时，清理任务可能并发删除物理文件。**缓解**：`blob-index.json` 维护原子 `ref_count` + 剪贴板活跃路径锁 + 写入后一致性自检 |
| **Windows 非递归构建与多语言遗漏** | **中** | `Build.ps1` 与 `Run-WindowsRegressionTests.ps1` 均非递归扫描 `src/*.cs`，且存在 `LocalizationTests` / `PreferencesHaveContextHelp` 红线。**缓解**：所有新 C# 类继续平铺在 `src/FileTransfer*.cs`，同步更新 `ContextHelp.cs` 与 `locales/zh-CN.json` 并运行 `tools/check-localization.py --strict` |
| **Server 中转被滥用导致磁盘耗尽** | **中** | 公网暴露的 Server 可能遭遇大文件占满磁盘。**缓解**：Server 默认关闭中转（opt-in）、强配额（默认 2 GB）与 TTL（24h）、全员签收即清理、超配额按最旧任务驱逐，且隔离于 `.clipdb` 存储根目录 |
| **跨端信封加密算法互通漂移** | **高** | C# 5（`ECDiffieHellmanCng` + `AesCryptoServiceProvider`）、Kotlin（Android JCA/KeyStore）、Python（`cryptography` 不在标准库内——注意 Python 3 标准库无原生 ECDH/AES-GCM，**但 Server 本身不加解密，仅转发客户端构造的 `wrapped_cek` 与密文块**）。**关键结论**：由于 Server 是零明文盲转，**`clipman_server.py` 无需任何加密库依赖**，只需在 C# / Kotlin / Swift / Go 客户端之间用同一套 `tools/file-transfer-vectors/` 跑通 ECDH P-256 + AES 加密测试向量即可！ |

---

## 6. 推荐最小改动分阶段实施计划

为确保每次提交均可独立编译、测试和验收，建议按以下里程碑顺序推进：

| 阶段 | 目标范围 | 关键交付与验收门禁 |
| --- | --- | --- |
| **M1.0 契约与向量冻结** | `tools/file-transfer-vectors/` + 协议细则补充 | 冻结 `file-transfer/3` 控制帧（26–27）、`Sensitive File Filter` 规则向量、`Relay Envelope` 加解密测试向量（确认 C# 与 Kotlin 对同一 ECDH+AES 向量互通） |
| **M1.1 Windows 最小改动闭环** | `src/FileTransfer*.cs`、`HistoryForm.cs`、`tests/` | ① 移除 `CF_HDROP` `SetText`；② 接入 `Clipboard Guard` 与默认关闭自动覆盖；③ 传输前敏感过滤 + 文件夹默认跳过 + 20 MB / 1 GB / 7 天新默认值；④ `file-transfer/3` 元数据先行与 `CHUNK_REQUEST` 按需拉取；⑤ 缓存 `SHA-256` 去重引用计数；⑥ 主历史分区与 7 状态操作；⑦ `Run-WindowsRegressionTests.ps1` 全绿 |
| **M1.2 Android 核心闭环与真机验证** | `ClipmanAndroid/` | ① `NsdManager` + 证书身份 + 配对；② TLS 直连收发（含 `Auto-cache` 与 `On-demand` 拉取）；③ `ForegroundService(dataSync)` + 去重缓存；④ 受控 `FileProvider` + `ClipData.newUri` + 一级分享/打开/SAF 保存；⑤ 主历史与设置 UI（含无障碍）；⑥ **真机实测 Windows 复制 PDF → Android 缓存 → 微信粘贴/分享并输出实机兼容矩阵报告** |
| **M1.3 Server 可选 E2EE 中转** | `ClipmanServerLinux/clipman_server.py` + Win/Android `RelayClient` | ① `/api/v1/health` 能力字段与 `/api/v2/relay/*`（opt-in、配额、TTL、签收即清）；② 信封加密 + 设备撤销即时阻断测试；③ 跨网二维码/短码配对；④ Windows ↔ Android 跨网与离线场景验收 |
| **M2 全平台对齐** | `ClipmanMac/`、`ClipmanLinuxBackend/` + `ClipmanLinux/`、`ClipmanIOS/` | 按同一共享向量将新策略、按需拉取、Server 中转与主历史交互补齐到 macOS、Linux 与 iOS（收件箱 + Files + 分享） |
