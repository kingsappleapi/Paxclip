# Paxclip 跨设备文件剪贴板 —— 交接提示词（可直接投喂给其他 AI Agent）

> 本文件是**可直接复制给另一个 AI Agent 的任务提示词**。它包含继续开发所需的全部上下文：已完成范围、
> 冻结契约、验证命令、剩余路线图、红线与验收标准。
> 接收方只需读本文件 + 文中点名的仓库文档，即可接手，不需要翻聊天记录。
>
> **2026-12-18 修订说明**：`5146f3b`（仅局域网无服务端架构，见 `docs/adr/0008-local-network-only-serverless-architecture.md`
> 与 `docs/lan-only-migration-plan.md`）已移除全部服务端、Relay 中转（原 M1.3）、`relay_pub` 与 `paxclip-pair://` 远程配对。
> 本文件已同步删除相关描述；`00`、`04`、`05`、`11` 号历史文档中的 Server / Relay 内容仅作历史记录，**不再是当前架构或待办**。

- 仓库根：`E:/workspace/ideaProject/clipman/Clipman`（Windows 开发机，Git Bash + PowerShell）
- 交接版本：Windows 3.1.17、Android 3.1.7（versionCode 35）、Linux 3.1.16
- 交接时测试基线（2026-12-18 在本机复核）：
  - Windows 回归 `tests/Run-WindowsRegressionTests.ps1`：**187 项通过 / 0 失败**（比迁移前的 219 项少，是因为 `5146f3b` 删除了 Relay 与 Server 相关测试；含 10 项 Cut 测试，其中真实回收站往返为可选测试 `PAXCLIP_TEST_REAL_RECYCLE=1`）
- 界面本地化 `python -X utf8 tools/check-localization.py --strict`：退出码 0，`Missing translations: 0`（3,371 条译文）
  - Android 离线内核脚本 `ClipmanAndroid/verify-filetransfer-kernel.ps1`：**46 项通过**（2026-12-18 修复：把内核依赖的 `Localization.kt` / `LocalizationCatalog.kt` 加入离线编译源）
  - Android `:app:testDebugUnitTest`（迁移前记录 244 项通过，迁移后未在本机复跑，需在 Android 构建环境复核）
- 已完成里程碑：M1.0、M1.1、M1.2-b、M1.2-c、M1.2-e、仅局域网无服务端迁移（Phase 1–6）
- 已作废里程碑：~~M1.3 Server 中转~~（随服务端与 Relay 整体移除）

---

## 0. 读之前必须知道的四条硬规矩

1. **先审计，后编码。** 动手前必须读完 §1 点名的仓库文件。不要凭本文件的摘要凭空重写已完成模块。
2. **不许伪造结果。** 跑不过的测试就写「未通过/未验证」，环境缺工具就写「本环境无法执行」。
   禁止把「代码已写」说成「功能已通过」，也禁止把真机未测的场景写成已测。
3. **冻结契约不许擅自改。** §4 列出的帧号、字段名、摘要格式、原因码、密码组合一旦改动，
   必须同时改契约文档 + 生成脚本 + 共享向量 + 三端测试。改不动就说明为什么，别偷偷改一端。
4. **破坏性操作必须先说明。** 改既有数据格式、改默认值、删用户数据，都要先讲清影响再动手。

---

## 1. 项目是什么

Paxclip（衍生自 Clipman）是一个成熟的五端剪贴板管理器，**已具备**文本 / 链接 / 图片 / 历史的跨设备同步。
本次增量开发的目标是：**让多台设备像同一台电脑一样，通过系统原生剪贴板复制粘贴文件与文件夹**。

关键设计前提（已定，不要重新讨论）：

- **纯局域网、无服务端**：跨设备只有两条路径——已配对设备间的局域网 P2P（`file-transfer/1,2,3` + 纯文本直推），以及本机/局域网 SMB/NAS 目录上的 Shared Folder（完整 `.clipdb` 历史同步）。**不做公网 P2P / NAT 穿透 / WebRTC / 云盘中转 / 自建服务端**；所有出站连接、入站监听、发现与手动配对入口都必须过 `LocalNetworkPolicy`（仅 Loopback、Link-Local、RFC 1918、IPv6 ULA、`100.64.0.0/10`）。
- **首版只有 Copy 语义**。Cut 保留系统原行为，**不得**自动删除源文件；将来要做必须带可靠确认与回滚。
- 桌面端核心体验是真正的 `Ctrl+C` / `Ctrl+V`；移动端受系统限制，用「收件箱 + 复制为文件 + 分享 + 另存」。
- 文件数据**只在局域网设备间直连**；不得向未授权设备广播文件内容。
- **不破坏既有数据格式**（`.clipdb`、既有设置文件；旧配置里的 `StorageMode="Server"` 启动时无损降级为 `Local`；旧 `paired-devices.json` 的 `relay_pub` / `PublicKeyB64` 字段读取时忽略）。
- **不引入无必要第三方依赖**（Windows 用 .NET Framework 自带能力；Linux Go 后端尽量标准库；Android 用平台 API）。

权威文档（必读，按顺序）：

| 顺序 | 文件 | 用途 |
| --- | --- | --- |
| 1 | `docs/adr/0008-local-network-only-serverless-architecture.md` | 当前架构总纲：仅局域网、无服务端 |
| 2 | `docs/lan-only-migration-plan.md` | 迁移已删除/改写了什么（先看这里，避免去找已不存在的文件） |
| 3 | `docs/file-transfer/12-file-transfer-3-contract-freeze.md` | **v3 契约冻结**（帧 26/27、meta_digest、12 步校验、pull 会话、过滤顺序） |
| 4 | `docs/file-transfer/01-protocol.md` | v1 协议：发现、身份、配对、TLS、分帧、Manifest、续传、状态机 |
| 5 | `docs/file-transfer/02-design-and-platforms.md` | 模块映射、Windows 接缝、数据布局、各平台状态、安全模型 |
| 6 | `docs/file-transfer/04-test-report.md` | 测试记录、性能数字、已知限制（**M1.3 / 客户端 Relay 章节为已移除功能的历史记录**） |
| 7 | `docs/file-transfer/14-android-device-matrix.md` | 真机兼容矩阵（行 10 仍待实测，行 9 已作废） |
| 8 | `docs/file-transfer/15-handoff-prompt.md`（本文件）+ `GLOSSARY.md` + `docs/adr/0001、0003、0004、0006、0008` | 交接路线图、术语与其余架构决策 |

---

## 2. 技术栈与关键路径

### Windows（主实现，C# / .NET Framework 4.0，WinForms）

- 源码：`src/*.cs`（单文件编译，无 csproj）；53 个 `src/FileTransfer*.cs`
- 编译：`powershell -NoProfile -ExecutionPolicy Bypass -File Build.ps1 -DesktopOnly -OutputPath <path>`
  （用 `%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe`）
- 回归测试：`powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run-WindowsRegressionTests.ps1`
  （测试源在 `tests/*.cs`，**新增测试文件后必须同时改这个脚本的 `$sources` 列表**）
- 版本号：`src/AssemblyInfo.cs`
- 多语言：英文原文即 key，`locales/zh-CN.json` 是唯一翻译源；校验 `python -X utf8 tools/check-localization.py --strict`
- 现状（2026-12-18 已补齐 Cut 对齐）：`FileTransferMeta` 支持 `operation`（`copy`/`cut`，`copy` 不上线），
  `FileTransferCutJournal` 实现帧 28 校验、源文件复核、移入 Windows 回收站、`file-cut-journal.json` 落盘与逆序回滚；
  接收端 `FileTransferPullClient` 在整文件摘要通过且落盘后发帧 28；仅 on-demand 路径支持 Cut，小文件自动路径保持只复制。
  自动化测试见 `tests/FileTransferCutTests.cs`（共享向量、回执拒绝、回滚、端到端 TLS 拉取）。

### Android（Kotlin / Compose / minSdk 26 / targetSdk 35）

- 协议内核（纯 `java.io` + JCA，**不依赖 Android SDK**，因此可离线跑单元测试）：
  `ClipmanAndroid/app/src/main/java/me/onj/clipman/filetransfer/*.kt`
  已存在：`FileTransferJson` / `FileTransferProtocol` / `FileTransferMeta` / `FileTransferFilter` /
  `FileTransferCrypto` / `FileTransferFrames` / `FileTransferManifest` / `FileTransferDns` /
  `FileTransferCache` / `FileTransferTrustStore` / `FileTransferInboxStore` /
  `FileTransferOutboxStore` / `FileTransferClipAnnouncer` / `FileTransferPullServer` /
  `FileTransferLocalNetworkPolicy`
- 平台相关（依赖 Android API）：同目录 `android/` 子包
  已存在：`FileTransferIdentity` / `FileTransferTls` / `FileTransferDiscovery` / `FileTransferListener` /
  `FileTransferPairingServer` / `FileTransferPairingClient` / `FileTransferPuller` / `FileTransferPushReceiver` /
  `FileTransferPushSender` / `FileTransferSender` / `FileTransferStaging` / `FileTransferOutbox` /
  `FileTransferRuntime` / `FileClipboardAdapter` / `FileTransferForegroundService` /
  `FileTransferInboxScreen`（含 `FileTransferInboxActivity`）
- 内核一键验证（无需 SDK）：`powershell -NoProfile -ExecutionPolicy Bypass -File ClipmanAndroid/verify-filetransfer-kernel.ps1`（期望 46 项通过；脚本已把纯 Kotlin 的 `Localization.kt` / `LocalizationCatalog.kt` 纳入离线编译）
- 完整构建（本机已具备环境）：
  ```bash
  export JAVA_HOME="E:/Program Files/Java/jdk-17"
  cd ClipmanAndroid
  "C:/Users/king/.gradle/wrapper/dists/gradle-8.10.2-bin/a04bxjujx95o3nb99gddekhwo/gradle-8.10.2/bin/gradle.bat" \
      :app:testDebugUnitTest :app:assembleRelease --no-daemon --console=plain
  ```
  - Android SDK 在 **仓库外** 的 `E:/android-sdk`（`platforms;android-35`、`build-tools;35.0.0`、`platform-tools`）
  - `ClipmanAndroid/local.properties` 已被 `.gitignore` 忽略，里面写 `sdk.dir=E:/android-sdk`
  - **必须 JDK 17**（`Package-Android.ps1` 会校验版本为 17）
  - APK 产物路径 `ClipmanAndroid/app/build/outputs/apk/release/app-release.apk`；发布副本放 `dist/android/`
- adb：`E:/android-sdk/platform-tools/adb.exe`

### macOS（Swift Package + AppKit，主目标 `PaxclipCore` / `Paxclip`）

- 源码：`ClipmanMac/Sources/ClipmanCore/FileTransfer*.swift`、`ClipmanMac/Sources/Clipman/FileTransfer*.swift`
- 现状（2026-12-17 已接入 v3）：在 v1 推送 + v2 直传之外，已实现 v3 公告（`FileTransferMeta`/`FileTransferFilter`）、按需拉取（`FileTransferPullServerSession`/`FileTransferPullClientSession`/`FileTransferPullTarget`）、内容寻址缓存（`FileTransferBlobIndex`）、公告台账（`FileTransferClipStore`）、七状态跨设备文件列表（`FileTransferClipsWindowController`）及递归/受保护路径清理；`swift test --package-path ClipmanMac` 通过（含 v3 共享向量与两服务回环端到端）。Cut 语义（v3）已在 Core/Service 实现：`operation:"cut"`、帧 28 回执、回收站事务与 `file-cut-journal.json` 回滚。

### Linux（Python GTK GUI `ClipmanLinux/clipman.py` + Go 后端 `ClipmanLinuxBackend/`）

- 后端：`internal/filetransfer/*.go`（v1 + v2 引擎、发现、配对、TLS、`local_network.go`）；RPC 桥在 `cmd/clipman-gui-backend/filetransfer_rpc.go`
- 后端测试：`cd ClipmanLinuxBackend && go test -count=1 ./...`（本机 Go 1.23，`go.mod` 要求更高版本时不要改 `go.mod`，按 §6 第 5 条处理）
- 现状（2026-12-18 已补齐 v2 直传 GUI 接线）：GUI 已接线 `filetransfer_configure / status / devices / pair / pair_request / pair_decision / send / send_text / send_direct / offer_decision / activities / cancel / clear_history / clear_cache / prefer / forget / history / pending_parts / clear_pending / auto_copy / auto_text / clipboard_ready / begin_pairing / end_pairing`。
  - 收到 v2 报价（事件 `offer_request`）弹出「Paxclip Direct Send」对话框：Decline 为默认焦点，`Save…` / `Save & Open Folder` 经 `Gtk.FileDialog.select_folder` 选目录后回 `filetransfer_offer_decision`；60 秒倒计时到期自动以 `offer_timeout` 拒绝；选择「保存并打开文件夹」时在活动进入 `COMPLETED` 后由 GUI 打开落点目录。
  - 直传入口：文件历史菜单「Send directly to a device」、设备窗口「Send Files Directly...」（发给选中已配对设备）；文件选择后先取 `filetransfer_status` 再弹「Paxclip Send Files」目标选择器（仅列已配对设备，首选设备预选）→ `filetransfer_send_direct`。
  - 活动窗口新增「Recent transfers」历史列表（`filetransfer_history`，每秒随活动刷新）与「Clean up unfinished parts」按钮（`filetransfer_pending_parts` → 确认 → `filetransfer_clear_pending`）。
  - **仍未接线/未实现**：Linux v3 运行时（公告、按需拉取、七状态跨设备文件列表；`v3_vectors_test.go` 只校验共享向量）。

### iOS（SwiftUI `ClipmanIOS/`）

- 现状（2026-12-17 接收侧初版）：在 Local / Shared Folder 文本历史同步与 Share Extension 之外，新增 `ClipmanIOS/ClipmanIOS/Services/FileTransfer/`（v3 共享核心、身份/TLS/Bonjour、收件箱台账、按需拉取客户端、v1 自动缓存推送接收）与 `FileTransferCrossDeviceView`（收件箱七状态、Download/Retry、Save to Files、Share、Open、Remove、配对码与配对请求确认）。可收 v3 公告/拉取（并在 Cut 时发帧 28 回执）与 v1 推送；不伪装 `UIPasteboard` 文件粘贴。iOS 模拟器构建与 `FileTransferCrossDeviceTests` 通过（含 v3 共享向量与拉取回环）。仍未做：iOS 作为发送端、mDNS 主动查询（仅 Bonjour 广播）、完整真机验收。

### 共享测试向量（跨端唯一基准）

- 目录 `tools/file-transfer-vectors/`
- 生成：`powershell -File tools/file-transfer-vectors/gen-v3-vectors.ps1`（**连续两次运行输出必须字节一致**）
- v1：`manifest-basic.json`、`path-cases.json`；v2：`offer-cases.json`、`stream-manifest-cases.json`（生成脚本 `gen-v2-vectors.ps1`）
- v3：`v3-meta-cases.json`、`filter-cases.json`、`pair-proof-cases.json`
- **禁止手改这些 JSON**。改动只能来自生成脚本。原 `relay-envelope-cases.json` / `relay-chunk-cases.json` 已随 Relay 移除。

---

## 3. 已完成（不要重做，只能增强）

### 仅局域网无服务端迁移（Phase 1–6）—— 完成
- 已硬删除 `ClipmanServer*`、`ClipmanCli`、相关 workflow、`13-relay-contract.md`、Sync Rules / 网站取标题 / `.clpconf` 导入等（详见 `docs/lan-only-migration-plan.md`）。
- 全部客户端新增或强化 `LocalNetworkPolicy`（出站连接、入站握手、发现、TrustStore、手动配对全链路拒绝公网地址与非私网 DNS 解析）。
- 客户端更新器统一指向 `kingscodesforyou/Paxclip`，自动检查默认关闭。
- 旧配置降级：`StorageMode="Server"` → `Local` 且保留/迁移本地历史；旧 `paired-devices.json` 的 `relay_pub` 字段被忽略。
- **尚未在原生环境补跑**：macOS/iOS Swift 编译与 XCTest、Linux GTK 窗口级测试、`.NET SDK` 下 `Clipman.Tests.csproj`。

### M1.0 契约冻结 —— 完成
帧 26 `FILE_CLIP_META` / 27 `FILE_CLIP_META_ACK`、v3 下帧 5 的 JSON 载荷、`meta_digest` 行格式、
12 步校验顺序与原因码、`pull` 会话时序、过滤判定顺序，全部写入 `12-file-transfer-3-contract-freeze.md`。三端向量校验：C# `tests/FileTransferV3VectorTests.cs`、Go `ClipmanLinuxBackend/internal/filetransfer/v3_vectors_test.go`、Kotlin `FileTransferContractTest.kt`。
HKDF 用 **RFC 5869** 公开用例锚定，共享密钥用独立 P-256 实现复核（不接受自证）。

### M1.1 Windows 引擎与界面 —— 完成
- `CF_HDROP` **不附带纯文本路径**（曾导致部分应用粘出路径而非文件）
- 交付策略显式化：自动写剪贴板默认关闭；开启时用剪贴板序列号做 **Clipboard Guard**，传输期间用户复制了别的东西就不覆盖
- 传输前过滤（目录/链接/隐藏/系统/排除目录/忽略应用/密钥类扩展名）→ 20 MB 阈值分流 `auto_cache` / `on_demand`
- 默认值 **1 GB / 7 天 / 20 MB**，旧设置文件只在「仍是旧默认值」时迁移一次（用户自选配额不动）
- v3 元数据先行 + 按需拉取（`FileTransferClipAnnouncer` / `FileTransferPullServer` / `FileTransferPullClient` / `FileTransferPullTarget`）
- 缓存按 SHA-256 内容寻址 + 硬链接去重 + 引用计数 + 孤儿回收（`FileTransferBlobIndex`）
- 「跨设备文件」列表 7 状态 + 每状态允许操作（`FileTransferClipStates` / `FileTransferClipCenterForm`）
- v2 直传（类 feiq）：`FileTransferOffer*`、`FileTransferDirectSendSession`、流式清单、直写落盘

### M1.2 Android —— 完成（真机矩阵仍有未测行）
- 协议内核：严格 JSON、帧常量、v3 `meta_digest` 与 12 步校验、敏感过滤与大小策略、P-256/HKDF/AES-CBC+HMAC 分块、SHA-256 缓存、信任库、七状态收件箱台账、公告台账与 `pull` 服务端
- 平台层：AndroidKeyStore 身份、固定 pin 的 TLS 监听与客户端、`NsdManager` + UDP 发现、免码配对服务端/客户端、v1 推送收发、v3 公告收发、按需拉取客户端、`dataSync` 前台服务、FileProvider、多选暂存、Compose 收件箱
- M1.2-e：Android 简中本地化（`Localization.t` / `Localization.format` + 生成的 `LocalizationCatalog.kt`）

### 已作废：M1.3 Server 中转（原有实现已删除，不要恢复）
原 `/api/v2/relay/*`、Relay 信封/分块、远程配对令牌、`relay_pub`、`FileTransferRelay*`、`ClipmanServerLinux` 测试全部随 `5146f3b` 移除；
`04-test-report.md` 中 M1.3 章节和 `14-android-device-matrix.md` 行 9 仅作历史记录。按 ADR 0008，跨设备只走局域网 P2P 或 Shared Folder。

---

## 4. 冻结契约速查（实现时必须严格对齐）

> 字段级权威定义以 `docs/file-transfer/12-file-transfer-3-contract-freeze.md` 与 `01-protocol.md` 为准；本表只做速查。

### 4.1 分帧
`uint32 大端长度（含类型字节）` + `1 字节类型` + 载荷。控制帧是 UTF-8 JSON，只有 `CHUNK_DATA` 是二进制。
控制帧上限 1 MiB，帧上限 `4 MiB + 64 KiB`。

| 帧 | 号 | 用途 |
| --- | --- | --- |
| `HELLO` | 1 | 问候（`protocol`/`mode`/`device_id`/`device_name`/`eph`/`listen_port`/`caps`） |
| `HELLO_ACK` | 2 | 应答（`ok`/`reason`/`message`/`mode`/`eph`/`device_id`/`device_name`） |
| `MANIFEST` | 3 | v1 推送清单 |
| `MANIFEST_RESULT` | 4 | 接收方的分块请求位图 |
| `CHUNK_REQUEST` | 5 | **v3 下载荷是 JSON**（`entry_index`/`offset`/`length`） |
| `CHUNK_DATA` | 6 | 二进制分块 |
| `CHUNK_RESULT` | 7 | 逐块确认 |
| `ENTRY_COMPLETE` | 8 | 条目完成 |
| `TASK_STATE_UPDATE` | 9 | 状态推送 |
| `CANCEL` | 10 | 取消 |
| `ERROR` | 11 | 错误（`reason`/`message`） |
| `PING` / `PONG` | 12 / 13 | 保活 |
| `PAIR_PROOF` | 14 | 配对证明 |
| `PAIR_RESULT` | 15 | 配对结果（`ok`/`reason`/`message`/`device_id`/`device_name`） |
| `PAIR_ACCEPTED` | 16 | 配对请求已被对方批准（`pair_request` 流程） |
| `OFFER` … `MANIFEST_END` | 21–25 | v2 直传（**Android 不需要实现**） |
| `FILE_CLIP_META` | 26 | v3 元数据公告 |
| `FILE_CLIP_META_ACK` | 27 | 公告应答（`accepted`/`clip_id`/`already_cached`/`reason`） |

### 4.2 HELLO 的 `mode` 取值
`transfer`（v1 推送）、`pair`（持码配对，客户端发起）、`pair_request`（免码配对请求）、
`clip_meta`（v3 公告）、`pull`（v3 按需拉取）。

### 4.3 `v=` 兼容红线
mDNS TXT 的 `v=` **必须保持 `file-transfer/1`**——旧客户端遇到不认识的 `v` 会忽略整台设备。
v3 信息由新增键承载：`v3=1`、`pin=<64 位小写证书 pin>`、`cap=<逗号分隔能力>`。
解析侧同时接受 `v=file-transfer/3`。TXT 不再包含 `relay_pub`。

### 4.4 配对证明（`FileTransferIdentity.DeriveProof`，必须逐字节一致）
```
key  = SHA256( sharedSecret || UTF8("clipman-pair/1") )
bind = "clipman-pair/1|" + role + "|" + code + "|" + clientPin + "|" + serverPin
proof = Base64( HMAC-SHA256(key, UTF8(bind)) )
```
- `role` ∈ {`client`,`server`}；**免码流程（`pair_request`）里 `code` 传空字符串**
- `sharedSecret` = ECDH P-256 的 X 坐标（32 字节原始值，**不是**再哈希）
- 公钥线上格式：SEC1 非压缩点 `0x04 || X(32) || Y(32)`，Base64

### 4.5 `meta_digest` 行格式
```
line_i = <entry_index> US relative_name US extension US mime_type US size US modified_unix_ms US sha256
US = U+001F，行间 U+000A，摘要 = SHA-256 小写十六进制
```
`relative_name` 一律用 `/` 分隔；`sha256` 未知时写**空字符串**（不是 null）。

### 4.6 M1.2-b / M1.2-c 关键实现约定（已完成，不要重做）

- 手机监听：TLS 1.2/1.3、动态端口、pin 不在信任库时只有 `mode=pair_request` 可继续，其余回 `HELLO_ACK{ok:false,reason:"pair_required"}` 且不读后续帧；并发上限 2；读写超时 30 s；配对决策窗口 45 s；仅第 8 步 `PAIR_RESULT{ok:true}` 发完才写信任库。
- 手机接收：v3 公告先落盘再回 ACK；v1 推送逐块校验 + 整文件 SHA-256 复核后才 rename；不得自动执行、不得自动打开、不得覆盖已存在文件。
- 手机发送：SAF 多选先暂存到 `files/file-transfer/outbox/<clip_id>/`；`auto_cache` 走 v1 推送，`on_demand` 走公告 + 对端拉取；`pull` 的门槛是配对而非接收开关；早期拒绝同时发 `ERROR` 与 `TASK_STATE_UPDATE`。
- 缓存与台账：SHA-256 内容寻址 + 引用计数 + 配额/到期回收；七状态 `WAITING_DOWNLOAD` / `WAITING_TRANSFER` / `TRANSFERRING` / `CACHED` / `FAILED` / `EXPIRED` / `CLEANED`（以代码常量为准）。

---

## 5. 剩余路线图（按依赖顺序）

| 里程碑 | 内容 | 前置 | 状态 |
| --- | --- | --- | --- |
| **M1.2-d** | 真机矩阵收尾：行 10（手机多选发送、>20 MB 公告 + 桌面拉取、`Offered by this phone` 区状态与撤回）与行 1–3 的微信内人工确认；按 `14-android-device-matrix.md` 逐格实测并裁决口径 | M1.2-c | 待做（建议最先做） |
| ~~M2-a Linux v2 GUI 接线~~ | ~~GTK 接线 v2 直传动作~~ | 无 | **已完成（2026-12-18）**：`offer_request` 报价对话框与决策、直传设备选择器、`filetransfer_history` 历史列表、`filetransfer_pending_parts/clear_pending` 清理入口、`filetransfer_status` 刷新；仅用 `py_compile` + GTK 桩行为测试验证，**尚未在 Linux 原生 GTK 环境实机验证** |
| **M2-b macOS / Linux v3** | 公告 + 按需拉取 + 七状态跨设备文件列表：对齐帧 26/27、`meta_digest`、`pull` 会话与原因码；Go 与 Swift 都要新增实际运行时（不能只过向量），Linux 侧还需补对应 GTK 界面 | v3 契约 | macOS 部分已完成（2026-12-17）；Linux/Go 仍待做 |
| **M1.4 iOS** | 受系统限制，只做「收件箱 + 保存到 Files + 分享扩展」；`UIPasteboard` 无文件语义，**不要假装能复制文件**；网络层同样走 `LocalNetworkPolicy` | v3 契约 | 接收侧初版已完成（2026-12-17，模拟器构建与单测通过，真机待验） |
| **收口项** | 手机 `pull` 严格授权名单（当前只校验已配对）；独立「供应开关」（当前必须开接收才持有监听端点）；Android 应用内阈值/过滤设置项 | M1.2-c | 待做 |
| **M3** | Cut 语义（需可靠确认与回滚设计）；文件夹跨端一致性；虚拟文件（`CFSTR_FILEDESCRIPTORW` / 延迟渲染）；功耗与性能收敛 | M1.2/M2 完成 | v3 Cut 已在 macOS/iOS Swift 实现（ADR-0009 + 帧 28 + 回收站日志回滚）；Windows C# 已于 2026-12-18 对齐（`FileTransferCutJournal.cs` + 187 项回归通过）；Go/Kotlin 对齐待做 |
| **原生环境验证** | 跨主机两台真机局域网传输与防火墙/Wi-Fi 切换；资源管理器人工 `Ctrl+V` 落盘；macOS Swift/XCTest、Linux PyGObject/GTK、`.NET SDK` 测试在对应环境补跑 | 对应平台代码完成 | 待做 |

---

## 6. 已知坑（会浪费你半天时间的那种）

1. **Windows mDNS 监听 5399，不是 5353。** 有意让开 5353 避免与系统 mDNS 抢端口丢包；
   每 30 秒同时向 5353 与 5399 广播。手机查询打到 5353，**Windows 不应答**，所以手机要等下一次
   广播（最多 30 秒）才会列出电脑。**反复点「Search again」无效**，这是设计取舍不是 bug。
2. **`v=` 不能改成 3。** 旧客户端会整台设备忽略。
3. **`CF_HDROP` 不要再加纯文本路径**。加了会让部分应用粘出路径字符串，看起来像"传输失败"。
4. **`relay_pub` 已废弃。** 信任库文件中出现该字段只应被忽略，不得再写入或用于任何流程；新配对不再交换它。
5. **Go 环境**：本机 Go 1.23，而 `ClipmanLinuxBackend/go.mod` 可能要求更高版本且无网络取工具链。Go 向量测试可在只含所需源文件 + 测试的临时模块里跑，**`go.mod` 不要改**。
6. **Android 编译必须 JDK 17**，`sdk.dir` 写 `E:/android-sdk`，不要提交 `local.properties`。
7. **Android 的 `FileTransfer*` 内核类不能用 Android API**（否则离线内核编译会失败，需要 Context / Keystore / NsdManager 的放 `android/` 子包）。但内核类目前会 import `me.onj.clipman.Localization`——它同样是纯 Kotlin，离线编译清单必须一并收录（见第 11 条）。
8. **运行时会在当前目录生成 `%SystemDrive%` 空目录**（Windows 兼容性缓存 `cversions.2.db`），打包前要清掉，否则会被打进 zip。
9. **新增测试文件要同步改 `tests/Run-WindowsRegressionTests.ps1` 的 `$sources` 列表**，否则测试根本不会被编译。
10. **旧配置兼容**：`StorageMode="Server"` 必须自动降级为 `Local` 并保留本地历史；磁盘上遗留的 `clipman-channel-*.clipdb` / `clipman-sync-rules.clipdb` 保持原样不删不改。
11. **内核层依赖 `Localization`（离线脚本已修，勿回退）**：`FileTransferClipAnnouncer.kt`、`FileTransferLocalNetworkPolicy.kt`、`FileTransferManifest.kt`、`FileTransferMeta.kt`、`FileTransferPullServer.kt` 都 import `me.onj.clipman.Localization`。`ClipmanAndroid/verify-filetransfer-kernel.ps1` 已把同目录的 `Localization.kt` 与生成的 `LocalizationCatalog.kt` 加入离线编译源；新增内核文件或新增 `me.onj.clipman.*` 依赖时，必须同步把该依赖（且只能是纯 Kotlin）加进脚本，否则离线内核校验会编译失败。修改 `locales/zh-CN.json` 后记得重新生成 `LocalizationCatalog.kt`，再跑一次脚本。

---

## 7. 工作方式（与用户协作的既有约定）

- **逐阶段推进、逐阶段确认**；每个阶段结束给出「做了什么 / 怎么验证的 / 还差什么」三段式汇报。
- 关键取舍不确定时**先问**，不要替用户决定产品行为（例如默认值、状态文案、是否自动写剪贴板）。
- 能用自动化验证就不要让用户手测；**必须手测的**要给出明确步骤与预期现象。
- 报告里区分三种状态：**自动化已验证** / **已实现但未验证** / **未实现**。禁止混写。
- 中文汇报，术语用 `GLOSSARY.md` 的口径。

---

## 8. 开工前自检清单

```bash
cd E:/workspace/ideaProject/clipman/Clipman

# 1. Windows 回归基线（2026-12-18：187 PASS / 0 FAIL）
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run-WindowsRegressionTests.ps1

# 2. 多语言基线（期望 0 缺失）
python -X utf8 tools/check-localization.py --strict

# 3. 向量可复现性（期望 git status 无改动）
powershell -File tools/file-transfer-vectors/gen-v3-vectors.ps1
git status --short tools/file-transfer-vectors

# 4. Android 离线内核（期望 46 项通过 / 0 失败）
powershell -NoProfile -ExecutionPolicy Bypass -File ClipmanAndroid/verify-filetransfer-kernel.ps1

# 5. Linux 后端（如本机 Go 版本满足 go.mod）
cd ClipmanLinuxBackend && go test -count=1 ./...
```

任一项与上述基线不符 → **先报告差异**，不要带着不一致的基线往下写。
（已移除的 `ClipmanServerLinux`、`test_clipman_relay.py`、Relay 向量测试不再属于自检范围。）

---

**任务一句话总结**：按表格顺序推进 Android 真机矩阵行 10、Linux v2 直传接线、macOS/Linux v3、iOS 收件箱，以及 Cut / 文件夹 / 授权名单等收口项，全部在「纯局域网、无服务端」前提下用自动化测试 + 真机记录如实交付。