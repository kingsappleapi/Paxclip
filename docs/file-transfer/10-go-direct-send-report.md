# Linux（Go）直传实现报告

- 日期：2026-12-14
- 范围：`ClipmanLinuxBackend/internal/filetransfer` 的 `file-transfer/2` 内核、收发会话、服务接线与后端 RPC
- 依据：`06-direct-send-adr.md`（线缆契约、ADR-002…ADR-013）、`08-contract-freeze.md`、`tools/file-transfer-vectors/`
- 结论：**契约已闭合**。Go 侧能读写同一批共享向量，能与 Windows/macOS 互发直传；GTK 界面尚未接线

---

## 1. 本轮新增与改动

| 文件 | 作用 |
| --- | --- |
| `protocol_v2.go` | `file-transfer/2` 常量：协议串、`mode:"offer"`、能力集、`MaximumEntriesV2=200000`、窗口 512 条 / 1 MiB、报价 60 s / 等待 120 s、队列 2 条 / 3 次 60 s、磁盘余量 256 MiB / 复查 64 MiB |
| `offer.go` | `Offer` 模型与 `Validate`，拒绝顺序严格按 ADR §3.3：payload → layout → root_name → top_level → chunk_size → entries_estimate → 过期 → 磁盘 |
| `offerqueue.go` | `OfferQueue`（在途 ≤2、单设备 3 次/分）与 `SessionGrants`（未配对开关的「本次会话」授权，内存态、随报价 TTL 过期） |
| `streammanifest.go` | `StreamEntry`（目录不带 size / mtime，零字节文件仍带 `size:0`）、`ManifestWindow`/`ManifestEnd`/`WindowAck`、接收端 `StreamIndex`、`manifest-digest/2` |
| `streamspill.go` | stat-only 扫描计划 `PlanDirectSend`、发送端条目表（4096 条以内驻内存，超出转 JSONL 临时目录）、窗口阅读器、`EntryIDFor` |
| `directwriter.go` | 直写落盘：落点保留（` (2)`）、part 后缀、断点按块对齐回读重算滚动哈希、整文件摘要与大小双校验后 `rename`、`CheckSpace` 三段式 |
| `disk_unix.go` / `disk_other.go` | `AvailableBytes`：Linux/macOS 用 `statfs`，其他平台返回「未知」让磁盘门槛放行（仅为让 `go test` 能在 Windows 上跑） |
| `pendingparts.go` | `file-transfer-pending.json` 台账：按 `transfer_id` 查找、保留期清扫、清空时删 part |
| `offersender.go` | `SendDirectOffer`：HELLO v2 → 校验 capability / `device_id` → `OFFER` → `OFFER_RESULT` → 每窗一 ack → 末尾 `MANIFEST_END` → 等 `TASK_STATE COMPLETED` |
| `offerreceiver.go` | `ReceiveDirectOffer`：HELLO_ACK（带能力集）→ 校验报价 → 保存提示 → 落点 → `OFFER_RESULT` → 窗口/分块/END 全流程；失败时把 part 交给调用方记账 |
| `service_v2.go` | `QueueDirectSend`、`handleOffer`（未配对开关、会话授权、队列准入、活动/历史、台账清扫）、`OnOffer`、`PendingParts`/`ClearPendingParts` |
| `frames.go` | **帧表修正**：1–16 对齐 `FileTransferFrames.cs`，新增 21–25；补 `PING`/`PONG`、`PAIR_ACCEPTED` 常量，`HelloAck` 增 `capabilities` |
| `state.go` | 新增 `OFFERED`/`DECLINED`、`CanTransitionV2(from,to,delivery)`、`IsTerminalV2`：直传下 `COMPLETED` 即终态 |
| `service.go` | `Settings.AllowUnpairedOffers`/`UnpairedHintShown`、`Activity.Delivery`、服务持有队列/授权/台账、入站协议分流、`Status()` 增字段 |
| `cmd/clipman-gui-backend/filetransfer_rpc.go` | `filetransfer_send_direct`、`filetransfer_offer_decision`、`filetransfer_pending_parts`、`filetransfer_clear_pending`、`allow_unpaired_offers` 设置、`offer_request` 事件 |

## 2. 与 ADR 的逐条对照

| ADR | 要求 | Go 侧落点 |
| --- | --- | --- |
| 002 报价门 | `OFFER_RESULT{accepted:true}` 之前不动磁盘 | `ReceiveDirectOffer` 先 `refuse/accept`，`NewDirectWriter` 在写回接受之后才创建 |
| 003 stat-only | 报价只 stat、不 hash；清单窗口化 | `PlanDirectSend` 只 `Lstat`；窗口 ≤512 条且 ≤1 MiB（预算 1 MiB−4 KiB） |
| 003 落盘 | 大目录条目表与内存无关 | 发送端 >4096 条转 `paxclip-sender-*/rows.jsonl`，窗口与摘要都流式读回 |
| 004 直写 | part 文件、滚动哈希、`source_changed` | `DirectWriter` 全流程；发送端用 stat 快照比对大小与 mtime |
| 005 磁盘 | 接受时估量、每 64 MiB 复查、END 精确检查 | `CheckSpace(estimate)` / `CheckSpace(remaining,false)` / `CheckSpace(total-received,true)` |
| 006 落点 | 不合并进已存在目录；同 `transfer_id` 续传复用 | `ReserveRoot` 追加 ` (2)`；`resolveLanding` 用台账记录的同目录 |
| 007 未配对 | 默认关闭，开启后「本次会话」授权 | `AllowUnpairedOffers`（默认 false）+ `SessionGrants`（10 分钟，关闭开关即清空） |
| 008 状态 | 直传 `COMPLETED` 即终态，`DECLINED` 独立 | `CanTransitionV2` / `IsTerminalV2`；活动状态含 `OFFERED`/`DECLINED` |
| 009 过期 | 报价 60 s、等待 120 s、在途 2、限速 3/分 | 常量 + `OfferQueue.TryBegin` + bridge 60 s 决策超时 |
| 010 续传 | 同目录续传、换目录明示、保留期清扫 | 台账 `Find` + `OfferRequest.Previous`（界面据此提示）+ `Sweep` |
| 011 身份 | `hello.device_id` 必须由证书推导 | 发送端校验 `HelloAck.device_id`，接收端校验后直接拒绝 |
| 012 开关 | 默认关、不预勾选、一次性提示 | 设置字段与 RPC 已备；提示文案的展示在 GTK 侧（未接） |
| 013 帧号 | 21–25，不复用 16–20 | `frames.go` 与三端测试一致 |

## 3. 测试

- `v2_vectors_test.go`
  - `TestFrameNumbersMatchContract`：21 个帧号逐一比对契约值。
  - `TestOfferVectors`：消费 `offer-cases.json` 15 条（含 traversal 先于 wrong_separator）。
  - `TestStreamManifestVectors`：消费 `stream-manifest-cases.json` 9 条，含跨窗口去重、父目录缺失、摘要不符、计数不符、零字节。
  - `TestWindowsStayInsideTheContract`：1200 条 → 多窗口，逐窗断言 ≤512 条、≤1 MiB、窗口号连续。
  - `TestSpilledTableMatchesMemory`：4 条阈值触发落盘后摘要、计数、条目数与内存表逐字节一致。
- `directsend_test.go`
  - `TestDirectSendLandsInChosenFolder`：三文件（含 0 字节、嵌套目录）跨块传输，落在 `选择目录/选区名`，无残留 part，收发两侧活动均 `COMPLETED`，台账为空。
  - `TestDirectSendDeclinedLeavesNothing`：拒收后发送端 `DECLINED`，目标目录 0 条目。
  - `TestUnpairedOfferIsRefusedBeforeThePrompt`：未配对设备收到 `HELLO_ACK{ok:false, pair_required}`，且保存提示从未弹出。
  - `TestDirectWriterResumesFromPartFile`：写到一半换新会话，回读续传偏移 = 块边界，续传后整文件摘要一致。
  - `TestPendingPartsLedgerRoundTrip`：台账跨进程重载、按保留期清扫并删除 part。
- 全量：`go test ./...` 全绿（含 `cmd/clipman-gui-backend`、`syncengine` 等既有包）。

## 4. 已知边界（诚实记录）

1. **接收端条目索引仍在内存**：`StreamIndex` 持有 200,000 条 `StreamEntry`，约几十 MB。Windows 侧已做 `entries.jsonl` + `offsets.bin` + `slots.bin`，Go 侧尚未跟进；条目上限仍是 200,000，未抬高。
2. **GTK 界面未接线**：`offer_request` 事件、`filetransfer_offer_decision`、`filetransfer_send_direct` 都已在 RPC 就绪，`clipman.py` 目前只处理 `publish`/`pair_request`/`devices`/`activity`，未知 kind 会被安全忽略，但用户看不到保存对话框，也没有直传入口。
3. **未做实机跨主机验证**：所有测试走 127.0.0.1 回环；真实局域网、防火墙、mDNS 与 Nautilus 人工粘贴仍待补。
4. **回落策略**：对端 `HELLO_ACK` 不含 `offer` 能力时返回 `direct_send_unsupported`，不静默改走 v1 剪贴板路径（与 Windows/macOS 行为一致，由界面提示用户）。

## 5. 复现

```
cd ClipmanLinuxBackend
go vet ./...
go test ./internal/filetransfer/ -run "TestFrameNumbers|TestOfferVectors|TestStreamManifestVectors|TestWindowsStay|TestSpilled|TestDirect|TestUnpaired|TestPendingParts" -count=1 -v
go test ./... -count=1
```