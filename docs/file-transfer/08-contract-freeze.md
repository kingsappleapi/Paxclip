# 契约冻结：`file-transfer/2`

- 状态：**已冻结**（2026-12-14）
- 载体：`tools/file-transfer-vectors/` 下的 JSON 与生成脚本，**不是**本文。本文只解释边界，数字以 JSON 为准。
- 适用：Windows（C#）、macOS（Swift），以及后续 Linux（Go）
- 下游：`06-direct-send-adr.md`（决策依据）、`01-protocol.md`（v1 基线，不得改动）

---

## 1. 为什么必须先把这一层做完

两端语言不同、编译器不同、没有共享代码，唯一能保证互操作的东西是**可执行的数据**。这份仓库过去只有 `manifest-basic.json` 与 `path-cases.json` 两份向量，v1 靠它们让 C# 与 Go 对齐；v2 若不先把向量造出来就分头开工，两个 Agent 会在 ADR 没写死的四件事上各走一边：

1. 摘要覆盖的是"扁平后的条目表"还是"逐窗口分别算"；
2. 条目序号跨窗口是否重置；
3. 窗口 ACK 是逐窗口回还是攒批；
4. 过期报价用 `expired` 还是 `offer_expired`。

这四条现在都已在向量里钉死（见 `stream-manifest-cases.json` 的 `window-split-invariant`、`digest-mismatch` 两例）。

---

## 2. 冻结项（任何一端不得单方面修改）

| 项 | 冻结内容 | 载体 |
| --- | --- | --- |
| 协议号 | `file-transfer/2`；v1 的 `file-transfer/1` 行为不变 | ADR §3.2 |
| 帧号与方向 | 21 `OFFER`→ / 22 `OFFER_RESULT`← / 23 `MANIFEST_PART`→ / 24 `MANIFEST_WINDOW_ACK`← / 25 `MANIFEST_END`→ | ADR §3.1 |
| `HELLO` 字段 | `protocol`、`mode`（`offer`）、`device_id`、`device_name`、`transfer_id`；`HELLO_ACK` 增加 `capabilities` 数组 | ADR §3.2 |
| `OFFER` 字段 | `transfer_id`、`operation`（固定 `copy`）、`payload`、`layout`、`root_name`、`top_level`（数组）、`entries_estimate`、`bytes_estimate`、`chunk_size`、`created_unix_ms`、`expires_unix_ms`；两个 `*_estimate` 允许 `null` | `offer-cases.json` 的 `defaults` |
| `payload` 枚举 | 只允许 `files`；缺失按 `files`；其他值 → `payload_not_supported` | `offer-cases.json` |
| 清单摘要 | `manifest-digest/2`：`<index> US <path> US <type> US <size> US <is_dir ? "" : modified_unix>`，行间 U+000A，SHA-256 小写十六进制；**序号在整张表内连续** | `stream-manifest-cases.json` 的 `digest_algorithm` |
| 分块帧 | `CHUNK_DATA` 44 字节头部（`entry|chunk|len|sha256`）与每块 SHA-256 校验不变 | `01-protocol.md §4.1` |
| 清单窗口 | ≤512 条目且 ≤1 MiB；逐窗口回 ACK | ADR-013 |
| 分片后缀 | `.clipvault-part`，v2 不新增后缀 | ADR-013 |
| 状态机 | 新增 `OFFERED`、`DECLINED`；`COMPLETED` 仅在 `delivery=direct` 时是终态 | ADR §3.7 |
| 限额 | 字节无人工上限；条目 200,000；块 4 MiB；路径沿用 v1 | ADR §3.8 |
| 超时 | 报价 60 秒 / 等待 120 秒 / 弹窗期每 15 秒 PING | ADR §3.7、ADR-009 |
| 发现 | TXT 增加 `cap=offer`，旧客户端忽略未知键 | ADR-001 |

## 3. 不冻结（两端各自实现，允许不同）

- 内部类型名、文件名、命名空间/模块划分。
- 线程模型、连接池、队列实现。
- 界面：WinForms 对话框 vs AppKit `NSAlert`/`NSOpenPanel`；文案可不同，但**含义**必须对应（三按钮、默认焦点在拒绝、显示 pin 前 8 位、"名称由对方自报"）。
- 可读 `message` 文案（`reason` 才是契约，`message` 只影响界面）。
- 本机任务状态文件的字段命名（`transfer-state.json` 只本机读，不参与互操作）。
- 日志格式。

## 4. `reason` 表（v2 新增部分）

| reason | 触发点 | 方向 | 是否终态 |
| --- | --- | --- | --- |
| `payload_not_supported` | OFFER 的 `payload` 不是 `files` | B → A | 不建任务 |
| `layout_not_supported` | `layout` 不在 `flat`/`single_root` | B → A | 不建任务 |
| `chunk_size_out_of_range` | 小于 64 KiB 或大于 4 MiB | B → A | 不建任务 |
| `offer_expired` | 收到时已过 `expires_unix_ms`（**不沿用 v1 的 `expired`**） | B → A | 不建任务 |
| `too_many_entries` | `entries_estimate` 超过 200,000 | B → A | 不建任务 |
| `user_declined` | 用户点「拒绝」 | B → A | `DECLINED` |
| `offer_timeout` | A 等满 120 秒 | A 侧 | `FAILED` |
| `too_many_offers` | 同设备 60 秒内第 4 次 | B → A | 不弹窗 |
| `busy` | 已有 2 个待决报价 | B → A | 不弹窗 |
| `device_id_mismatch` | `HELLO.device_id` 不等于 `DeviceIdFor(peerPin)` | 双向 | 握手期关闭 |
| `manifest_digest_mismatch` | `MANIFEST_END` 摘要不等于本地重算值 | B 侧 | `FAILED`，任何文件落盘前 |
| `chunk_before_declaration` | 收到未声明条目的块 | B 侧 | `FAILED`，协议错误 |
| `direct_send_unsupported` | 对端 `HELLO_ACK` 无 `capabilities` | A 侧 | `FAILED` |

路径类 reason（`blank_name`、`wrong_separator`、`path_traversal`、`absolute_path`、`empty_segment`、`alternate_data_stream`、`reserved_name`、`trailing_dot_or_space`、`illegal_character`、`segment_too_long`、`too_deep`、`too_long`）**全部复用** `src/FileTransferPathPolicy.cs` 与 `path-cases.json`，不新增同义词。

## 5. 验收：两端都必须过这四个文件

| 文件 | 覆盖 | 用途 |
| --- | --- | --- |
| `manifest-basic.json` | v1 清单解析与摘要 | **回归底线**：v2 改完不许让 v1 退化 |
| `path-cases.json` | 路径策略 34 例 | v1/v2 共用，reason 必须逐条一致 |
| `offer-cases.json` | 15 例报价校验 | v2 新增 |
| `stream-manifest-cases.json` | 9 例窗口/摘要/计数 | v2 新增 |

命令：

- Windows：`pwsh tests/Run-WindowsRegressionTests.ps1`
- macOS：`swift test --package-path ClipmanMac`（`ClipmanCoreTests` 里加载同一批 JSON）
- 向量自检（可选，用来确认 JSON 本人没被手改）：用 `gen-v2-vectors.ps1` 重新生成，`git diff --exit-code` 必须为空。

## 6. 分支与共享面归属

```
main
 └─ contract/file-transfer-v2   ← 只含 ADR-012/06/07/08 + 向量 + 生成脚本 + 02 平台状态勘误
      ├─ tag: contract-v2-freeze
      ├─ feature/direct-send-win    （只写 src/、tests/、locales/zh-CN.json 之外）
      └─ feature/direct-send-mac    （只写 ClipmanMac/）
```

- **共享面**（`docs/file-transfer/*`、`tools/file-transfer-vectors/*`）只有 contract 分支的 owner 可写。实现分支发现契约有歧义时：先回 contract 分支改向量 → 两端重跑 → 再 rebase 实现分支。
- 合并顺序按"先通过四份向量者先合"。**禁止**为迁就实现去改 JSON。

## 7. 已冻结但仍容易写错的四条运行时约定

1. **窗口 ACK 必须逐窗口回**：发送端靠它释放窗口内存，攒批会让发送端在大目录上失控。
2. **只接受已声明条目的块**：窗口外或未声明的 `entry_index` → `chunk_before_declaration`，不做"宽容处理"。
3. **滚动摘要比对在 `ENTRY_COMPLETE`**：晚于块落盘、早于 `*.clipvault-part` 改名；顺序颠倒会让半成品出现在最终文件名下。
4. **拒绝路径不建任何目录**：`OFFER_RESULT{accepted:false}` 之后 B 侧磁盘必须零变化（验收断言里有这一条）。
