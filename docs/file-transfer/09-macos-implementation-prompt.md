# macOS 侧实现任务书：`file-transfer/2` 直传（Swift / ClipmanMac）

> 用法：把本文整段交给 macOS 端的 Coding Agent，它就是该 Agent 的唯一任务书。
> 前提：该 Agent 能读本仓库、能跑 `swift test`，但**看不到** Windows 侧的对话、决策与实现进度。
> 语言约定：任务书用中文；代码注释、提交信息用英文（沿用仓库现状）。
> 文中的行号是 2026-12-14 基线（tag `contract-v2-freeze`）的定位线索，实现改动后按符号名检索，不要依赖行号。

---

## 1. 一句话任务

在本仓库 `ClipmanMac/`（Swift Package：`ClipmanCore` 库 + `Paxclip` 可执行目标，macOS 13+，Swift 6.0）实现 `file-transfer/2` 直传的 **macOS 一侧**：报价 → 用户点保存 → 窗口化清单 → 逐文件流式发送 → 目标目录直写 + 续传；未配对设备走"本次会话授权"。

`file-transfer/1` 的既有行为**不得退化**。

---

## 2. 基线与分支

- 基线：tag `contract-v2-freeze`（已推送 origin）。
- 第一步：

```bash
git fetch --tags
git switch -c feature/direct-send-mac contract-v2-freeze
```

- 不要动 `main`，不要动 `contract/file-transfer-v2`，不要在 tag 上直接提交。
- 只写 `ClipmanMac/`（`Sources/`、`Tests/`，必要时 `Scripts/` 构建脚本不要改）。
- **禁止**修改 `docs/file-transfer/` 与 `tools/file-transfer-vectors/` 下任何文件——它们是跨端共享面，只有 contract 分支 owner 可改。

---

## 3. 必读（按此顺序，读完再动手）

1. `docs/file-transfer/06-direct-send-adr.md`
   - §3 线缆契约（唯一实现依据）；§3.3 的**报价校验顺序**；§3.5 的 `manifest-digest/2` 算法；§3.7 状态机增量；§3.8 限额表。
   - §4 的"必须新增的回归断言"共 11 条，验收要逐条对上。
2. `docs/file-transfer/08-contract-freeze.md`
   - §2 冻结项（任何一端不得单方面修改）；§4 `reason` 表（**`reason` 才是契约，`message` 只影响界面**）；§7 四条容易写错的运行时约定。
3. `docs/file-transfer/07-glossary.md`
   - 报价、窗口、窗口 ACK、本次授权、滚动摘要、续传回读前缀等术语。**不许自造同义词**，代码命名与文档术语对齐。
4. `docs/file-transfer/01-protocol.md`
   - v1 基线：分帧、44 字节块头、清单、路径策略。语义不得改，只在 v2 路径上新增。
5. 代码现状（macOS 侧，先通读再改）：
   - `ClipmanMac/Sources/ClipmanCore/FileTransferTransferSession.swift`（`FileTransferSenderSession` / `FileTransferReceiverSession`，v1 发送/接收状态机）
   - `ClipmanMac/Sources/ClipmanCore/FileTransferReceiver.swift`（v1 缓存落盘、part、改名）
   - `ClipmanMac/Sources/ClipmanCore/FileTransferScanner.swift`（v1 全量预哈希扫描）
   - `ClipmanMac/Sources/ClipmanCore/FileTransferManifest.swift`（v1 清单与摘要）
   - `ClipmanMac/Sources/Clipman/FileTransferService.swift`（服务入口、信任库、配对、接收入站）
   - `ClipmanMac/Sources/Clipman/FileTransferTransport.swift`（TLS + pin 校验）
   - `ClipmanMac/Tests/ClipmanCoreTests/FileTransferProtocolTests.swift`（四份共享向量的加载方式）

---

## 4. 现状地图（macOS ↔ 契约条目）

| 契约条目（ADR §4，Windows 视角） | macOS 现状 | v2 要做什么 |
| --- | --- | --- |
| `FileTransferProtocol.cs` 帧 16–20、`ProtocolIdV2`、TXT `cap=offer` | `ClipmanCore/FileTransferProtocol.swift`（只有 v1 常量，`protocolID = "file-transfer/1"`）；`FileTransferFrames.swift`（帧号表） | 新增 v2 协议号、模式、能力串、上限常量；帧号见 §5.1 冲突 |
| `FileTransferStates.cs` `OFFERED`/`DECLINED` + delivery 维度 | `ClipmanCore/FileTransferStates.swift`（`isTerminal` 只看状态，`COMPLETED → CLIPBOARD_READY` 硬接） | 加两个状态 + `delivery` 维度终态判定 |
| `FileTransferOffer.cs` 报价模型/JSON/校验顺序 | 无 | 新增 `ClipmanCore/FileTransferOffer.swift` |
| `FileTransferStreamScanner.cs` stat-only + 窗口化 + 滚动摘要 | `FileTransferScanner.swift` 是全量哈希 + 一次性整表 | 新增 `ClipmanCore/FileTransferStreamScanner.swift` |
| `FileTransferDirectWriter.cs` 直写 + part + 续传 + 磁盘三段 | `FileTransferReceiver.swift` 只写缓存目录、有自己的 part 与磁盘检查 | 新增 `ClipmanCore/FileTransferDirectWriter.swift` |
| `FileTransferOfferQueue.cs` / `FileTransferSessionGrant.cs` | 无 | 新增（放 `ClipmanCore`，不依赖 AppKit） |
| `FileTransferSession.cs` v2 发送会话 | `FileTransferTransferSession.swift` 的 `FileTransferSenderSession` 只有 v1 分支 | 加 v2 会话（报价/窗口/发送），v1 不动 |
| `FileTransferEndpoint.cs` 接受 v2、`PeerAllowed` 三分支、`device_id` pin 绑定 | `FileTransferService.swift` 的入站/信任判定；`FileTransferTransport.swift` 的 `pinnedPeer`；`FileTransferCertificate.deviceID(forPin:)` 已有 | 加 v2 入站分支、三分支、ADR-011 绑定校验 |
| `FileTransferOfferForm.cs` 三按钮弹窗 | 无（现有 `FileTransferPairRequestForm` 只是二选一） | 新增 `Clipman/Sources/Clipman/FileTransferOfferDialog.swift` |
| `locales/zh-CN.json` 文案 | macOS 无本地化文件，UI 文案是硬编码英文 | 沿用英文硬编码风格；**含义**必须与 Windows 中文文案对应（三按钮、默认拒绝、pin 前 8 位、"名称由对方自报"、压缩/分批两条绕路） |
| `Models.cs` / `SettingsStore.cs` 两个设置项 | `Sources/Clipman/ClipmanSettings.swift`（`Codable`，`fileTransfer*` 字段） | 新增 `fileTransferAllowUnpairedOffers`、`fileTransferUnpairedHintShown`，缺字段时默认 `false` |
| `FileTransferPreferencesPage.cs` 开关 | `Sources/Clipman/PreferencesWindowController.swift` | 文件传输页加复选框 + 说明文案 |
| `FileTransferDiscovery.cs` / `FileTransferDns.cs` TXT | `Sources/Clipman/FileTransferDiscovery.swift:456`（TXT 三键 `v`/`id`/`name`）；`:324` 过滤 `texts["v"] != protocolID` | 广播加 `cap=offer`；发现侧接受 v1/v2（见 §5.4） |
| `tests/` 加载四份向量 | `ClipmanCoreTests/FileTransferProtocolTests.swift:9-22` 已用 `#filePath` 定位 `tools/file-transfer-vectors/` | 照同一方式加载新增两份 JSON |

---

## 5. 开工前的四个已知问题（必须先报告，不得自行裁决）
**已裁决（2026-12-14，契约 owner，ADR-013）**：帧号用 21–25（16–20 归 v1 配对帧，不复用）；窗口 ≤1 MiB（沿用控制帧上限，条目仍 ≤512）；分片后缀统一 `.clipvault-part`。下文 §5.1–§5.3 是当时的分析，**结论以上一条为准**；`feature/direct-send-mac` 已按 21–25 实现，不需要改帧号。

> 这四条都是"文档/向量"与"仓库现状"不一致，属共享面问题。**不许改向量迁就实现，也不许自己拍板改帧号**。撞上就停下来，在结论里写清楚，等 contract 分支 owner 裁决；裁决前先做不依赖它的层（见 §6 的"可先行"标记）。

### 5.1 帧号 16 已被 `PAIR_ACCEPTED` 占用（**阻塞线缆层**）

- 冻结文档把新帧定为 16 `OFFER` / 17 `OFFER_RESULT` / 18 `MANIFEST_PART` / 19 `MANIFEST_WINDOW_ACK` / 20 `MANIFEST_END`（`08-contract-freeze.md §2`、`06-direct-send-adr.md §3.1`），并称"帧 1–15 完全沿用"。
- 但仓库现状：`ClipmanMac/Sources/ClipmanCore/FileTransferFrames.swift:24` 是 `pairAccepted: UInt8 = 16`；`ClipmanCoreTests/FileTransferProtocolTests.swift:149` 直接断言 `pairAccepted == 16`；`FileTransferPairingExchange.swift:119,324` 在配对流程里收发该帧。Windows 侧同样（`src/FileTransferFrames.cs:40` `PairAccepted = 16`，`FileTransferPairingSession.cs:337,502` 在用）。
- 结论：**16 不是空号**。若 OFFER 也用 16，同一 type 字节在"配对会话"与"直传会话"里含义不同，靠状态机区分，脆弱且与 `FileTransferFrames.swift` 顶部"帧号即线缆契约"的注释冲突。
- 可选的裁决方向（由 owner 决定，Agent 只列不选）：A. v2 新帧顺延到 21–25（两端 v1 不动，最省事）；B. 保留 16 并明确"按 mode 区分"；C. 其他。
- 裁决前：**不要**在 `FileTransferFrames.swift` 写 16–20，**不要**改 `pairAccepted`，**不要**改那条测试。

### 5.2 窗口上限 8 MiB 与"控制帧 ≤1 MiB"冲突（阻塞窗口层细节）

- `06-direct-send-adr.md §3.1/§3.3` 与 `07-glossary.md` 写 `MANIFEST_PART` ≤512 条目且 **≤8 MiB JSON**。
- 现状：`ClipmanCore/FileTransferProtocol.swift:11` 的 `maximumControlBytes = 1 MiB`；`FileTransferFrames.readOne` 对非 `CHUNK_DATA` 帧强制该上限（`:110-113`），`writeJSON` 同样（`:81-87`）。8 MiB 窗口会在写出/读入时直接被判 `controlTooLarge`。
- 两条可选方向（同样只列不选）：A. 把 v2 的窗口上限收到 ≤1 MiB（条目数仍是 512，单条 ~200 B，实际约 100 KB，冲突只是"理论上限"）；B. 给 `MANIFEST_PART` 单独一个 8 MiB 上限，并在 `FileTransferFrames` 加按帧类型判断的例外（会动到 v1 读取器的常量语义）。
- 裁决前：按 512 条目实现，窗口字节数**同时不超过 1 MiB**（取两者更小值），并在代码注释里链接本条。

### 5.3 part 后缀：文档写 `.clipman-part`，两端实现是 `.clipvault-part`

- 文档：`01-protocol.md:200,204`、`07-glossary.md:214`（"沿用 v1"）、`06-direct-send-adr.md` 多处都写 `.clipman-part`。
- 现状：`ClipmanMac/Sources/ClipmanCore/FileTransferReceiver.swift:9` `partSuffix = ".clipvault-part"`；Windows `src/FileTransferReceiver.cs:16` `PartSuffix = ".clipvault-part"`。品牌迁移没同步。
- 影响：用户可见的残留文件名、清理器识别、续传时能否认回旧 part（改名会让现存 v1 半成品无法续传，除非两个后缀都认）。
- 裁决前：沿用现有 `.clipvault-part` 常量做 v2 直写（**不要**在两个实现之间自创第三种名字），在结论里把这条报上去。

### 5.4 发现侧只认 `v=file-transfer/1`（实现必做，不算冲突）

`FileTransferDiscovery.swift:324` 用 `texts["v"] != FileTransferProtocol.protocolID` 过滤对端。若 v2 设备把 TXT 的 `v` 写成 `file-transfer/2`，现有 macOS 会直接看不见它。实现要求：发现侧接受 `v=file-transfer/1` 与 `v=file-transfer/2`（其余仍忽略），并用 `cap` 含 `offer` 决定"是否可直传"；`v` 保持与 `HELLO.protocol` 一致（广播什么就发什么）。

---

## 6. 实现顺序（每层先跑测试再往上）

标注"可先行"的层不依赖 §5.1 的帧号裁决。

### L1 协议常量（部分可先行，帧号等裁决）

`ClipmanCore/FileTransferProtocol.swift`

- 新增 `protocolIDV2 = "file-transfer/2"`；**保留** `protocolID = "file-transfer/1"`（大量地方用它做握手与 TXT 判定，不要改成 v2）。
- 新增 `modeOffer = "offer"`、能力串 `offer` / `direct-save` / `stream-manifest`（组成 `HELLO_ACK.capabilities`）。
- 新增 v2 常量：`maximumEntriesV2 = 200_000`、`minimumChunkSize`/`maximumChunkSize` 沿用、`offerTTLMilliseconds = 60_000`、`offerWaitMilliseconds = 120_000`、`diskHeadroomBytes = 256 MiB`、`diskRecheckIntervalBytes = 64 MiB`。
- `FileTransferLimits`（`:52`）：v2 路径**不得**用 `maximumFileBytes` / `maximumTransferBytes` / `maximumFiles` 做拒绝；v1 路径原样保留。建议新增 `fileTransferLimitsV2` 预设（只改条目数 200k），不改 v1 默认值。

`ClipmanCore/FileTransferFrames.swift`

- 新增帧常量与（如需）`MANIFEST_PART` 控制帧上限例外；帧号见 §5.1。

验证：`swift test --package-path ClipmanMac --filter FileTransferProtocolTests`。

### L2 状态机（可先行）

`ClipmanCore/FileTransferStates.swift`

- 新增 `case offered = "OFFERED"`、`case declined = "DECLINED"`。
- 新增 `enum FileTransferDelivery: String { case clipboard, direct }`。
- `isTerminal` 改成带维度：`func isTerminal(delivery: FileTransferDelivery) -> Bool`；`direct` 时 `COMPLETED` 终态；`clipboard` 时 `COMPLETED` 非终态（仍须 `CLIPBOARD_READY`）。保留无参 `isTerminal` 作为 `delivery: .clipboard` 的兼容封装，避免现有调用点全改。
- 迁移表新增：`CREATED → OFFERED`；`OFFERED → ACCEPTED | DECLINED | FAILED | CANCELLED | EXPIRED`；`DECLINED` 无出边。`canTransition(to:)` 的既有返回**不得收紧**（v1 测试盯着它）。

验证：新增 `ClipmanCoreTests/FileTransferStateTests.swift`；`FileTransferProtocolTests`、`FileTransferTransferSessionTests` 全绿。

### L3 报价（可先行）

新增 `ClipmanCore/FileTransferOffer.swift`

- 模型字段严格对齐 `tools/file-transfer-vectors/offer-cases.json` 的 `defaults`：`transfer_id`、`operation`（固定 `copy`）、`payload`、`layout`、`root_name`、`top_level`（数组）、`entries_estimate`（可为 `nil`）、`bytes_estimate`（可为 `nil`）、`chunk_size`、`created_unix_ms`、`expires_unix_ms`。
- JSON 编解码用仓库现有 `JSONValue`/`JSONSerialization` 风格（不要引第三方）。
- `validate` 按 §3.3 顺序，失败即带稳定 `reason`：
  1. `payload`：缺失按 `files`；非 `files` → `payload_not_supported`
  2. `layout`：仅 `flat`/`single_root` → 否则 `layout_not_supported`
  3. `root_name`：合规性复用 `FileTransferPathPolicy`（若无 `validateRootName`，在 Core 里新增单段校验，reason 词汇沿用 `path-cases.json`，**不新增同义词**）
  4. `chunk_size`：64 KiB–4 MiB → 否则 `chunk_size_out_of_range`
  5. 条目数估算：`> 200_000` → `too_many_entries`
  6. 过期：`now > expires_unix_ms` → `offer_expired`（**不是** v1 的 `expired`）
  7. 空间：估算已知且可用字节 < 估算 + 256 MiB → `no_disk_space`；估算 `nil` 跳过
- 报价有效期的判定必须两端一致：`expires = created + 60_000`。

验证：`ClipmanCoreTests/FileTransferOfferTests.swift` 加载 `offer-cases.json` 全部用例（`expect.ok` 为 false 的逐条比对 `reason`）。参考 `FileTransferProtocolTests.swift` 的 `vectorDirectory()` 写法。

### L4 流式发送（可先行）

新增 `ClipmanCore/FileTransferStreamScanner.swift`

- **只 stat，不读内容**：`resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])`。
- 遍历：深度优先，父目录先于子项（沿用 v1 `parent_directory_missing` 的规则）；跳过符号链接（`FileTransferPathPolicy.isSymbolicLink`）；空目录保留。
- 窗口：≤512 条目，字节上限按 §5.2 裁决值（裁决前取 ≤1 MiB）。
- 条目序号 `entry_index` **整任务内从 0 连续递增，跨窗口不重置**（`stream-manifest-cases.json` 的 `digest_algorithm.index_scope`）。
- 每窗口结构对齐 `MANIFEST_PART`：`window`（0 起）、`entries[{entry_id, relative_path, type, size?, modified_unix?}]`，**不含 `sha256`**。
- 逐文件发送：按块读源文件（4 MiB），每块在 `ChunkData` 的 44 字节头里带 SHA-256；**同时对"实际读出的字节"更新滚动 SHA-256**；`ENTRY_COMPLETE` 带 `sha256`、`size`、`modified_unix`。
- `source_changed`：每块读取前与 `ENTRY_COMPLETE` 时各比对一次"长度或修改时间"与报价快照；不一致即失败（v1 同 reason，message 可更具体）。
- `ClipmanCore/FileTransferManifest.swift`：新增 `manifest-digest/2`（`<index> US <path> US <type> US <size> US <is_dir ? "" : modified_unix>`，行间 U+000A，SHA-256 小写 hex），并与 v1 的 `§5.2` 算法分开命名，避免误用。

验证：`ClipmanCoreTests/FileTransferStreamManifestTests.swift` 加载 `stream-manifest-cases.json` 全部用例：
- `window-split-invariant`：同一张条目表按不同切分 → 摘要必须相同（证明摘要覆盖扁平表、序号跨窗口连续）
- `digest-mismatch` / 错序 / 父目录缺失各自给对应 reason
- 计数（`total_files`/`total_directories`/`total_bytes`/`windows`）与 `end` 段一致

### L5 直写（可先行）

新增 `ClipmanCore/FileTransferDirectWriter.swift`

- 落点：调用方给出"用户选定目录 + root_name"；单文件报价 → `<目录>/<文件名>`；多顶层/单根 → `<目录>/<root_name>`。
- 根名冲突：**不合并、不覆盖**，追加 ` (2)`、` (3)`…；冲突检测用 `FileManager`（大小写不敏感卷 + Unicode 归一化差异，**不要**用字符串相等判定）。
- part：`<最终路径><partSuffix>`（后缀见 §5.3）。
- 写入：`FileHandle`，偏移 `Int64`；写入的同时更新接收端滚动 SHA-256；每块先校验 44 字节头里的 SHA-256 再落盘（沿用 v1）。
- `ENTRY_COMPLETE`：滚动值比对失败 → `file_digest_mismatch`，删 part、任务失败；同时比对 `size`/`modified_unix` → `source_changed`。**通过后才 rename**（同卷 `FileManager.moveItem`）；`EXDEV` 不要回退成"复制"，直接报错。
- 续传：先把已有 part 截断到最后完整块边界（`FileHandle.truncate(atOffset:)`），再从头顺序读重建滚动值（进度如实显示 "verifying existing data"）。
- 磁盘三段：接受时（估算已知）→ 传输中每 64 MiB → `MANIFEST_END` 拿到精确 `total_bytes` 后；用 `URLResourceValues.volumeAvailableCapacityForImportantUsage`（`Int64?`）+ 256 MiB。不足 → `no_disk_space`，**保留 part**。
- 拒绝路径：`OFFER_RESULT{accepted:false}` 之后磁盘必须**零变化**——创建目录、写 part、写状态文件都不许发生。

验证：`ClipmanCoreTests/FileTransferDirectWriterTests.swift`：临时目录里跑 3 GiB 稀疏文件（CI 慢则降到 512 MiB，但保留 `Int64` 路径）、断点续传（预置半个 part 再续）、part 被人为截断、目标盘余量不足、拒绝零落盘（接受前后 `contentsOfDirectory` 快照相同）。

### L6 会话、服务与界面（**依赖 §5.1 裁决后才动帧**）

`ClipmanCore/FileTransferTransferSession.swift`

- 新增 `FileTransferOfferSenderSession`（或 `FileTransferSenderSession` 的 v2 分支，v1 分支原样）：
  1. `HELLO{protocol:2, mode:"offer", device_id, device_name, transfer_id}`
  2. 等 `HELLO_ACK`：`capabilities` 缺失 → `direct_send_unsupported`
  3. 发 `OFFER`；等 `OFFER_RESULT`，最长 120 秒 → 超时报 `offer_timeout`（`FAILED`）
  4. `accepted:false` → `DECLINED`（`user_declined`）或对应 `FAILED`（其他 reason）
  5. 接受后：逐窗口 `MANIFEST_PART` → **逐窗口等 `MANIFEST_WINDOW_ACK`** → 推该窗口内未收完的文件块 → 下一窗口
  6. `MANIFEST_END`（精确计数 + 摘要）
- 新增接收端 v2 会话（可与 `FileTransferReceiverSession` 并列，v1 不变）：`HELLO mode=offer` → 验证 pin/`device_id` → 报价校验 → 回调主线程弹窗 → `accepted:true` 后才建 `FileTransferDirectWriter`；逐窗口 `MANIFEST_WINDOW_ACK`（含该窗口已收块索引）；`MANIFEST_END` 时用本地索引重算摘要 → `manifest_digest_mismatch`（任何文件落盘前）。
- 未声明条目的块 → `chunk_before_declaration`，**不做宽容处理**。

`ClipmanCore/FileTransferOfferQueue.swift`、`ClipmanCore/FileTransferSessionGrant.swift`

- 队列：待决 ≤2（第 3 个 `busy`，不弹窗）；同设备 60 秒内 ≤3（第 4 个 `too_many_offers`，静默）；报价 60 秒过期自动回 `offer_expired` 并关弹窗；弹窗期间每 15 秒 `PING`。
- 授权：pin → 到期时间，**只存内存**，不写 `paired-devices.json`，连接结束丢弃（下次重新弹窗）。

`Sources/Clipman/FileTransferService.swift`

- `queueDirectSend(urls:deviceID:)`：显式发送入口；先选设备；未配对且开关关闭 → 直接拦下并给可读提示，不静默降级 v1。
- 入站 `PeerAllowed` 三分支：已配对 / 允许未配对（`fileTransferAllowUnpairedOffers` 为真且客户端证书自洽）/ 拒绝。未配对分支**只对 `mode:"offer"` 生效**。
- ADR-011：`v2` 路径强制 `FileTransferCertificate.deviceID(forPin: peerPin) == HELLO.device_id`，不等 → `device_id_mismatch`，握手期关闭。

`Sources/Clipman/FileTransferTransport.swift`

- 未配对会话用 `pinnedPeer = nil`（现有实现即"接受任意自洽 pin"）但**会话内固定该 pin**（TOFU-per-session）；已有 `onPin` 回调，用它把本次 pin 传给弹窗与会话。

`Sources/Clipman/FileTransferDiscovery.swift` / `FileTransferDns.swift`

- 广播 TXT 增加 `cap=offer`；发现侧接受 `v` 为 v1 或 v2（见 §5.4），旧对端忽略未知键。

新增 `Sources/Clipman/FileTransferOfferDialog.swift`

- `NSAlert` 三按钮：`Save and open folder` / `Save` / `Decline`（顺序按 ADR-012.2；**默认焦点/回车落在 Declining**，即在 `NSAlert.buttons` 上把 `keyEquivalent = "\r"` 设给拒绝，别设给保存）。
- 显示：对方自报名称（旁注 "name reported by the sender"）、IP、证书 pin 前 8 位、顶层名称、条目数与大小（`bytes_estimate == nil` 显示 unknown）、未配对设备标记。
- 接受 → `NSOpenPanel`（目录，单文件报价用 `NSSavePanel` + 文件名）→ 显示最终落点全路径 → 回 `accepted:true`。
- 「保存并打开文件夹」与「保存」协议完全相同，唯一差别：`COMPLETED` 之后 `NSWorkspace.shared.activateFileViewerSelecting([落点])` **一次**；失败、取消、过期一律不打开。

首启提示（ADR-012.1）：非模态面板（`NSPanel` 自绘，不要 `runModal`），只出现一次，带「Open Settings」按钮；点「Got it」或进过设置页即写 `fileTransferUnpairedHintShown = true`；**不得**预勾选/预打开 `fileTransferAllowUnpairedOffers`。

### L7 设置与文案

- `Sources/Clipman/ClipmanSettings.swift`：新增 `fileTransferAllowUnpairedOffers`、`fileTransferUnpairedHintShown`，默认 `false`；`Codable` 解码缺字段时按 `false`（现有自定义解码处补默认值）。
- `Sources/Clipman/PreferencesWindowController.swift`：文件传输页加复选框 + 说明（"需要每次手动确认，不会把设备加入已配对列表"）；状态行显示直传待决数。
- 文案英文硬编码（与现有风格一致），但含义对照 Windows `locales/zh-CN.json`：三按钮、`too_many_entries` 两条绕路（"compress into one archive" / "send per subfolder"）、**禁止**出现"file too large"字样。

---

## 7. 验收硬条件

```bash
# 在仓库根执行
swift test --package-path ClipmanMac
```

必须满足：

1. `tools/file-transfer-vectors/` 四份向量在 C# ↔ Swift 之间一致，且在 `ClipmanCoreTests` 中**全部通过**：
   `manifest-basic.json`、`path-cases.json`（v1 回归底线）、`offer-cases.json`（15 例）、`stream-manifest-cases.json`（9 例）。
2. v1 行为不退化：现有 `ClipmanCoreTests` 与 `ClipmanAppTests` 全绿（尤其 `FileTransferProtocolTests`、`FileTransferTransferSessionTests`、`FileTransferServiceTests`、`FileTransferDiscoveryTests`）。
3. ADR §4 的 11 条回归断言，逐条给出 macOS 侧证据（测试名或手工步骤）：
   1. 未点保存前发送端 `bytes_sent == 0`、接收端目标目录为空
   2. `bytes_estimate == nil` 也能完成一个 3 GiB 文件（本机临时目录）
   3. 续传：中断后重连选同一目录 → 不重传已收块、滚动摘要仍通过
   4. 换目录 → 旧 part 不复用，过保留期被清理
   5. `device_id` 与证书 pin 不符 → 握手期 `device_id_mismatch`
   6. 拒绝后 60 秒内第 4 次报价 → 不弹窗、`too_many_offers`
   7. `manifest-digest/2` 与向量一致（Go/Windows 另侧同向量）
   8. 两个接受按钮都能开始传输；「保存并打开文件夹」只在 `COMPLETED` 后打开**一次**
   9. 首启提示只出现一次，前后 `fileTransferAllowUnpairedOffers` 值不变
   10. `too_many_entries` 文案同时含"压缩"与"分批"，且无"文件太大"
   11. `OFFER{payload:"text"}` → `payload_not_supported`、不弹窗、不建目录

---

## 8. 硬性实现约束（Swift / APFS 版）

- **字节一律 `Int64`**：偏移、长度、`total_bytes`、估算、可用空间。禁止用 `Int` 累加字节（现有代码里若存在，顺手改成 `Int64`，但不要改 v1 的对外语义）。
- **路径**：`\\?\` 是 Windows 专有，macOS **不要**照搬；用 `URL` 绝对路径 + `standardizedFileURL`。不要自己实现 Unicode 归一化（HFS+/APFS 大小写与 NFC/NFD 差异交给 `FileManager`）；同名冲突判定用文件系统存在性，不用字符串比较。
- **窗口 ACK 必须逐窗口回**：发送端靠它释放窗口内存，攒批会让大目录上内存失控。
- **只接受已声明条目的块**：未声明 `entry_index` → `chunk_before_declaration`。
- **滚动摘要比对时点**：`ENTRY_COMPLETE` 时比对，晚于落盘、早于 part 改名；顺序颠倒会让半成品出现在最终文件名下。
- **摘要条目序号跨窗口连续**，不重置。
- **拒绝路径零磁盘变化**。
- 磁盘检查用 `volumeAvailableCapacityForImportantUsage`（含"重要用途"余量），不是 `volumeAvailableCapacity`。
- 不改 `Package.swift` 的依赖（保持 `dependencies: []`）；`ClipmanCore` 不得 `import AppKit`（测试目标只依赖 Core）。
- 符号链接、特殊文件沿用 v1：跳过。
- 现有 v1 的 `FileTransferReceiver`、`FileTransferCache`、`ClipboardMonitor` 的自动路径**不要**接直传。

---

## 9. 禁止项

- 不改 `docs/file-transfer/`、`tools/file-transfer-vectors/`（§5 的冲突只在结论里报告）。
- 不改 v1 语义：`HELLO`/清单/帧 1–15/缓存落盘/`CLIPBOARD_READY`/自动跟随剪贴板。
- 不新增依赖、不改构建脚本、不改签名与 entitlements。
- 不为迁就实现改 reason 词汇（`08 §4` 表 + `path-cases.json` 是唯一词表）。
- 不做 §5 之外的设计扩展：条目索引落磁盘、滑动窗口并发块、多目标广播、断线自动重连，本轮明确不做。
  - 注：Windows 侧的两端条目索引落盘已于 ADR-003 后续项落地（`src/FileTransferStreamIndexTable.cs`、`src/FileTransferStreamSpill.cs`），可作为 macOS 下一轮的参照，但**不**扩大本轮的实现范围。

---

## 10. git 流程

- 只在 `feature/direct-send-mac` 上提交，分层提交（每层 L1–L7 一个或数个提交），提交信息英文祈使句，例如：
  `Add the file-transfer/2 offer model and validation order`
  `Stream manifest windows with a rolling per-file digest`
  `Write direct-send files to the chosen folder with resumable parts`
- **不要 push**，等 owner 复核后统一推。
- 不要 rebase `main`、不要把实现合进 `contract/file-transfer-v2`。

---

## 11. 交付时要在结论里写明

1. 四份向量的通过情况（用例数 / 失败数），`swift test` 末尾摘要。
2. 11 条回归断言各自的证据（测试文件名 + 用例名；手工步骤写清命令）。
3. §5 四条问题的处理方式：已裁决按裁决实现 / 仍在阻塞（写出停在哪一层、影响了哪些文件）。
4. 明确列出"未做"的项（例如 §9 的排除项），不要用"基本完成"糊过去。
