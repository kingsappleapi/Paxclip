# Clipman 文件传输协议 `file-transfer/1`

本文件是跨设备文件剪贴板的**权威协议说明**。任何平台实现必须与本文一致；共享测试向量位于
`tools/file-transfer-vectors/`，Windows（C#）与 Linux（Go）实现已同时通过。

- 协议版本：`file-transfer/1`
- 传输面：局域网内**设备直连**（TLS/TCP），不经 Clipman Server，不上公网。
- 语义：仅 **Copy**。Cut 保持在本机，不跨设备删除源文件。
- 分支基线：`main` @ `d342385` + 本次增量。

---

## 1. 发现（DNS-SD / mDNS）

| 项目 | 值 |
| --- | --- |
| 服务类型 | `_clipman-file._tcp.local` |
| 实例名 | `<设备名>._clipman-file._tcp.local`（设备名中的 `.` `\` `/` 替换为 `-`） |
| SRV 目标 | `<设备名>-clipman.local`（小写） |
| 端口 | 监听端口（动态，配对/发现通告） |
| TXT | `v=file-transfer/1`、`id=<device_id>`、`name=<设备名>`、`cap=<逗号分隔能力>`、`v3=1`、`pin=<64 位小写证书 pin>` |

实现方式（按平台）：macOS/iOS 用 Bonjour（`NetService`/`NWBrowser`）；Android 用 `NsdManager`（`ClipmanAndroid/.../filetransfer/android/FileTransferDiscovery.kt`，解析 `id`/`name`/`pin`/`v3` 并与信任库比对，不匹配的对端只显示原因、不可用）；
Windows 与 Linux 使用本仓库自带的**最小 mDNS**（`src/FileTransferDns.cs`、Go `filetransfer` 包之外未实现），
因为项目不允许无必要引入第三方依赖，且 Windows 的 `dnsapi.dll` P/Invoke 结构复杂。

查询使用 **QU 位**（unicast-response requested）：查询从临时端口发出，响应方直接回该端口。这样
不需要抢占 5353 端口，也不会被系统里已有的 Bonjour 服务干扰。收到查询时，我们回一个单播响应，
因此两台 Clipman 之间不需要任何一方成功收到组播。

### 1.1 TXT 记录里的身份与能力（Android 用来过滤对端）

| 键 | 值 | 为什么需要 |
| --- | --- | --- |
| `v` | `file-transfer/1` | **保持 /1 不变**。旧版本（macOS/Linux/旧 Windows）遇到不认识的 `v` 会把整台设备忽略，所以宣告 v3 不能改这个键。 |
| `cap` | `offer,direct-save,stream-manifest,metadata-first,on-demand-pull,multi-file-clip,rolling-digest` | 旧版本只检查其中 `offer`；v3 对端看 `metadata-first`。追加能力名对旧解析器无影响。 |
| `v3` | `1` | 显式标记「这台设备会讲元数据先行」。这是 Android `NsdManager` 侧过滤的依据。 |
| `pin` | 证书 pin（SHA-256 of DER，64 位小写十六进制） | 公钥值，用来让对端确认「发现的这台就是当初配对的这台」。**发现本身不建立信任**：pin 只与信任库里已有的值比对，不一致就判定为不匹配。 |
| `id` | `did:clipman:cert:<32 hex>` | 设备身份，配对与信任库的键。 |

> `pin` 是公开值而非秘密（配对时本就要人工核对指纹），把它放进 mDNS 只会暴露「这台机器用了哪个证书」，
> 不暴露任何文件内容或私钥；它的作用是防止 DHCP 地址复用后连到陌生设备。

> 已知限制：组播接收依赖本机防火墙；发现失败时仍可通过「手动地址 + 配对码」使用，功能不受影响。

---

## 2. 设备身份与配对

### 2.1 身份

每台设备生成一个 **ECDSA P-256 自签证书**（10 年有效），私钥保存在本机：

- Windows：PFX 经 DPAPI（CurrentUser）加密后写入 `Identity/identity.bin`，元数据 `identity.json`。
- 私钥永不离开设备；**历史同步密码绝不作为设备身份密钥**。

派生值：

```
certificate_pin = SHA-256(证书 DER) 的十六进制（64 字符）
device_id       = "did:clipman:cert:" + certificate_pin[0..32]
```

信任 = 固定（pin）对方证书。名字只是显示用，可以重名，不能作为身份。

### 2.2 配对流程

1. 设备 B：用户点「显示配对码」→ B 打开 **60 秒**配对窗口，显示 6 位码。
2. 设备 A：用户输入 B 的地址、端口与这 6 位码。
3. 双方在 TLS 会话中交换**临时 ECDH P-256 公钥**（SEC1 未压缩点，65 字节，`0x04||X||Y`）。
4. 各自计算：

```
shared   = ECDH(ephemeral_private, peer_ephemeral_public)        // 32 字节
key      = SHA-256(shared || "clipman-pair/1")
binding  = "clipman-pair/1|" + role + "|" + code + "|" + client_pin + "|" + server_pin
proof    = Base64(HMAC-SHA256(key, binding))
```

`role` 为 `c2s` 或 `s2c`（防止反射回放）。双方各自校验对方 proof，长度/内容比对用恒定时间比较。

安全性要点：

- 6 位码**从不上线**，只在双方设备界面上出现。
- proof 绑定临时密钥与双方证书 pin，因此中间人替换证书会导致两侧 proof 不同而失败。
- 攻击者即使截获 proof 也无法离线穷举口令（缺少 ECDH 私钥）。
- 单次配对窗口最多 **5 次**失败；超出即关闭窗口。

成功后双方各自把对方 `certificate_pin`、`device_id`、名字、地址写入信任库（`paired-devices.json`）。

---

## 3. 传输层（TLS）

| 项目 | 规则 |
| --- | --- |
| 加密 | TLS，**优先 1.3**，最低 **1.2 + AEAD**（见下） |
| 身份 | 双向证书；服务端要求客户端证书（`clientCertificateRequired`） |
| 校验 | 证书 **pin** 比对（`SHA-256(DER)`），不依赖 CA 链，也不依赖系统信任库 |
| 未配对设备 | 在 TLS 握手阶段即被拒绝（除配对窗口期间） |
| 加密套件 | 由平台 TLS 栈决定；不使用 NULL/EXPORT/RC4 等弱套件 |

版本策略说明（已与项目确认）：

- 任务书原文要求 TLS 1.3；但 .NET Framework 的 TLS 1.3 依赖 Windows 11 + 4.8.1，Android 8/9（API 26-28）没有 1.3。
- 因此实现为「优先 1.3、允许 1.2」，**身份安全由证书固定与配对码保证，而不是版本号**。
- 本机实测（Windows 11 26100 + .NET Framework 4.8.1，release 533509）：`Tls12|Tls13` 协商结果为 **TLS 1.3**，且客户端证书可正常使用。

---

## 4. 分帧

```
Frame := uint32_be length | uint8 type | payload[length - 1]
```

- `length` 包含类型字节；单帧上限 4 MiB + 64 KiB。
- 控制消息为 UTF-8 JSON，单条 ≤ 1 MiB。
- 文件数据只走 `CHUNK_DATA`，**不做 Base64**。

| type | 名称 | 方向 | 说明 |
| --- | --- | --- | --- |
| 1 | `HELLO` | 发起方 → 接收方 | 协议、模式（`transfer`/`pair`）、设备身份 |
| 2 | `HELLO_ACK` | 接收方 → 发起方 | 接受/拒绝 + 设备身份（配对模式含临时公钥） |
| 3 | `MANIFEST` | 发起方 → 接收方 | Manifest JSON |
| 4 | `MANIFEST_RESULT` | 接收方 → 发起方 | `accepted` + 已收到的分块索引 |
| 5 | `CHUNK_REQUEST` | 双向 | 预留给拉取模式；本版拒绝并返回 `pull_unsupported` |
| 6 | `CHUNK_DATA` | 发起方 → 接收方 | 分块数据 |
| 7 | `CHUNK_RESULT` | 接收方 → 发起方 | 单块校验结果 |
| 8 | `ENTRY_COMPLETE` | 双向 | 单个文件结束 / 整文件校验结果 |
| 9 | `TASK_STATE` | 双向 | 状态通告（可与其他回复交错出现） |
| 10 | `CANCEL` | 双向 | 取消 |
| 11 | `ERROR` | 双向 | `{reason, message}`，随后关闭 |
| 12/13 | `PING` / `PONG` | 双向 | 保活 |
| 14/15 | `PAIR_PROOF` / `PAIR_RESULT` | 双向 | 配对证明与结果 |
| 16 | `PAIR_ACCEPTED` | 接收方 → 发起方 | 对端已批准配对，可开始证明交换 |

帧号是契约的一部分，三端各有一处断言钉住：Windows `tests/FileTransferProtocolTests.cs`、macOS `FileTransferProtocolTests.testFrameNumbersMatchWindowsNotGo`、Go `internal/filetransfer/v2_vectors_test.go` 的 `TestFrameNumbersMatchContract`。2026-12-14 修正过一处历史错误：Go 早期实现把 `CHUNK_DATA` 及之后的帧整体写成小一档（5/6/7/8…），导致 Linux 与 Windows/macOS 连 v1 都无法互通；现三端一律以本表为准。

`file-transfer/2` 的帧（`OFFER` 21、`OFFER_RESULT` 22、`MANIFEST_PART` 23、`MANIFEST_WINDOW_ACK` 24、`MANIFEST_END` 25）见 `06-direct-send-adr.md` §3.1，16–20 因已被 v1 配对帧占用而不复用。

### 4.1 `CHUNK_DATA` 负载

```
uint32 entry_index | uint32 chunk_index | uint32 data_length | sha256(32) | data
                                                             ↑ 共 44 字节头部
```

`sha256` 是该块**明文**的 SHA-256；接收方先校验再落盘。

---

## 5. Manifest

```json
{
  "protocol": "file-transfer/1",
  "transfer_id": "8f2c…",
  "source_device_id": "did:clipman:cert:…",
  "source_device_name": "DESKTOP-7F3A",
  "operation": "copy",
  "root_name": "项目资料",
  "layout": "single_root",
  "total_files": 12,
  "total_directories": 4,
  "total_bytes": 1288490188,
  "chunk_size": 4194304,
  "created_unix_ms": 1765000000000,
  "expires_unix_ms": 4102444800000,
  "manifest_digest": "<hex64>",
  "entries": [
    {"entry_id":"d1","relative_path":"项目资料","type":"directory"},
    {"entry_id":"d2","relative_path":"项目资料/空目录","type":"directory"},
    {"entry_id":"f1","relative_path":"项目资料/说明.txt","type":"file",
     "size":1234,"sha256":"<hex64>","modified_time":1764000000}
  ]
}
```

### 5.1 `layout`

- `single_root`：用户复制了**一个文件夹**。`entries[0]` 是根目录；接收方创建「任务目录/`root_name`」，其余条目落在其内部 → 粘贴得到该文件夹本身。
- `flat`：复制了多个顶层项目（或单个文件）。条目路径即顶层名称，接收方直接落在任务目录 → 粘贴得到这些项目本身，不额外套一层。

`relative_path` 规则：正向斜杠分隔、相对路径、不含盘符/`..`/空段/保留名/ADS/尾随点或空格；深度 ≤ 64，单段 ≤ 255 字节，总长 ≤ 4096 字符。

### 5.2 规范化摘要

```
line_i = i + 0x1F + relative_path + 0x1F + type + 0x1F + (is_dir ? "0" : size) + 0x1F + (is_dir ? "" : sha256)
manifest_digest = hex(SHA-256(join("\n", line_i)))
```

摘要**不包含** `transfer_id`、设备名、时间与计数器，只覆盖条目表。接收方在解析后立即重算比对；
被篡改的条目表会在任何文件数据到达前被拒绝。计数器另由校验规则核对。

### 5.3 接收方校验（顺序执行，任一项失败即拒绝）

1. `protocol` 必须为 `file-transfer/1`（否则 `unsupported_protocol`）。
2. `operation` 必须为 `copy`（`operation_not_supported`）。
3. `layout` 必须是 `flat`/`single_root`。
4. `chunk_size` 在 64 KiB–4 MiB。
5. 计数器非负；条目数 > 0，且不超过上限。
6. 未过期（`expires_unix_ms`）。
7. `root_name` 合法。
8. 逐条：路径合法、无大小写重复、目录不得带 size、文件必须有 64 位小写 hex 的 SHA-256。
9. 文件数/目录数/总字节与计数器一致。
10. 每个条目的父目录必须出现在条目表中（保证空目录可重建）。
11. 磁盘空间足够（接收方另加 64 MiB 余量）。
12. Manifest 的 `source_device_id` 必须等于 TLS 对端证书派生出的 `device_id`（防冒充）。

---

## 6. 分块与断点续传

- 块大小默认 **4 MiB**（可下调到 64 KiB）。
- `chunk_count = ceil(size / chunk_size)`；**0 字节文件仍算 1 个 0 长度块**。
- 接收方按条目把块写在 `…/<名称>.clipvault-part` 的目标偏移处；每块先校验 SHA-256 再写入。
- `MANIFEST_RESULT.received` 回传 `[{"entry":n,"chunks":[…]}]`，发送方跳过这些块。
- 接收方**以磁盘为准**恢复进度：`Resume` 根据 part 文件长度重算已收块，状态文件只作提示。因此
  崩溃在「写块」与「写状态」之间既不会丢失进度，也不会伪造进度。
- 整文件校验通过后才从 `.clipvault-part` 改名为最终名称（同卷重命名），并设置修改时间。

---

## 7. 任务状态

```
CREATED → MANIFEST_SENT → ACCEPTED → TRANSFERRING → VERIFYING → COMPLETED → CLIPBOARD_READY
   │            │             │            │             │
   ├→ FAILED    ├→ FAILED     ├→ PAUSED    ├→ PAUSED     ├→ FAILED
   ├→ CANCELLED ├→ CANCELLED  ├→ FAILED    ├→ FAILED     ├→ CANCELLED
   └→ EXPIRED   └→ EXPIRED    ├→ CANCELLED ├→ CANCELLED  └→ EXPIRED
                              └→ EXPIRED   └→ EXPIRED
```

约束（代码级 `CanTransition`，C# 与 Go 一致）：

- 禁止 `TRANSFERRING → COMPLETED`：**没有校验就不算完成**。
- 禁止 `COMPLETED → TRANSFERRING`。
- `CLIPBOARD_READY` 只能由 `COMPLETED` 进入；它是终态。
- 只有终态可以被清理器回收。

---

## 8. 默认参数

| 参数 | 默认 | 可配置 |
| --- | --- | --- |
| 分块大小 | 4 MiB | 协议内声明（接收方可下调） |
| 最大并发发送 | 2（1–4） | 是 |
| 缓存上限 | 5 GB（64 MB–1 TB） | 是 |
| 缓存保留 | 24 小时（1–8760） | 是 |
| 单任务最大文件数 | 10,000 | 否（协议常量） |
| 单文件最大 | 20 GB | 否 |
| 单任务最大字节 | 50 GB | 否 |
| 目录深度 | 64 | 否 |
| 单段名 | 255 字节 | 否 |
| 路径总长 | 4096 字符 | 否 |
| 配对窗口 | 60 秒 / 5 次尝试 | 否 |
| 监听端口 | 0（由系统分配，随后通告） | 是 |
| 连接/读写超时 | 30 秒 | 否 |

---

## 9. 一次完整传输（时序）

```
A                                        B
|-- TCP connect + TLS (client cert) ----->|
|-- HELLO{mode:transfer, device_id} ----->|
|<-- HELLO_ACK{ok, device_id} ------------|   B: 未配对 → 直接拒绝握手/HELLO
|-- MANIFEST ----------------------------->|   B: 校验、建任务目录、检查磁盘
|<-- MANIFEST_RESULT{accepted, received} -|
|<-- TASK_STATE{ACCEPTED} ----------------|
|-- CHUNK_DATA[0] ----------------------->|   校验块 → 写 part
|<-- CHUNK_RESULT{ok} --------------------|
|              …（仅发送缺失块）…          |
|-- ENTRY_COMPLETE ---------------------->|   整文件 SHA-256 → 改名
|<-- ENTRY_COMPLETE{ok} ------------------|
|              …（下一个文件）…            |
|<-- TASK_STATE{VERIFYING} ---------------|
|<-- TASK_STATE{COMPLETED} ---------------|   全部条目已校验
|-- (关闭)                                |
                                     B: 发布到剪贴板（CF_HDROP / file URL / uri-list）
```

发送方只有在收到 `COMPLETED` 后才报告成功。

---

## 10. 兼容规则

- 协议字符串包含版本；未来不兼容的变更必须新增 `file-transfer/2`，不得原地修改语义。
- 旧客户端不认识新字段时应忽略（Manifest 解析为宽松读取）。
- 未配对的旧客户端不会出现在发现列表里，也不会回应传输请求。
- `CHUNK_REQUEST` 已定义但本版不实现拉取；接收方对它的回应是 `pull_unsupported`（明确拒绝，不猜测）。

---

## 11. 共享测试向量

| 文件 | 内容 | 用途 |
| --- | --- | --- |
| `tools/file-transfer-vectors/manifest-basic.json` | 单根目录、空目录、中文名、0 字节文件 | 各端必须能解析、校验并通过摘要比对 |
| `tools/file-transfer-vectors/path-cases.json` | 合法/非法相对路径 + 稳定的拒绝原因 | 各端路径策略必须给出相同原因字符串 |

当前验证：C#（Windows 客户端测试）与 Go（Linux 后端测试）对上述向量**全部一致**。

## 9. `file-transfer/3` 指针

跨设备文件剪贴板（元数据先行公告 + 按需拉取）不再扩展本文，其帧号、字段、摘要格式、原因码与密码组合
全部冻结在 [12-file-transfer-3-contract-freeze.md](12-file-transfer-3-contract-freeze.md)。本文的 v1 契约保持
一字不变，两台只支持 v1 的设备行为与之前完全相同。

内容由AI生成

---
AIGC:
  Label: "1"
  ContentProducer: 001191340100MA8QP9WJ5400000
  ProduceID: 9058b363-44c5-41fd-8f36-67a1ac4cfce2:5b1ba9ca-ed2e-4c59-8015-4e002a4c3e0c
  ReservedCode1: ""
  ContentPropagator: 001191340100MA8QP9WJ5400000
  PropagateID: 9058b363-44c5-41fd-8f36-67a1ac4cfce2:5b1ba9ca-ed2e-4c59-8015-4e002a4c3e0c
  ReservedCode2: ""
---
