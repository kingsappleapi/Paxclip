# Paxclip Server 中转契约（`/api/v2/relay/*`，M1.3）

- **状态**：已实现并测试（服务端 26 项、Windows 客户端 8 项、Kotlin 内核向量）。
- **上游**：[ADR-0002](../adr/0002-lan-direct-plus-e2ee-server-relay.md)、[ADR-0005](../adr/0005-envelope-encryption-for-server-relay.md)、
  [ADR-0007](../adr/0007-http11-relay-without-websockets.md)、[11 §3.5](11-cross-device-file-clipboard-audit-and-design.md)。
- **共享向量**：`tools/file-transfer-vectors/relay-envelope-cases.json`、`relay-chunk-cases.json`（由 `gen-v3-vectors.ps1` 生成，**不要手改**）。

## 1. 服务器职责边界

服务器是**盲转**：它只看到设备 ID、传输 ID、大小、TTL 和不透明密文。它不解密，也不解析文件名，
因此 `clipman_server.py` 不需要任何加密库依赖（Python 标准库足够）。

服务器负责且只负责：设备 ID 格式、配额、TTL、事件投递、签收即清。

## 2. 配置（`clipvault-server-settings.json`）

| 键 | 默认 | 说明 |
| --- | --- | --- |
| `RelayEnabled` | `false` | 总开关；关闭时所有 `/api/v2/relay/*` 返回 404，且不创建中转目录 |
| `RelayMaxTotalBytes` | `2147483648`（2 GB） | 中转区总占用上限（含信封、状态与事件日志） |
| `RelayDefaultTtlHours` | `24` | 默认保留期，`1`–`168` 之外的值会被夹取 |
| `RelayMaxChunkBytes` | `4194304`（4 MiB） | 单块上限；超出返回 413 |
| `RelayMaxEnvelopeBytes` | `65536` | 信封 JSON 上限 |
| `RelayEventsWaitMaxSeconds` | `25` | 长轮询最长阻塞秒数 |
| `RelaySweepIntervalSeconds` | `300` | 清理器最小间隔 |

`GET /api/v1/health` 新增只读字段：`RelayEnabled`、`RelayMaxTotalBytes`、`RelayDefaultTtlHours`、
`RelayMaxChunkBytes`、`RelayUsedBytes`。既有字段一字未改。

## 3. 存储布局

```
<DatabasePath 的父目录>/Relay/
├── relay-index.json          # 事件游标与上次清理时间
├── relay-events.jsonl        # 追加式事件日志（每行一个事件）
├── relay-pairing/<token>.json
└── <transfer_id>/
    ├── relay-envelope.json   # 原封不动的信封（含 wrapped_cek / encrypted_meta）
    ├── relay-state.json      # 服务端记账：发送者、目标、模式、TTL、签收、拉取请求
    └── chunks/<entry>/<index>.bin
```

与 `Databases/`、`.clipdb`、`ServerBackups/` 完全隔离，测试断言中转不会创建数据库目录。

## 4. 期望

### 4.1 提交信封

`POST /api/v2/relay/envelopes`（Bearer）

```json
{
  "transfer_id": "32 位小写十六进制",
  "clip_id": "必须等于 transfer_id",
  "sender_device_id": "did:clipman:cert:<32 hex>",
  "target_device_ids": ["did:clipman:cert:<32 hex>"],
  "recipients": [
    {"device_id": "…", "wrapped_cek_b64": "base64 32 字节", "ephemeral_pub_b64": "base64 SEC1 65 字节"}
  ],
  "encrypted_meta_b64": "base64(iv||ciphertext||tag)",
  "mode": "auto_cache | on_demand | manual",
  "total_bytes": 12345,
  "ttl_hours": 24
}
```

- 每个 `target_device_ids` 必须恰好对应一个 `recipients`，否则 400。
- 同一 `transfer_id` 重复提交：发送者相同 → 200 且 `AlreadyCreated=true`（幂等，不重复投递）；
  发送者不同 → 409。
- 200 响应：`{"TransferId","ExpiresUnixMs","Cursor","MaxChunkBytes","AlreadyCreated"}`。

### 4.2 事件

`GET /api/v2/relay/events?device_id=…&since=<cursor>&wait=<0..25>`

- 立刻返回该设备的事件；`wait>0` 时最多阻塞到超时，新事件到达即返回。
- 响应：`{"Cursor": n, "Events": [{"Cursor","Kind","TransferId","SenderDeviceId","DeviceId","Status","Reason","EnvelopeB64"}]}`
- `Kind`：`envelope`（有 `EnvelopeB64`）、`pull_requested`、`ack`、`cleared`。
- 事件按设备投递：非目标设备取不到该信封（测试覆盖）。

### 4.3 分块

| 方法 | 路径 | 谁可以调用 |
| --- | --- | --- |
| `PUT` | `/api/v2/relay/transfers/{id}/chunks/{entry}/{index}` | 只有发送者（`X-Paxclip-Device`） |
| `GET`/`HEAD` | 同上（加 `?device_id=`） | 发送者或目标设备 |

- `PUT` 幂等：同一槽位、同样字节 → 200 且 `Unchanged=true`；不同字节 → 覆盖。
- 超过 `RelayMaxChunkBytes` → 413；超过总配额 → 507。
- `GET` 返回 `application/octet-stream`，并带 `X-Paxclip-Relay-Chunk: <entry>/<index>`。

### 4.4 拉取、签收、取消

- `POST /api/v2/relay/transfers/{id}/pull` `{"device_id"}`：目标设备请求发送端上传；服务端向发送者投递 `pull_requested`。非目标 → 403。
- `POST /api/v2/relay/transfers/{id}/ack` `{"device_id","status":"completed|declined|cancelled"}`：
  记录后向双方投递 `ack`；所有目标都签收（或任一方 `cancelled`）→ **立即删除**该传输并投递 `cleared`。
- `DELETE /api/v2/relay/transfers/{id}`（`X-Paxclip-Device`）：发送者取消，立即删除并投递 `cleared`；非发送者 → 403。
- `GET /api/v2/relay/transfers/{id}?device_id=…`：给参与方看记账（含信封），用于续传。

### 4.5 跨网配对

- `POST /api/v2/relay/pairing`：生成一次性令牌，响应 `{Version,PairToken,ExpiresUnixMs,ServerHint,Owner,Claimed}`。
- `GET /api/v2/relay/pairing/{token}`：读回记录。
- `POST /api/v2/relay/pairing/{token}`：扫码端提交 `{device_id,device_name,cert_pin,public_key_b64,proof}`；
  已被别的设备占用 → 409；令牌过期 → 404。
- `proof` 由认领方用**自己的中转私钥**对该字符串签名（ECDSA P-256 / SHA-256）：
  `"paxclip-pair-v1|<pair_token>|<owner_cert_pin>|<claim_device_id>"`。持有方用记录里的
  `public_key_b64` 验证，验证通过才写入信任库；两端另需人工核对 8 位分组指纹。
- 配对码的二维码文本：`paxclip-pair://1/<base64url(JSON)>`，JSON 字段为
  `version, server_hint, device_id, device_name, public_key_b64, cert_pin, pair_token, expires_unix_ms`。

## 5. 清理

`relay_sweep_transfers` 按以下顺序执行，并由每个中转请求（受 `RelaySweepIntervalSeconds` 节流）触发：

1. 删除 `ExpiresUnixMs <= now` 的传输；
2. 若总占用仍超配额，按 `(ExpiresUnixMs, CreatedUnixMs)` 升序逐个删除最旧传输；
3. 修剪已删除传输且早于最长 TTL 的事件行。

## 6. 加密组合（客户端侧，服务器不参与）

- 内容密钥 `CEK`：每传输 32 字节随机。
- 每台目标设备：临时 P-256 密钥 + 目标**中转公钥** → ECDH → `SHA-256(Z)` → HKDF-SHA256
  (`salt=paxclip-relay-v1`, `info=paxclip-relay-kek-v1`) → 包裹 CEK（AES-256-CBC，零 IV，无填充）。
- 元数据：`HKDF(paxclip-relay-meta-enc-v1)` 加密（AES-256-CBC/PKCS7），
  tag = HMAC-SHA256(`meta-mac-v1`, IV‖密文)；`encrypted_meta_b64 = base64(IV‖密文‖tag)`。
- 分块：`HKDF(paxclip-relay-chunk-enc-v1)` 加密，tag = HMAC-SHA256(
  `chunk-mac-v1`, **UTF-8(AAD)‖IV‖密文**)，AAD = `paxclip-relay-chunk-v1|<transfer_id>|<entry>|<index>`；
  存储形态为 `IV‖密文‖tag`，把块搬到别的槽位会验证失败。

## 7. 撤销即时生效

撤销某台设备（`receive_allowed=false` 或从配对列表移除）后：

- 新的信封不再包含它的 `wrapped_cek`，服务器也无从伪造（它没有私钥）；
- 它用旧信封里的 `wrapped_cek` 也解不开**新**传输，因为每个传输的 CEK 与临时公钥都不同。

## 8. 明确边界与残余风险

- 中转不提供匿名性：服务器能看到「哪台设备向哪台设备发了多少字节、什么时候」，但看不到内容。
- 服务器被完全攻破时，攻击者得到的是密文与配额记账；没有设备私钥无法解密。
- 首版没有实现「撤销后立即清除服务器上尚未被取走的旧块」之外的吊销名单；
  被撤销设备仍可能下载**撤销前**已公告给它的传输（它本来就有权拿到）。
- 跨网配对依赖服务器可用；离线时只有局域网路径可用，这是设计取舍。

内容由AI生成

---
AIGC:
  Label: "1"
  ContentProducer: 001191340100MA8QP9WJ5400000
  ProduceID: 8fe69da6-7f46-4239-bc06-930192480142:a84d10eb-4cfb-4d8f-878c-e0c2769073f2
  ReservedCode1: ""
  ContentPropagator: 001191340100MA8QP9WJ5400000
  PropagateID: 8fe69da6-7f46-4239-bc06-930192480142:a84d10eb-4cfb-4d8f-878c-e0c2769073f2
  ReservedCode2: ""
---
