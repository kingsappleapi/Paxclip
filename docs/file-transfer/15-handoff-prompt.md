# Paxclip 跨设备文件剪贴板 —— 交接提示词（可直接投喂给其他 AI Agent）

> 本文件是**可直接复制给另一个 AI Agent 的任务提示词**。它包含继续开发所需的全部上下文：已完成范围、
> 冻结契约、验证命令、下一步任务的详细规格、红线与验收标准。
> 接收方只需读本文件 + 文中点名的仓库文档，即可接手，不需要翻聊天记录。

- 仓库根：`E:/workspace/ideaProject/clipman/Clipman`（Windows 开发机，Git Bash + PowerShell）
- 交接版本：Windows 3.1.17、Android 3.1.7（versionCode 35）
- 交接时测试基线：Windows 回归 **219 项通过 / 0 失败**；Paxclip Server **85 项通过**（含中转 26 项）；
  Android file-transfer 内核 **46 项通过**；Android `:app:testDebugUnitTest` **244 项通过**；
  跨进程互通（C# ↔ Kotlin，`tests/Run-CrossPlatformInteropTests.ps1`）**10 项通过**；
  `tools/check-localization.py --strict` **0 缺失**
- 已完成里程碑：M1.0、M1.1、**M1.2-b**（手机侧配对 + TLS 监听 + 收发）、**M1.2-c**（手机 → 桌面发送 + 手机作 `pull` 服务端）、M1.2-e（Android 中文本地化）、M1.3（Server 中转）

---

## 0. 读之前必须知道的四条硬规矩

1. **先审计，后编码。** 动手前必须读完 §2 里点名的仓库文件。不要凭本文件的摘要凭空重写已完成模块。
2. **不许伪造结果。** 跑不过的测试就写「未通过/未验证」，环境缺工具就写「本环境无法执行」。
   禁止把「代码已写」说成「功能已通过」，也禁止把真机未测的场景写成已测。
3. **冻结契约不许擅自改。** §4 列出的帧号、字段名、摘要格式、原因码、密码组合一旦改动，
   必须同时改契约文档 + 生成脚本 + 共享向量 + 三端测试。改不动就说明为什么，别偷偷改一端。
4. **破坏性操作必须先说明。** 改既有数据格式、改默认值、删用户数据、改服务器既有接口，都要先讲清影响再动手。

---

## 1. 项目是什么

Paxclip（衍生自 Clipman）是一个成熟的五端剪贴板管理器，**已具备**文本 / 链接 / 图片 / 历史的跨设备同步。
本次增量开发的目标是：**让多台设备像同一台电脑一样，通过系统原生剪贴板复制粘贴文件与文件夹**。

关键设计前提（已定，不要重新讨论）：

- **仅局域网**直连为主；跨网只走自建 Paxclip Server 中转，**不做公网 P2P / NAT 穿透 / WebRTC / 云端文件存储**。
- **首版只有 Copy 语义**。Cut 保留系统原行为，**不得**自动删除源文件；将来要做必须带可靠确认与回滚。
- 桌面端核心体验是真正的 `Ctrl+C` / `Ctrl+V`；移动端受系统限制，用「收件箱 + 复制为文件 + 分享 + 另存」。
- 文件数据**优先设备间直连**；不得把局域网文件内容上传公网；不得向未授权设备广播文件内容。
- **不破坏既有数据格式**（`.clipdb`、`sync-rules`、服务器历史同步接口）。
- **不引入无必要第三方依赖**（Windows 用 .NET Framework 自带能力；服务端只用 Python 标准库；Android 用平台 API）。

权威文档（必读，按顺序）：

| 顺序 | 文件 | 用途 |
| --- | --- | --- |
| 1 | `docs/file-transfer/11-cross-device-file-clipboard-audit-and-design.md` | 项目审查与最小改动设计总纲（五端现状、冲突分析、架构、M1 计划） |
| 2 | `docs/file-transfer/12-file-transfer-3-contract-freeze.md` | **v3 契约冻结**（帧 26/27、meta_digest、12 步校验、pull 会话、过滤顺序） |
| 3 | `docs/file-transfer/13-relay-contract.md` | Server 中转端点、配额、信封密码组合 |
| 4 | `docs/file-transfer/01-protocol.md` | v1 协议：发现、身份、配对、TLS、分帧、Manifest、续传、状态机 |
| 5 | `docs/file-transfer/02-design-and-platforms.md` | 模块映射、Windows 接缝、数据布局、各平台状态、安全模型 |
| 6 | `docs/file-transfer/04-test-report.md` | 测试记录、性能数字、已知限制（**看最后一节 M1.2/M1.3**） |
| 7 | `docs/file-transfer/14-android-device-matrix.md` | 真机兼容矩阵模板（**当前每格都是「待实测」**） |
| 8 | `GLOSSARY.md`、`docs/adr/0001–0007` | 术语与核心架构决策 |

---

## 2. 技术栈与关键路径

### Windows（主实现，C# / .NET Framework 4.0，WinForms）

- 源码：`src/*.cs`（单文件编译，无 csproj）；59 个 `src/FileTransfer*.cs`
- 编译：`powershell -NoProfile -ExecutionPolicy Bypass -File Build.ps1 -DesktopOnly -OutputPath <path>`
  （用 `%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe`）
- 回归测试：`powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run-WindowsRegressionTests.ps1`
  （测试源在 `tests/*.cs`，**新增测试文件后必须同时改这个脚本的 `$sources` 列表**）
- 版本号：`src/AssemblyInfo.cs`
- 多语言：英文原文即 key，`locales/zh-CN.json` 是唯一翻译源；校验 `python -X utf8 tools/check-localization.py --strict`

### Android（Kotlin / Compose / minSdk 26 / targetSdk 35）

- 协议内核（纯 `java.io` + JCA，**不依赖 Android SDK**，因此可离线跑单元测试）：
  `ClipmanAndroid/app/src/main/java/me/onj/clipman/filetransfer/*.kt`
  已存在：`FileTransferJson` / `FileTransferProtocol` / `FileTransferMeta` / `FileTransferFilter` /
  `FileTransferCrypto` / `FileTransferEnvelope` / `FileTransferCache` / `FileTransferTrustStore` /
  `FileTransferInboxStore`
- 平台相关（依赖 Android API）：同目录 `android/` 子包
  已存在：`FileTransferIdentity` / `FileTransferTls` / `FileTransferDiscovery` / `FileTransferPuller` /
  `FileClipboardAdapter` / `FileTransferForegroundService` / `FileTransferInboxScreen`（含 `FileTransferInboxActivity`）
- 内核一键验证（无需 SDK）：`powershell -NoProfile -ExecutionPolicy Bypass -File ClipmanAndroid/verify-filetransfer-kernel.ps1`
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

### Paxclip Server（Python 3，仅标准库）

- `ClipmanServerLinux/clipman_server.py`（单文件，无第三方依赖）
- 中转端点 `/api/v2/relay/*`；测试 `ClipmanServerLinux/test_clipman_relay.py`
- 运行：`cd ClipmanServerLinux && python -m unittest -q test_clipman_server test_clipman_relay test_clipman_web`

### 共享测试向量（跨端唯一基准）

- 目录 `tools/file-transfer-vectors/`
- 生成：`powershell -File tools/file-transfer-vectors/gen-v3-vectors.ps1`（**连续两次运行输出必须字节一致**）
- v1：`manifest-basic.json`、`path-cases.json`；v2：`offer-cases.json`、`stream-manifest-cases.json`
- v3：`v3-meta-cases.json`、`filter-cases.json`、`relay-envelope-cases.json`、`relay-chunk-cases.json`
- **禁止手改这些 JSON**。改动只能来自生成脚本。

---

## 3. 已完成（不要重做，只能增强）

### M1.0 契约冻结 —— 完成
帧 26 `FILE_CLIP_META` / 27 `FILE_CLIP_META_ACK`、v3 下帧 5 的 JSON 载荷、`meta_digest` 行格式、
12 步校验顺序与原因码、`pull` 会话时序、Relay 信封密码组合、过滤判定顺序，全部写入
`12-file-transfer-3-contract-freeze.md`。三端向量校验：C# `tests/FileTransferV3VectorTests.cs`、
Go `ClipmanLinuxBackend/internal/filetransfer/v3_vectors_test.go`、Kotlin `FileTransferContractTest.kt`。
HKDF 用 **RFC 5869** 公开用例锚定，共享密钥用独立 P-256 实现复核（不接受自证）。

### M1.1 Windows 引擎与界面 —— 完成
- `CF_HDROP` **不再附带纯文本路径**（曾导致部分应用粘出路径而非文件）
- 交付策略显式化：自动写剪贴板默认关闭；开启时用剪贴板序列号做 **Clipboard Guard**，传输期间用户复制了别的东西就不覆盖
- 传输前过滤（目录/链接/隐藏/系统/排除目录/忽略应用/密钥类扩展名）→ 20 MB 阈值分流 `auto_cache` / `on_demand`
- 默认值 **1 GB / 7 天 / 20 MB**，旧设置文件只在「仍是旧默认值」时迁移一次（用户自选配额不动）
- v3 元数据先行 + 按需拉取（`FileTransferClipAnnouncer` / `FileTransferPullServer` / `FileTransferPullClient` / `FileTransferPullTarget`）
- 缓存按 SHA-256 内容寻址 + 硬链接去重 + 引用计数 + 孤儿回收（`FileTransferBlobIndex`）
- 「跨设备文件」列表 7 状态 + 每状态允许操作（`FileTransferClipStates` / `FileTransferClipCenterForm`）

### M1.3 Server 中转 —— 完成
- 服务端默认关闭、与既有接口零冲突：`/api/v1/health` 只追加字段；新增 `/api/v2/relay/*`
  （信封提交含幂等与 409、长轮询事件、分块 PUT/GET、pull、ack、取消、记录查询、跨网配对令牌）
- 超配额 507、超块大小 413、过期清理 → 超限按到期驱逐；存储隔离 `<data>/Relay/`；**服务器全程零解密**
- Windows 侧：`FileTransferRelayClient`、`FileTransferRelayEnvelope`、`FileTransferRelayIdentity`、
  `FileTransferRemotePairing`（`paxclip-pair://` 文本 + ECDSA 签名证明）、`FileTransferServiceRelay`
- 取舍：PFX 导入的 ECDSA 私钥无法导出标量（`ExportParameters(true)` 与 CNG blob 都抛异常），
  中转密钥改为**独立 P-256 密钥**（DPAPI 保护）+ 配对握手交换 `relay_pub`

### M1.2 Android —— **部分完成**

| 已具备 | 文件 |
| --- | --- |
| 严格 JSON（拒重复键/尾随内容/深嵌套/超大整数） | `FileTransferJson.kt` |
| 协议常量、帧号、能力名、原因码 | `FileTransferProtocol.kt` |
| `FILE_CLIP_META` 解析 + `meta_digest` + 12 步校验 | `FileTransferMeta.kt` |
| 敏感过滤与大小策略（与 `filter-cases.json` 一致） | `FileTransferFilter.kt` |
| P-256 / HKDF / AES-CBC+HMAC / 分块 AAD 密封 | `FileTransferCrypto.kt`、`FileTransferEnvelope.kt` |
| SHA-256 内容寻址缓存 + 引用计数 + 配额清理 | `FileTransferCache.kt` |
| 信任库（配对设备 + relay 公钥 + 撤销） | `FileTransferTrustStore.kt` |
| 七状态收件箱台账（持久化） | `FileTransferInboxStore.kt` |
| 拉取客户端（HELLO(pull)→CHUNK_REQUEST→CHUNK_DATA→整文件摘要确认） | `android/FileTransferPuller.kt` |
| 设备身份（AndroidKeyStore，自签 P-256，pin = 证书 SHA-256） | `android/FileTransferIdentity.kt` |
| TLS（固定 pin，不用 CA） | `android/FileTransferTls.kt` |
| `NsdManager` 发现（串行解析队列、MulticastLock、pin 比对原因文案） | `android/FileTransferDiscovery.kt` |
| `dataSync` 前台服务、FileProvider、`ClipData.newUri`、分享/打开/SAF 另存 | `android/FileTransferForegroundService.kt`、`FileClipboardAdapter.kt` |
| 七状态 Compose 收件箱 + 「Devices on this Wi-Fi」+「Cross-device files」入口 + 桌面快捷方式 | `android/FileTransferInboxScreen.kt`、`MainActivity.kt`、`AndroidManifest.xml`、`res/xml/shortcuts.xml` |

**当前缺口（这就是下一步任务）**：手机**没有 TLS 监听端点，也没有配对流程**，因此：
- 手机信任库永远是空的 → 收件箱里的设备都显示 `Not paired with this phone.`
- Windows 无法把公告推给手机（`FileTransferClipAnnouncer` 连不上）
- 手机也**不对外广播**自己（没有端点可被连，广播会让桌面连空）
- 所以「手机 ↔ 桌面」端到端一次都没跑通；微信 PDF 真机矩阵仍是「待实测」

---

## 4. 冻结契约速查（实现时必须严格对齐）

### 4.1 分帧
`uint32 大端长度（含类型字节）` + `1 字节类型` + 载荷。控制帧是 UTF-8 JSON，只有 `CHUNK_DATA` 是二进制。
控制帧上限 1 MiB，帧上限 `4 MiB + 64 KiB`。

| 帧 | 号 | 用途 |
| --- | --- | --- |
| `HELLO` | 1 | 问候（`protocol`/`mode`/`device_id`/`device_name`/`eph`/`listen_port`/`caps`/`relay_pub`） |
| `HELLO_ACK` | 2 | 应答（`ok`/`reason`/`message`/`mode`/`eph`/`device_id`/`device_name`/`relay_pub`） |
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
解析侧同时接受 `v=file-transfer/3`。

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

---

## 5. M1.2-b「手机侧配对 + TLS 监听 + 接收推送」（已完成，不要重做）

### 5.1 为什么必须先做这个
现在手机能打开界面、能发现电脑，但**什么都收不到**。做完这一块，才第一次实现端到端：
电脑复制文件 → 手机收到 → 手机分享给微信。

### 5.2 交付物（按依赖顺序）

**(1) TLS 监听端点** —— 新文件 `android/FileTransferListener.kt`
- `SSLServerSocket`，`SSLContext` 用 `FileTransferIdentity` 的 KeyStore 私钥，协议 `TLSv1.2 + TLSv1.3`
- 端口：动态（`0`），启动后把真实端口记下来（供 `NsdManager` SRV 与 `listen_port` 使用）
- 握手阶段读对端证书 → 计算 pin：
  - pin 在信任库 → 正常分发
  - pin 不在信任库 → **只有** `mode=pair_request` 才允许继续（这是唯一信任引导入口），其余一律在握手后立刻用 `HELLO_ACK{ok:false,reason:"pair_required"}` 拒绝，**且不读任何后续帧**
- 按 `HELLO.mode` 分发：`pair_request`→(2)、`clip_meta`→(3)、`transfer`→(4)、`pull`→拒绝（手机暂不当发送方）
- 并发上限 2；超时与桌面一致：连接/读写 30 s（`FileTransferSession.DefaultTimeoutMilliseconds`），配对决策窗口 45 s（`FileTransferPairingSession.DecisionSeconds`）

**(2) 免码配对服务端** —— 新文件 `android/FileTransferPairingServer.kt`
严格按 `src/FileTransferPairingSession.cs` 的服务端分支（约 460–580 行）实现，顺序不可变：
1. 读 `HELLO{mode:"pair_request", device_id, device_name, eph, listen_port}`
2. 校验 `device_id == DeviceIdFor(peerPin)`（不等 → `device_mismatch`）
3. 生成临时 P-256 密钥，发 `HELLO_ACK{protocol:"file-transfer/1", mode:"pair_request", ok:true, state:"prompting", device_id, device_name, eph, relay_pub}`
4. 在 UI 线程弹确认框（设备名 + pin 指纹前 8 组 + 有效期倒计时），**用户明确批准**才继续
5. 拒绝 → `PAIR_RESULT{ok:false,reason:"pairing_declined"}`；批准 → 发 `PAIR_ACCEPTED{}`
6. 收 `PAIR_PROOF{proof}`，用 `DeriveProof("client","",peerPin,ownPin,shared)` 校验（不等 → `pairing_proof_mismatch` 并 `PAIR_RESULT{ok:false}`）
7. 回 `PAIR_PROOF{proof:DeriveProof("server","",peerPin,ownPin,shared)}`
8. 发 `PAIR_RESULT{ok:true, device_id, device_name}`
9. **只有走到第 8 步之后**才写信任库（pin、deviceId、name、peer address、`listen_port`、`relay_pub`）；中途失败一律不落盘
- 同一时刻只允许一个配对窗口（与桌面 `BeginPairing` 一致），按 `DecisionSeconds` = 45 s 倒计时，超时自动关闭并回 `pairing_declined`

**(3) v3 公告接收** —— 扩展监听分发
1. 读 `HELLO{mode:"clip_meta", ...}` → 已配对则回 `HELLO_ACK{ok:true}`
2. 读帧 26 → `FileTransferClipMeta.fromJson` → 走**已有**的 12 步校验（`FileTransferMeta.kt`）
3. 通过 → 写 `FileTransferInboxStore`（状态 `WAITING_DOWNLOAD`），回帧 27
   `{protocol:"file-transfer/3", clip_id, accepted:true, already_cached:false}`
4. 校验失败 → 回 `{accepted:false, reason, message}`（**原因码必须与 C# 完全一致**）
5. **先落盘再回 ACK**（与 Windows `HandleV3` 顺序一致），避免 ACK 成功但记录丢失

**(4) v1 推送接收（关键，别跳过）** —— 新文件 `android/FileTransferPushReceiver.kt`
> **为什么必须有**：Windows 对小文件（≤ 20 MB 的 `auto_cache` 分支）走的是 **v1 推送**（`mode="transfer"`），
> 不是公告。不做这一块，用户复制的普通 PDF 会**永远收不到**，产品承诺的「自动传输、不用手动点」就落空。
- 顺序：读 `HELLO{transfer}` → `HELLO_ACK` → 读 `MANIFEST`（帧 3，v1 清单：`entries[]` 含 `relative_path`/`type`/`size`/`sha256`/`modified_time`）
- 用现有 `FileTransferCache` 分配 part 文件；回 `MANIFEST_RESULT`（已有分块的位图，续传）
- 循环：发 `CHUNK_REQUEST{entry_index, offset, length}` → 收 `CHUNK_DATA` → 逐块校验 `sha256` → 回 `CHUNK_RESULT`
- 每个条目完成 → `ENTRY_COMPLETE`；全部完成 → **整文件 SHA-256 复核**后才 rename 到真实文件名
- 状态映射：`WAITING_TRANSFER` → `TRANSFERRING` → `CACHED`（台账里这三个常量已存在）
- 路径安全一律走已有校验（`..`、绝对路径、保留名、与非 ASCII 无关的 `\\` 一律拒绝）
- **接收到的文件不得自动执行、不得自动打开、不得覆盖已存在文件**

**(5) 生命周期与发现**
- `FileTransferForegroundService`：用户开启「接收」时启动监听；通知常驻显示设备名与端口，含停止按钮
- `FileTransferDiscovery`：**现在有端点了，必须 `registerService` 对外广播**，TXT 用 §4.3 的键
  （`v=file-transfer/1`、`id`、`name`、`v3=1`、`pin`、`cap=metadata_first,on_demand_pull,...`），
  `NsdServiceInfo.port` = 监听端口
- 收件箱顶部显示「Receiving on port N」/「Not receiving」，并给一个显式开关

**(6) 桌面端配合（只在必要时改）**
- `FileTransferService.TargetDevices()`：若对端通告了 v3 能力但**没有** v1 推送能力，
  对其一律改用公告路径（即使文件很小）。**需要新增一个明确的能力名**（例如 `pull_only`），
  由手机在 `cap=` 中声明；不要靠「版本号猜能力」。
- 改这个要同步：`FileTransferProtocol.CapabilitiesV3()`、`gen-v3-vectors.ps1` 若涉及、`01-protocol.md` §1.1、Windows 测试

### 5.3 当时明确不做（M1.2-b 范围外；M1.2-c 已补上前两条）
- 手机 → 桌面的发送（手机剪贴板/分享入口做发送方）→ **M1.2-c 已完成**
- 手机作为 `pull` 服务端（手机暂时不当发送方）→ **M1.2-c 已完成**
- Relay 路径的手机侧接入 → 仍未做
- Cut 语义、文件夹跨端 → 仍未做
- 微信真机矩阵（需要真机，见 §7）→ 仍未做

### 5.4 验收标准（Definition of Done）

必须能证明以下每一条，缺一条都不算完成：

1. `ClipmanAndroid/verify-filetransfer-kernel.ps1` 全绿，且**新增**配对证明向量的校验
   （建议把 `DeriveProof` 的固定向量加进 `gen-v3-vectors.ps1`，输出 `pair-proof-cases.json`，三端都校验）
2. `gradle :app:testDebugUnitTest` 全绿；新增测试至少覆盖：pin 不在信任库时非 `pair_request` 被拒、
   配对中途失败不落盘、`clip_meta` 校验失败回正确原因码、v1 推送的分块校验失败不落位
3. `gradle :app:assembleRelease` 成功，`aapt2 dump badging` 与 `apksigner verify` 结果写进报告
4. Windows 回归 215 项不退化（若加了能力名，数字会变，需如实更新 `04-test-report.md`）
5. `check-localization.py --strict` 仍为 0 缺失（Android 文案目前只有英文，属已记录限制，不要顺手改语言包机制）
6. 在 `04-test-report.md` 追加一节「M1.2-b 测试记录」，**逐条写清哪些是自动化验证、哪些必须在真机做**
7. 真机实测结果写进 `14-android-device-matrix.md`：能测的填结论，测不了的留「待实测」并注明原因

---

## 6. 之后的路线图（按依赖顺序，供规划用）

| 里程碑 | 内容 | 前置 | 状态 |
| --- | --- | --- | --- |
| **M1.2-c** | 手机 → 桌面发送：手机侧多选 → 按大小策略推送或公告；手机成为 `pull` 服务端 | M1.2-b | **已完成**（见 §5.5） |
| **M1.2-d** | 微信 / 厂商 ROM 真机矩阵：按 `14-android-device-matrix.md` 逐格实测并裁决口径 | M1.2-b |
| **M1.2-e** | Android 界面接入语言包（`05-localization.md` 记录了做法与约束） | 无 |
| **M1.4** | iOS：受系统限制，只做「收件箱 + 保存到 Files + 分享扩展」；`UIPasteboard` 无文件语义，**不要假装能复制文件** | v3 契约（已有） |
| **M2** | macOS / Linux 接入 v3（公告 + 拉取）：两者 v1/v2 已完成，缺 v3；Linux GTK 侧 v2 直传对话框尚未接线 | v3 契约 |
| **M3** | Cut 语义（需可靠确认与回滚设计）、文件夹跨端一致性、功耗与性能收敛 | M1.2/M2 完成 |

### 5.5 M1.2-c 已完成的部分（不要重做）

手机现在是发送端，并且是 `pull` 服务端。新增模块（均在 `ClipmanAndroid/app/src/main/java/me/onj/clipman/filetransfer/`）：

| 文件 | 职责 |
| --- | --- |
| `FileTransferOutboxStore.kt` | 公告台账：`clip_id` → meta + 逐条源路径 + 状态（`WAITING_DOWNLOAD`/`TRANSFERRING`/`SERVED`/`FAILED`/`EXPIRED`/`CLEANED`），到期与暂存回收（`sweep`） |
| `FileTransferClipAnnouncer.kt` | 由文件构建 `FILE_CLIP_META`（小文件才计算摘要）并投递帧 26，等帧 27 |
| `FileTransferPullServer.kt` | `pull` 服务端：按请求段读源文件、每块 SHA-256、`ENTRY_COMPLETE` 复核整文件摘要、原因码与 `src/FileTransferPullServer.cs` 逐字一致 |
| `android/FileTransferStaging.kt` | SAF 多选 → 拷入 `files/file-transfer/outbox/<clip_id>/` |
| `android/FileTransferOutbox.kt` | 进程内唯一台账实例 |
| `android/FileTransferSender.kt` | 暂存 → 策略判定 → 推送或公告 → 失败回收 |

已验证的取舍（改动前先读 `04-test-report.md` §M1.2-c）：

- 暂存而非直读 `content://`：`pull` 可能几分钟后才发生，SAF 授权可能已失效。
- `pull` 的门槛是**配对**，不是接收开关（与 Windows `FileTransferEndpoint.HandleV3` 一致）。
- 早期拒绝同时发 `ERROR` 与 `TASK_STATE_UPDATE`（`clip_unknown`/`clip_expired`/`clip_unreadable`/`mode_not_supported`），否则对端只能看到 `sender_disconnected`。
- 多文件走一个 `file-transfer/1` 清单（`FileTransferPushSender.sendFiles`），桌面收到一个条目而不是多条。
- 仍未做：手机侧 Relay、App 内阈值/过滤设置项、`pull` 严格授权名单、真机发送侧回归（多选、>20 MB 公告 + 桌面拉取）。

已记录但未做的事项（不要当作已完成）：
- Windows↔Windows 两台真机的局域网传输、防火墙、Wi-Fi 切换
- 资源管理器人工 `Ctrl+V` 落盘
- 跨设备文件列表按钮点击后的窗口级行为
- `pull` 的严格授权名单（目前只校验「对方已配对」，靠 128 位随机 `clip_id` 的不可猜性兜底）

---

## 7. 已知坑（会浪费你半天时间的那种）

1. **Windows mDNS 监听 5399，不是 5353。** 有意让开 5353 避免与系统 mDNS 抢端口丢包；
   但每 30 秒同时向 5353 与 5399 广播。手机查询打到 5353，**Windows 不应答**，所以手机要等下一次
   广播（最多 30 秒）才会列出电脑。**反复点「Search again」无效**，这是设计取舍不是 bug。
2. **`v=` 不能改成 3。** 旧客户端会整台设备忽略。
3. **PFX 私钥不可导出。** `ExportParameters(true)` 与 `CngKey.Import(ECPR)` 都会抛异常，
   所以中转密钥是独立 P-256 密钥。别试图从证书里取标量。
4. **`CF_HDROP` 不要再加纯文本路径**。加了会让部分应用粘出路径字符串，看起来像"传输失败"。
5. **Go 环境**：本机 Go 1.23，`go.mod` 要求 1.25 且无网络取工具链。Go 向量测试需在只含
   `protocol.go` + 测试的临时模块里跑，`go.mod` 不要改。
6. **Android 编译必须 JDK 17**，`sdk.dir` 写 `E:/android-sdk`，不要提交 `local.properties`。
7. **`SyncRulesTest` 的线上字段是 `Clipman`**（不是 `Paxclip`），`sync-rules-spec.md` §4 为准。
8. **运行时会在当前目录生成 `%SystemDrive%` 空目录**（Windows 兼容性缓存 `cversions.2.db`），
   打包前要清掉，否则会被打进 zip。
9. **新增测试文件要同步改 `tests/Run-WindowsRegressionTests.ps1` 的 `$sources` 列表**，否则测试根本不会被编译。
10. **Android 的 `FileTransfer*` 内核类不能用 Android API**（否则 `verify-filetransfer-kernel.ps1` 离线编译会失败）。
    需要 Context / Keystore / NsdManager 的东西一律放 `android/` 子包。

---

## 8. 工作方式（与用户协作的既有约定）

- **逐阶段推进、逐阶段确认**；每个阶段结束给出「做了什么 / 怎么验证的 / 还差什么」三段式汇报。
- 关键取舍不确定时**先问**，不要替用户决定产品行为（例如默认值、状态文案、是否自动写剪贴板）。
- 能用自动化验证就不要让用户手测；**必须手测的**要给出明确步骤与预期现象。
- 报告里区分三种状态：**自动化已验证** / **已实现但未验证** / **未实现**。禁止混写。
- 中文汇报，术语用 `GLOSSARY.md` 的口径。

---

## 9. 开工前自检清单

```bash
cd E:/workspace/ideaProject/clipman/Clipman

# 1. Windows 回归基线
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run-WindowsRegressionTests.ps1   # 期望 215 PASS / 0 FAIL

# 2. 服务端基线
cd ClipmanServerLinux && python -m unittest -q test_clipman_server test_clipman_relay test_clipman_web  # 期望 85 项 OK
cd ..

# 3. Android 内核基线（不需要 SDK）
powershell -NoProfile -ExecutionPolicy Bypass -File ClipmanAndroid/verify-filetransfer-kernel.ps1  # 期望 19 项 OK

# 4. 向量可复现性
powershell -File tools/file-transfer-vectors/gen-v3-vectors.ps1
git status --short tools/file-transfer-vectors   # 期望无改动

# 5. 多语言基线
python -X utf8 tools/check-localization.py --strict   # 期望 0 缺失
```

五项都过 → 环境正常，可以开工。任一项不符 → **先报告差异**，不要带着不一致的基线往下写。

---

**任务一句话总结**：在 Android 上补齐 TLS 监听端点、免码配对服务端、v3 公告接收、v1 推送接收，
让「电脑复制文件 → 手机收到 → 手机分享/粘贴」这条链路第一次真正跑通，并用自动化测试 + 真机记录如实交付。

内容由AI生成

---
AIGC:
  Label: "1"
  ContentProducer: 001191340100MA8QP9WJ5400000
  ProduceID: 88d2731c-9e0b-41fd-aae9-6bfd515ba7d9:405bbdc4-9c90-4a23-b42e-22a236504561
  ReservedCode1: ""
  ContentPropagator: 001191340100MA8QP9WJ5400000
  PropagateID: 88d2731c-9e0b-41fd-aae9-6bfd515ba7d9:405bbdc4-9c90-4a23-b42e-22a236504561
  ReservedCode2: ""
---
