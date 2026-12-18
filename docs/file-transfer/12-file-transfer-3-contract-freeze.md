# `file-transfer/3` 契约冻结（M1.0）

- **状态**：冻结（M1.0 完成）。任何字段名、帧号、摘要行格式、原因码的改动都必须同时改本文、
  `tools/file-transfer-vectors/gen-v3-vectors.ps1` 和共享向量文件，并重跑两端向量测试。
- **上游设计**：[11-cross-device-file-clipboard-audit-and-design.md](11-cross-device-file-clipboard-audit-and-design.md) §3.4 / §3.6，
  [ADR-0001](../adr/0001-evolve-file-transfer-keep-direct-send.md)–[ADR-0007](../adr/0007-http11-relay-without-websockets.md)。
- **实现范围（M1.1，Windows）**：本文第 2–5 章；Relay（`/api/v2/relay/*`）只冻结密码组合与信封格式，
  服务端端点属于 M1.3。

---

## 1. 协议并存规则

`file-transfer/1`（自动跟随）与 `file-transfer/2`（直传）**一字不改**保留。`file-transfer/3` 只承载两件事：

1. **元数据先行公告**（`clip_meta` 会话）：只发送文件名、大小、可选摘要，不发送任何本地绝对路径。
2. **按需拉取**（`pull` 会话）：接收端显式请求分块，发送端按请求从磁盘读取。

因此 M1.1 的既有推送通路仍走 v1 线缆形状（真机已验证），新语义一律走 v3 会话。这样任一方向的旧版设备
都只会收到它能理解的帧，不会被新帧噎住。

| HELLO 字段 | v1 / v2 | v3 |
| --- | --- | --- |
| `protocol` | `file-transfer/1`、`file-transfer/2` | `file-transfer/3` |
| `mode` | `transfer` / `offer` / `pair` / `pair_request` | `clip_meta` / `pull` |
| `caps` | 不出现 | `["metadata-first","on-demand-pull","multi-file-clip","rolling-digest"]`，顺序固定 |

`mode` 与 `protocol` 必须同时匹配；v3 会话只接受已配对设备（证书 pin 必须在信任库中），
并且 `clip_meta` 还要求接收端开启了自动接收。

---

## 2. 新增帧（编号 26–28）

| 帧号 | 名称 | 方向 | 载荷 |
| --- | --- | --- | --- |
| 26 | `FILE_CLIP_META` | 发送端 → 接收端 | UTF-8 JSON，见 §3 |
| 27 | `FILE_CLIP_META_ACK` | 接收端 → 发送端 | UTF-8 JSON，见 §4 |
| 28 | `FILE_CLIP_CUT_CONFIRM` | 接收端 → 发送端 | UTF-8 JSON，见 §5.1（Cut 语义） |

帧号 1–16（v1）与 21–25（v2）已占用，**不得重排**。帧 5 `CHUNK_REQUEST` 号不变，但在 v3 的 `pull` 会话中
载荷是 JSON（§5）；v1 中它仍是 8 字节二进制。

---

## 3. `FILE_CLIP_META` 字段

```json
{
  "protocol": "file-transfer/3",
  "clip_id": "0123456789abcdef0123456789abcdef",
  "source_device_id": "did:clipman:cert:…",
  "created_unix_ms": 1790000000000,
  "expires_unix_ms": 179000864000000,
  "transfer_mode": "auto_cache" | "on_demand" | "manual",
  "operation": "copy" | "cut",
  "total_files": 2,
  "total_bytes": 314572812,
  "chunk_size": 4194304,
  "files": [
    {
      "entry_index": 0,
      "relative_name": "demo.mp4",
      "extension": ".mp4",
      "mime_type": "video/mp4",
      "size": 314572800,
      "modified_unix_ms": 1765000000000,
      "sha256": ""
    }
  ],
  "meta_digest": "<64 位小写十六进制>"
}
```

规则（与 `src/FileTransferMeta.cs` 一一对应）：

- `clip_id`：32 位小写十六进制（不使用 `-`）。
- `relative_name`：**单段文件名**，不得含 `/`、`\`、`:`，不得首尾带空格，遵守
  `FileTransferPathPolicy` 的单段规则（保留名、结尾点、控制字符一律拒绝）。目录不进 v3 公告，
  文件夹仍走 v2 直传。
- `extension`：必须等于从 `relative_name` 推出的扩展名（小写、含点、无扩展名为 `""`），长度 ≤ 32。
- `mime_type`：`type/subtype`，长度 ≤ 128，可为空；未知类型写 `application/octet-stream`。
- `sha256`：`""` 或 64 位小写十六进制。**`auto_cache` 模式下每个文件都必须有摘要**，否则拒绝
  （`sha_missing`）；`on_demand` 模式允许空串，校验以整文件摘要为准。
- `total_files` 必须等于 `files` 长度；`total_bytes` 必须等于各 `size` 之和；`entry_index` 必须
  从 0 起严格递增。
- `chunk_size`：64 KiB–4 MiB。
- `expires_unix_ms`：`created + 保留期`；超过后接收端拒绝并清空发送端保存的源路径。
- `operation`（v3.1 可选）：`copy` 或 `cut`，缺省为 `copy`；`copy` 时不上线该字段，`cut` 时必须显式写出。
  该字段不参与 `meta_digest`；未知取值以 `operation_not_supported` 拒绝，校验位置在
  `mode_unknown` 之后。`cut` 只改变发送端在收到 §5.1 回执后的源文件处理，不影响分块与校验。

### 3.1 `meta_digest` 行格式（冻结）

```
line_i = <entry_index> US relative_name US extension US mime_type US size US modified_unix_ms US sha256
US  = U+001F，行之间用 U+000A 连接，摘要 = SHA-256(UTF-8(joined lines)) 的小写十六进制
```

与 `manifest_digest` 同构（顺序、分隔符、大小写都固定），因此任何一端重算即可发现被改动的条目表。

### 3.2 校验顺序与原因码（冻结）

| 顺序 | 检查 | 原因码 |
| --- | --- | --- |
| 1 | `protocol == "file-transfer/3"` | `wrong_protocol` |
| 2 | `clip_id` 形态 | `clip_id_invalid` |
| 3 | `transfer_mode` 是三者之一 | `mode_unknown` |
| 3a | `operation` 是 `copy` / `cut`（缺省 `copy`） | `operation_not_supported` |
| 4 | 未过期 | `clip_expired` |
| 5 | 至少一个文件 | `files_empty` |
| 6 | 条目数 ≤ 20000 且 ≤ 接收端 `MaximumEntries` | `too_many_files` |
| 7 | `total_files == files.Count` | `files_mismatch` |
| 8 | `total_bytes ≥ 0` | `bytes_invalid` |
| 9 | `chunk_size` 范围 | `chunk_size_invalid` |
| 10 | `total_bytes ≤ MaximumTransferBytes` | `clip_too_large` |
| 11 | 每个文件：索引、名称、扩展名、类型、大小、摘要 | `duplicate_entry_index` / `name_not_flat` / `reserved_name` / `name_invalid` / `extension_mismatch` / `extension_invalid` / `mime_invalid` / `size_invalid` / `file_too_large` / `sha_invalid` / `sha_missing` |
| 12 | 摘要各文件大小之和 | `bytes_mismatch` |

名称与扩展名类原因码复用 `FileTransferPathPolicy` 的既有词汇，不新增同义词。

---

## 4. `FILE_CLIP_META_ACK` 字段

```json
{
  "protocol": "file-transfer/3",
  "clip_id": "0123456789abcdef0123456789abcdef",
  "accepted": true,
  "already_cached": false,
  "reason": "…",
  "message": "…"
}
```

- `accepted=false` 时 `reason` 必填；接收端拒绝时不写入任何状态。
- `already_cached=true` 表示该 `clip_id` 已在等待下载或已缓存，发送端据此不必重复公告，也不得重复写入。
- 允许的原因码：§3.2 的校验码 + `device_mismatch`（公告里的 `source_device_id` 与 TLS 证书不符）、
  `receive_disabled`、`pair_required`、`clipboard_unavailable`。

---

## 5. `pull` 会话（帧 5 的 v3 载荷）

```
HELLO(v3, mode="pull", transfer_id=clip_id, listen_port?)
  ← HELLO_ACK {ok:true}
TASK_STATE(TRANSFERRING)                       ← 发送端开始服务
CHUNK_REQUEST {"transfer_id","entry_index","from_chunk","count"}
  ← count × CHUNK_DATA（帧 6 原样二进制）
  … 重复直到该文件的分块齐全 …
ENTRY_COMPLETE {"entry":n,"verify":true}        → 请求整文件确认
  ← ENTRY_COMPLETE {"entry":n,"ok":true,"sha256","size"}
  … 每个文件一次 …
TASK_STATE(COMPLETED)                          ← 发送端在最后一个文件确认后发送
```

规则：

- `count` ∈ 1..64（`PullRequestMaximumChunks`），单次回复不会超过 64 个分块。
- 稀疏分块用「多次请求」表达；`received_bitmap` 字段保留未使用（v3.0 不发送）。
- 每块自带 SHA-256（`CHUNK_DATA` 头 32 字节），接收端逐块校验，不匹配即中止。
- 每次读盘前比对 `size` 与 `modified_time`（容差 2 秒）；不符立即以 `source_changed` 中止。
  整文件确认时再发一次全文件摘要，接收端比对后才把 `.clipvault-part` 改名落位。
- 接收端按磁盘上 part 文件的长度计算缺失分块，因此断线后重连会从缺的块继续，不重传已完成部分。
- 发送端保存的公告记录（`file-clips-outgoing.json`）只在本机保存源路径，**路径永不上线**。

新原因码：`clip_unknown`、`clip_unreadable`、`chunk_request_invalid`、`chunk_request_malformed`、
`clip_mismatch`、`entry_out_of_range`、`chunk_out_of_range`、`chunk_length_mismatch`、
`chunk_digest_mismatch`、`file_digest_mismatch`、`source_missing`、`source_changed`。

---

### 5.1 `FILE_CLIP_CUT_CONFIRM` 与 Cut 语义（v3.1）

```json
{
  "protocol": "file-transfer/3",
  "clip_id": "0123456789abcdef0123456789abcdef",
  "confirmed": true,
  "entries": [
    { "entry_index": 0, "sha256": "<64 位小写十六进制>", "size": 2048 }
  ],
  "reason": "…",
  "message": "…"
}
```

- 只有 `FILE_CLIP_META.operation == "cut"` 的 pull 会话，接收端在**所有文件都通过整文件摘要并把
  part 改名落位到最终路径之后**，才在同一连接上发送帧 28；`entries` 必须按索引顺序列出每个文件的
  落盘摘要与大小。发送端验证 `clip_id`、条目顺序、大小与源文件摘要（逐文件重新读取校验），任一
  不符或未收到回执时**不得删除任何源文件**。
- 发送端删除源文件只允许移入系统回收站/废纸篓，不得永久删除；每次移动前后写
  `file-cut-journal.json`。若任一文件移动失败，按逆序把已移入回收站的文件移回原位；回滚也失败时
  在日志中记录 `cut_rollback_failed` 与每个文件的精确状态，交由用户处理。
- 接收端 `confirmed=false`（如 `commit_failed`）时发送端保留全部源文件。新增原因码：
  `cut_not_confirmed`、`cut_entries_mismatch`、`cut_digest_mismatch`、`cut_source_changed`、
  `cut_trash_failed`、`cut_rollback_failed`。
- Cut 语义当前只覆盖 v3 按需拉取路径；v1 自动缓存与 v2 直传仍保持只复制。共享向量见
  `tools/file-transfer-vectors/cut-confirm-cases.json`。

## 6. Relay Envelope 密码组合（ADR-0005，冻结）

| 项 | 冻结值 |
| --- | --- |
| 曲线 | NIST P-256，公钥以 SEC1 未压缩点 `0x04‖X‖Y`（65 字节）base64url 传输 |
| 共享密钥 | `shared_secret = SHA-256(Z)`，`Z` 为 ECDH 原生 x 坐标（32 字节） |
| 派生 | `HKDF-SHA256(ikm=shared_secret, salt="paxclip-relay-v1", info=…, L=32)` |
| `info` 取值 | `paxclip-relay-kek-v1`、`paxclip-relay-meta-enc-v1`、`paxclip-relay-meta-mac-v1`、`paxclip-relay-chunk-enc-v1`、`paxclip-relay-chunk-mac-v1` |
| 包裹 CEK | `AES-256-CBC(KEK, IV=全 0 16 字节, CEK, 无填充)` → 32 字节；CEK 恰好两个块，所以可逐字节复现 |
| 元数据加密 | `AES-256-CBC(meta_enc_key, IV=随机 16 字节, 元数据 JSON, PKCS#7)` |
| 元数据认证 | `HMAC-SHA256(meta_mac_key, IV ‖ ciphertext)` → 32 字节 tag，先验证再解密 |
| 分块（M1.3） | 同 `chunk_*` 密钥，AAD 绑定 `transfer_id ‖ entry_index ‖ chunk_index` |

Server 只做零明文盲转，不需要任何加密库；撤销设备后它的公钥不再进入新信封的 `recipients`，
因此立即失能。`third`（未授权）密钥对在向量里用于证明「非接收方解不开」。

---

## 7. 传输前过滤与大小策略（ADR §3.6，冻结）

判定顺序固定，先命中先返回：

| 顺序 | 规则 | 原因码 |
| --- | --- | --- |
| 1 | 目录 | `skip_folder` |
| 2 | 重解析点/符号链接 | `skip_reparse` |
| 3 | 设备/特殊文件 | `skip_special` |
| 4 | 隐藏属性（`SkipHidden`） | `skip_hidden` |
| 5 | 系统属性（`SkipSystem`） | `skip_system` |
| 6 | 落在排除目录内 | `skip_excluded_directory` |
| 7 | 来源应用在忽略列表 | `skip_source_app` |
| 8 | 扩展名在黑名单 | `skip_extension` |
| 9 | 大小/类型策略 | `auto_cache_small` / `auto_cache_type` / `on_demand_large` / `on_demand_type` / `on_demand_policy_off` |

默认值：阈值 20 MB（单文件与整批同值，阈值含边界）、缓存上限 1 GB、保留 7 天（168 小时）、
黑名单 `.key .pem .p12 .pfx .kdbx .env .ppk .ovpn .tmp`、自动缓存类型 `document/image/audio`。

整批规则：只要有一个文件超过阈值，或整批总量超过阈值，**整批**降级为 `on_demand`。

---

## 8. 共享向量与自检

| 文件 | 内容 | 生成方式 |
| --- | --- | --- |
| `tools/file-transfer-vectors/filter-cases.json` | 17 个过滤判定 + 3 个整批判定 | `gen-v3-vectors.ps1` |
| `tools/file-transfer-vectors/v3-meta-cases.json` | 3 个通过 + 9 个拒绝（含被篡改摘要） | 同上 |
| `tools/file-transfer-vectors/relay-envelope-cases.json` | 固定 P-256 密钥对、共享密钥、包裹后 CEK、元数据密文与 tag | 同上 |

```powershell
powershell -ExecutionPolicy Bypass -File tools/file-transfer-vectors/gen-v3-vectors.ps1
```

脚本以 UTF-8 **带 BOM** 保存（Windows PowerShell 5.1 否则按 ANSI 读取中文注释）；
输出文件是 LF + 无 BOM，重新生成必须逐字节相同（已实测两次运行 md5 一致）。

自检结果（M1.0）：

| 端 | 测试 | 结果 |
| --- | --- | --- |
| C# | `tests/FileTransferV3VectorTests.cs`：HKDF（RFC 5869 用例 1/3）、信封、元数据、过滤、状态机、剪贴板序号、设置迁移 | 通过 |
| Go | `ClipmanLinuxBackend/internal/filetransfer/v3_vectors_test.go`：同一批向量（信封、HKDF、元数据摘要与原因码、过滤顺序） | 通过（见 §10 限制） |
| 独立验算 | 共享密钥用独立 P-256 实现（Python 纯数学）复核，与两端一致 | 通过 |

---

## 9. 为什么这些数值可信

- 共享密钥 `98f5bf15…` 由 **独立** 的 P-256 标量乘实现算出 `Z`，再取 SHA-256，与 C#/Go 一致。
- HKDF 用 **RFC 5869** 的公开用例锚定，而不是只用自家实现互相对照。
- AES-256-CBC 与 HMAC-SHA256 由平台标准实现完成，填充模式在本文写死。
- 信封向量同时记录了「第三方密钥解不开」，避免出现「能加密但谁都能解」的假通过。

---

## 10. 已知限制与未冻结项

- **Go 端验证环境**：本机安装的是 Go 1.23，而 `ClipmanLinuxBackend/go.mod` 要求 1.25（且 `golang.org/x/net`
  亦要求 1.25），无网络时无法下载工具链。因此 Go 向量测试是在**只含 `protocol.go` 与向量测试的临时模块**里
  以 Go 1.23 跑通的（`package filetransfer` 不变、被测逻辑不变）。`go.mod` 未改动；在装有 Go 1.25 的环境
  应直接 `go test ./internal/filetransfer/ -run 'V3|Relay|Hkdf|Filter'`。
- **未冻结**：`/api/v2/relay/*` 的 HTTP 形状（M1.3）、跨网配对令牌字段（M1.3）、Android 的 `content://` 写入细节（M1.2）。
- **未实现**：v3 的 `auto_cache` 推送（M1.1 仍用 v1 线缆）、`received_bitmap` 稀疏位图、分块级 AAD 加密。
- **授权名单尚未落地**：`pull` 目前只校验「对方已配对」。收到公告的设备才知道 `clip_id`（128 位随机），
  同一局域网内未收到公告的已配对设备无从猜出，但严格意义上的「只允许曾公告过的设备下载」名单属于 M1.3
  结合 Trusted Device 规则时补。
- **两台真机**：公告、下载、配对与 Wi-Fi 切换只在回环 TLS 上验证过，尚未做双机人工验收。

内容由AI生成

---
AIGC:
  Label: "1"
  ContentProducer: 001191340100MA8QP9WJ5400000
  ProduceID: 25fa7404-32ef-4a6b-a75b-d997b5b338d9:2939b7e4-a1d7-4c01-89b2-1da6950d86cb
  ReservedCode1: ""
  ContentPropagator: 001191340100MA8QP9WJ5400000
  PropagateID: 25fa7404-32ef-4a6b-a75b-d997b5b338d9:2939b7e4-a1d7-4c01-89b2-1da6950d86cb
  ReservedCode2: ""
---
