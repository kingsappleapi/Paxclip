# 直传（Direct Send）决策记录

- 状态：**已决策，Windows、macOS 与 Linux(Go) 已实现**（2026-12-14 更新；Windows 发送入口已接入，Linux 侧 Go 内核与 RPC 已接通，界面待接，见「实现状态」）
- 决策日期：2026-12-14
- 范围：Windows（C#）、macOS（Swift）、Linux（Go）三端同一契约；Android / iOS 另行排期
- 权威前提：`01-protocol.md`（`file-transfer/1`）继续有效且**行为不改**；本文只描述新增的 `file-transfer/2` 直传模式
- 术语：见 `07-glossary.md`

---

## 0. 决策摘要

| ADR | 决策 | 一句话理由 |
| --- | --- | --- |
| 001 | 直传是独立模式 `file-transfer/2`，v1 自动路径保持原样 | 不动已通过测试的语义，比"就地改造"回归面小 |
| 002 | 两阶段：先发**报价**，接收方点「保存」后才开始传输 | 这是 feiq 的核心契约：接受即开始，在此之前不传一个字节 |
| 003 | 报价用 **stat 快照**，不用全量 SHA-256 预扫描；清单改为**窗口化流式**边扫边发 | 500 GB 目录若先哈希再报价，用户体验与需求直接冲突 |
| 004 | 整文件完整性改为「发送时滚动哈希 + 接收时同步滚动哈希 + 续传回读前缀」 | 放弃预哈希后仍需端到端校验的手段 |
| 005 | 取消单文件/单任务字节上限，仅受卷剩余空间与协议寻址限制（约 16 PiB） | "不限制文件大小"是明确需求；旧上限是自设常量而非物理限制 |
| 006 | 「保存」= **另存为到用户选定目录并直接落盘**，不进剪贴板缓存 | 5 GB 缓存配额 + 24 小时保留期容不下"不限制" |
| 007 | 允许未配对设备直传，点「保存」即**本次会话授权** | feiq 的典型对象就是局域网里的陌生同事 |
| 008 | 显式发送（`发送到设备…`）与自动跟随剪贴板彻底分离 | 直传要有"我选目标"的动作，自动同步不是它 |
| 009 | 报价有 60 秒有效期、最多 2 个待决、同设备 60 秒内最多 3 次弹窗 | 陌生投递面打开后，骚扰面同时打开 |
| 010 | 续传落点必须与首次目标目录一致，否则从头开始 | part 文件在用户目录里，跨目录"续传"没有意义 |
| 011 | 加固：HELLO 的 `device_id` 必须由对端证书 pin 派生 | 现有 v1 只比对清单来源，不比对证书，可被已配对设备冒名 |
| 012 | 四项交互与文案补充决定：首启引导、弹窗第三按钮、直传只做文件、条目超限给压缩建议 | 拷问后已拍板，避免实现时各自发挥 |

---

## 1. 问题陈述：需求与现有实现的五处硬冲突

需求原文：*类似 feiq 的直传，不限制文件大小，A 发给 B，B 点保存后才开始传输。*

对照现有代码，有四处设计决定必须改，一处必须扩：

1. **不存在"接受"这一步。** 接收端读完清单、建好任务目录，就直接回 `accepted: true` 并开始接收块（`src/FileTransferReceiverSession.cs:90-120`）。"点保存才开始"是往状态机里插一道**人工门**，且门后面还要能取消、能超时、能排队。
2. **清单强制预先全量哈希。** `manifest_digest` 覆盖整张条目表，每个文件条目必须带 64 位 SHA-256（`src/FileTransferManifestRules.cs:124-129`），摘要算法见 `01-protocol.md §5.2`。因此 A 必须**先读完所有文件内容**才能报价。500 GB 机械盘上的目录，报价前要等十几分钟到几十分钟——与"点保存就传"直接矛盾。
3. **上限写死在协议常量里。** `MaximumFileBytes = 20 GB`、`MaximumTransferBytes = 50 GB`、`MaximumFiles = 10000`、`MaximumEntries = 20000`（`src/FileTransferProtocol.cs:75-80`）。这三个数字当初的用途是给磁盘检查与缓存配额兜底，不是物理限制。
4. **陌生设备在 TLS 握手阶段就被拒。** `src/FileTransferEndpoint.cs:295-304` 只认 `paired-devices.json` 里的 pin。而 feiq 的落点恰恰是"不认识但同一局域网"的人。
5. **缓存只有 5 GB / 24 小时保留**，配额回收会删文件（`src/FileTransferCache.cs`）。大文件若继续走"收下 → 进剪贴板 → 用户粘贴"，不是装不下就是被清理器吃掉。

---

## 2. ADR 明细

### ADR-001 直传是独立模式 `file-transfer/2`

**状态**：已决策

**背景**：仓库已有 Windows 与 Linux(Go) 两个实现通过共享测试向量；v1 语义（自动接收、清单预校验、进剪贴板）是已测资产。就地改造会让两条路径互相污染，且旧客户端的行为无法预测。

**决策**

- `HELLO.protocol = "file-transfer/2"`，`mode = "offer"`；新接收端**同时**接受 `file-transfer/1`（走原样 v1 代码路径）与 `file-transfer/2`。
- v1 的帧 1–15 语义一字不改；v2 只新增帧 21–25（16–20 在 v1 已被 `PAIR_ACCEPTED` 与配对结果占用，v2 不得复用）。
- 旧接收端收到 `protocol: file-transfer/2` 会在 `FileTransferHello.FromJson` 直接返回 `unsupported_protocol`（`src/FileTransferSession.cs:143-148`），即**握手期干净拒绝**，不会产生半个任务目录。
- 新发送端向旧设备直传时会看到 `unsupported_protocol`，映射为可读提示"对方版本不支持直传"。
- mDNS TXT 增加 `cap=offer`；旧客户端忽略未知键。发送端选路顺序：TXT 声明 `cap=offer` → 尝试 v2；无声明或 v2 被拒 → 仅提示，**不静默降级为 v1 自动接收**（降级会把"用户没点保存"变成"已经在传"）。

**被否决**

- 复用 `file-transfer/1` 加 `mode: "offer"`：旧接收端会先回 `HELLO_ACK{ok}`，再在等清单时读到 OFFER 而报 `manifest_missing`，双方状态不一致，日志难读。
- 改造 v1 让所有设备都先报价：破坏"自动同步剪贴板文件"这一既有卖点（用户复制文件后对方立刻收到，无人工步骤）。

**后果**：两套接收路径并存，需要共同覆盖回归测试；协议文档需新增一节 v2。

---

### ADR-002 两阶段：报价 → 保存 → 传输

**状态**：已决策

**决策**

1. A 连接并 `HELLO{protocol:file-transfer/2, mode:"offer"}`。
2. B 回 `HELLO_ACK{ok:true, capabilities:["offer","direct-save","stream-manifest"]}`（不表示接受，只表示"我听懂你要报价"）。
3. A 发 `OFFER`（帧 21）：顶层名称、布局、条目数估算、字节数估算、分块大小、有效期。
4. B 弹窗（三按钮，见 ADR-012.2）：「保存」或「保存并打开文件夹」→ 选择落点目录 → `OFFER_RESULT{accepted:true}`；「拒绝」→ `{accepted:false, reason:"user_declined"}` 并关闭连接。两个接受按钮的唯一差别是**完成后是否自动打开落点文件夹**，协议上没有任何区别。
5. 只有收到 `accepted:true` 之后，A 才允许发送清单窗口与任何 `CHUNK_DATA`。

**不变量（必须写进测试）**：B 未回 `OFFER_RESULT{accepted:true}` 之前，A 侧 `bytes_sent` 恒为 0；B 侧磁盘上不得出现任何 `.clipvault-part`。

**被否决**

- 把"接受"塞进现有 `MANIFEST_RESULT`：清单已经意味着扫描完成，门就装错了位置。
- 用系统通知/托盘气泡代替模态弹窗：报价是一个**需要选择的动作**，4 个按钮（保存/拒绝/保存并打开/暂停接收）在气泡里放不下。

**后果**：新增 `OFFERED`、`DECLINED` 两个状态与一份弹窗；发送端要多一个"等待人工"的阻塞段（见 §3.6 超时）。

---

### ADR-003 报价只用 stat 快照；清单窗口化流式

**状态**：已决策

**背景**：需求要"点保存就传"，报价就必须在**秒级**给出；而 v1 清单要求逐文件 SHA-256。二者不能同时成立。

**决策**

- 报价阶段的扫描**只做 `stat`**：文件名、类型、大小、修改时间、条目数。绝不读取内容。
- 报价`bytes_estimate` 允许为 `null`（权限不足的子树、网络盘延迟过高时），UI 显示"大小未知"。
- 接受后，发送端**按目录深度优先遍历**，每攒够一个**窗口**（默认 ≤ 512 条目 且 ≤ 1 MiB JSON（控制帧上限，ADR-013））就发 `MANIFEST_PART`，随即推送该窗口内文件的块，再发下一个窗口。
- 接收端每窗口回 `MANIFEST_WINDOW_ACK`（帧 19），带该窗口内"已收块"清单，使发送端能立刻跳过续传块，而**不必等全表扫完**。
- 最后一个窗口后发 `MANIFEST_END`（帧 20）：精确 `total_files` / `total_directories` / `total_bytes` / `windows` / `manifest_digest`。接收端在此刻做 v1 同款计数一致性校验。
- 条目表**只追加**：父目录必须先于子项声明（沿用 v1 的 `parent_directory_missing` 规则，`src/FileTransferManifestRules.cs:147-160`）。窗口内出现未声明父目录 → `parent_directory_missing`，立即中止。

**内存与条目数上限（诚实边界）**

"不限制文件大小"已满足；"不限制文件数量"**不是本次目标**，理由是重复路径检测与续传查询需要常驻索引：

- 接收端的条目索引**落到磁盘**：`entries.jsonl` 追加式行文件 + `offsets.bin`（每行 8 字节小端偏移，支持按序号随机读）+ `slots.bin`（定长哈希槽，回答"这个路径已声明过吗"），内存只剩计数器，不再随条目数线性增长。临时目录在会话结束时删除。
- 发送端的条目索引**同样落到磁盘**（`src/FileTransferStreamSpill.cs`）：扫描先把行留在内存，超过阈值（默认 4096 条）时整表搬到临时目录，此后逐行追加；绝对源路径随行一起写（`source` 列），因此不再需要 `entry.Index → 路径` 的常驻字典。窗口改为**按需生成**（`FileTransferStreamWindowReader`，一次只持有一个窗口），`manifest-digest/2` 也改为流式哈希，收发两侧共用 `FileTransferManifestDigest`。整棵树的常驻内存与条目数无关。进程被杀死则会留下临时表，下次落盘时顺手清掉超过 7 天的兄弟目录。
- 条目数上限**仍是 200,000**：卡点现在是协议常量与接收端槽表容量，而不是内存。超出返回 `too_many_entries` 并在报价阶段就拒绝（A 的 stat 扫描已知条目数）。放开百万级只需抬高 `MaximumEntriesV2` 并同步放大 `slots.bin` 容量（≈ 2×条目数 × 16 字节），这属于另一次改造。
- 拒绝文案必须给出两条可行绕路（ADR-012.4）：**先压缩再传**，或**分批发送**（例如按子目录拆成多次上报价）。`too_many_entries` 与 `too_many_files` 共用同一段文案骨架，只替换数量。

**被否决**

- 保持全量预扫描：500 GB 目录在报价前要等整树读完，需求不成立。
- 报价阶段不估算、接受后才开始遍历：用户看不到"这东西多大"，磁盘不足的拒绝只能发生在传输中。
- 窗口大小做成可协商字段：协商意味着接收端可以放大窗口把发送端内存打爆；由发送端单向决定并在 `MANIFEST_PART` 里体现即可。

**后果**：发送端从"先建清单再发"改为"边遍历边发"，`FileTransferScanner` 的双趟逻辑（先哈希后读取）被拆成单趟；`source_changed` 的语义降级（见 ADR-004）。

---

### ADR-004 完整性：滚动哈希替代预哈希

**状态**：已决策

**背景**：没有预扫描就没有"文件内容的权威摘要"。若只保留每块 SHA-256（`01-protocol.md §4.1`），传输层损坏能发现，但**"磁盘前半段写坏了"或"发送方读到的内容与声明不符"发现不了**。

**决策**

- 发送端在发送某文件的过程中，对该文件**实际读出的字节**计算滚动 SHA-256；在 `ENTRY_COMPLETE` 里带上该摘要与总长度。
- 接收端在写入 part 文件的同时，对**顺序写入的字节**计算滚动 SHA-256；收到 `ENTRY_COMPLETE` 时与本机滚动值比对，不一致 → `file_digest_mismatch`，删除 part，任务失败（与 v1 同一 reason，消息不变）。
- 因此整文件校验依然是端到端的：任何一段被篡改或写坏，两侧滚动值必然不同。
- **续传时前缀回读**：续传前必须把已有 part 文件从头顺序读一遍重建滚动值（并对未对齐的尾部截断到最后一块边界）。成本 = 已收字节的一次读放大，只在续传时发生。
- `source_changed` 从"整文件哈希不符"降级为"**长度或修改时间与报价时的 stat 快照不符**"，在 `ENTRY_COMPLETE` 与读取每块前各校验一次。这正是 feiq 类工具的既有精度。

**被否决**

- 接受后先哈希再传（把预扫描挪到门后）：B 点完保存要对着 0% 进度条再等十分钟，比不弹窗更糟。
- 只保留分块校验：无法防御"发送端内容已变"与"接收端落盘损坏"。
- 接收端在 `ENTRY_COMPLETE` 时重新整文件读一遍计算摘要：1 TB 文件要再读一遍，与传输时长同量级；滚动哈希是零额外 I/O 的同效果方案。

**后果**：`ENTRY_COMPLETE` 负载新增 `sha256`、`size`、`modified_unix` 三个字段（v1 帧语义不变，v1 路径不带这些字段时按旧逻辑处理）。

---

### ADR-005 取消字节上限，只留物理与寻址边界

**状态**：已决策

**决策**

- 删除直传路径上的 `MaximumFileBytes` / `MaximumTransferBytes` 检查。v1 路径保留这两个上限（它的落点是缓存，配额本来就小）。
- 协议寻址上限：`chunk_index` 为 uint32、块 4 MiB → 单文件约 `(2^32-1) × 2^22 ≈ 2^54 B ≈ 16 PiB`。**这不是需要攻克的限制**，超过它的文件受卷与文件系统限制更早失败；文档里如实写出这个数，而不是写"无限"。
- 偏移一律用 `long`（.NET Framework 4.x 的 `FileStream.Seek` 即 `long`），`total_bytes` 用 `long`。**禁止**任何 `int` 累加字节数的写法（现有代码里若存在，实现时一并改掉）。
- 磁盘检查改为**三段**：报价接受时按 `bytes_estimate` 检查目标卷（保留 256 MiB 余量，估算为 `null` 时跳过）；传输中每 64 MiB 复查一次；`MANIFEST_END` 拿到精确 `total_bytes` 后再校验一次。不足即 `no_disk_space`，保留 part 供续传。

**被否决**

- 保留 20 GB/50 GB 上限只把数字调大：需求是"不限制"，留一个任意数字等于留一个将来又要吵的坑。
- 用 `MaximumFileBytes = long.MaxValue` 假装无限制：会绕过真实的空间检查。

**后果**：用户把 300 GB 扔进来时，唯一的拒绝理由是"目标盘装不下"，而不是 Paxclip 自己的常量——这就是需求想要的语义。

---

### ADR-006 「保存」= 另存为并直接落盘

**状态**：已决策

**决策**

- 弹窗按钮语义：**「保存」→ 目标路径选择 → 开始传输**。会话结束后文件就在用户选的位置，**不进剪贴板缓存**（`FileTransferCache` 完全不参与直传路径），也**不自动写剪贴板**。
- 「保存并打开文件夹」（ADR-012.2）：与「保存」走完全相同的路径与协议，唯一差别是**传输到达 `COMPLETED` 后**打开资源管理器并定位到落点。传输中、校验中都不打开——不让用户对着 `*.clipvault-part` 操作。
- 单文件报价 → 走"另存为"（带文件名）；单根目录或多顶层项 → 走"选择文件夹"，落点 = `<选定目录>/<root_name>`。
- 根名冲突：**不合并、不覆盖**。若 `<选定目录>/<root_name>` 已存在，追加 ` (2)`、` (3)`…，并在对话框里显示最终落点全路径，让用户当场看见。
- 直传任务的终态是 `COMPLETED`（**不是** `CLIPBOARD_READY`）。任务记录新增 `delivery: "clipboard" | "direct"` 维度，`IsTerminal` 按 delivery 判定（`src/FileTransferStates.cs:76-82`）。
- 失败/取消留下的 `*.clipvault-part` 记入 `file-transfer-pending.json`，保留期内可续传，过期由清理器删除；「活动」窗口提供"清理未完成的分片"。

**被否决**

- 仍进缓存再让用户另存：等于把 5 GB 配额、24 小时保留期、剪贴板引用保护三套机制都搬到大文件上，收益为零。
- 覆盖同名目录：用户目录里合并进一批陌生文件是数据事故，不提供。

**后果**：接收端需要一个新的 writer（直接写用户卷、自己管 part 与目录创建），`FileTransferReceiver` 只服务 v1 缓存路径。

**已知坑（实现必须处理）**：Windows 传统 API 的 260 字符路径限制。直写一律用 `\\?\` 前缀的绝对路径（.NET Framework 支持），并在保存对话框里对超长落点给出提示，否则用户会在 200 层目录里收到一个无法解释的 `UnauthorizedAccessException`。

---

### ADR-007 未配对直传：点「保存」= 本次会话授权

**状态**：已决策

**决策**

- 新设置 `FileTransferAllowUnpairedOffers`，**默认关闭**。关闭时行为与今天完全一致（未配对在握手期被拒）。
- 打开后，未配对设备的 `HELLO{protocol:2, mode:"offer"}` 允许完成 TLS 握手，**仅当**客户端证书自洽且 `HELLO.device_id == DeviceIdFor(peerPin)`（见 ADR-011）。
- 服务端用 pin 校验代替 CA 链（`SslStream` 的自定义校验回调里接受"任意自签证书但必须与本次 HELLO 的 pin 一致"），即 **TOFU-per-session**：本次连接内固定该证书，连接结束即丢弃。
- 授权**只存在内存**（`FileTransferSessionGrant`：pin → 到期时间），不写入 `paired-devices.json`，不产生"已信任"的持久状态。下次连接重新弹窗。
- 弹窗必须显示：对方自报名称（明确标注"名称由对方自报"）、IP、**证书 pin 前 8 位**、顶层名称、条目数与大小估算、"未配对设备"标记。默认焦点在「拒绝」。
- 拒绝后不回传任何本机信息，`OFFER_RESULT` 只含 `accepted:false` 与稳定 `reason`。

**被否决**

- 一律要求先配对：局域网临时传一个大文件要先去对端配一次对，与 feiq 的使用节奏背道而驰（配对窗口仅 60 秒，人不在场就做不成）。
- 一次接受即永久信任：陌生投递面必须每次可见，否则等于把配对模型废掉却不告诉用户。
- 用一次性口令代替弹窗：多一道人工，且 6 位码线下转述的成本高于"看一眼 IP 再点保存"。

**后果**：`FileTransferEndpoint.PeerAllowed` 的判断要按"已配对 / 允许未配对 / 无"三分支重写；安全模型文档（`02-design-and-platforms.md §5`）需要新增一节威胁表，不能只在 ADR 里留一句。首次启动会有一条一次性提示（ADR-012.1），但**不改变默认值**。

---

### ADR-008 显式发送与自动跟随剪贴板分离

**状态**：已决策

**决策**

- **自动跟随剪贴板**（现有行为，`ClipmanApplicationContext` 的文件分支）只走 v1：已配对设备、自动接收、进缓存、进剪贴板，上限不变。
- **直传**只能是显式动作：历史条目右键「发送到设备…」、文件拖到「设备」窗口、CLI（后续）。发送前必须选目标设备。
- 直传**只做文件**（ADR-012.3）：源只能是文件或目录选区；文本负载（v1 的 `payload:"text"` 概念）不进入直传。`OFFER` 若声明 `payload:"text"` → `payload_not_supported`，文本走既有剪贴板同步。
- 直传的源可以是"剪贴板里刚复制的文件"，也可以是历史里的文件条目；但**选择目标是人的决定**，不做"复制即自动报价"。

**被否决**

- 让自动路径也先报价：复制文件是高频动作，每次都弹一次窗等于把功能做成骚扰器。

**后果**：`FileTransferService` 增加 `QueueDirectSend(files, deviceId)` 入口与"待报价任务"队列；UI 增加一个设备选择步骤。

---

### ADR-009 报价的过期、并发、频率

**状态**：已决策

**决策**

| 项 | 值 | 行为 |
| --- | --- | --- |
| 报价有效期 | 60 秒 | 超时 → 弹窗自动关闭，`OFFER_RESULT{accepted:false, reason:"offer_expired"}` |
| 待决报价 | 最多 2 个 | 第 3 个直接 `busy`，不排队、不弹窗 |
| 同设备频率 | 60 秒内最多 3 次 | 超出 `too_many_offers`，静默拒绝（不弹窗、不记历史噪音） |
| 拒绝后重试 | 允许，计入频率 | 与上一条同源 |
| 发送端等待超时 | 120 秒 | 覆盖"用户离开座位"；期间不取消连接，仅报 `offer_timeout` |
| 弹窗期间保活 | 接收端每 15 秒 `PING` | 避免 30 秒读写超时（`DefaultTimeoutMilliseconds = 30000`）把自动关闭当断线 |

**被否决**：无限期等待（拿着 socket 占住 2 个入站会话槽）；排队弹窗（用户回来面对 5 个窗口）。

**后果**：`FileTransferEndpoint` 里的 `activeSessions`/`MaximumInboundSessions = 2` 语义需要明确注释：**报价等待期也算会话**，这是"最多 2 个待决"的技术成因。

---

### ADR-010 续传落点必须一致

**状态**：已决策

**决策**

- 任务目录的等价物是"**目标目录 + transfer_id + 根名**"。`transfer-state.json` 记录落点绝对路径与卷序列号。
- 再次报价时若该 `transfer_id` 存在在保留期内的记录，且用户选择**同一个落点目录** → 走续传（回读前缀重建滚动值、`MANIFEST_WINDOW_ACK` 回传已收块）。
- 用户选了**另一个目录** → 视为新任务；旧 part 在保留期后由清理器删除，并向用户明示"上一次未完成的分片将被清理"。
- part 文件被人为删除或截断 → 以磁盘为准，从该文件最后一个完整块边界继续（不足一块则从 0 开始），不报错、不伪造进度。

**被否决**

- 跨目录"续传"（把 part 搬过去）：搬运成本与收益不成比例，且用户已换目的地，语义上就是新任务。
- 用缓存目录保存 part 再搬到目标：等于把 ADR-006 又绕回来。

**后果**：`transfer_id` 与落点的绑定必须持久化；清理器要能枚举"用户目录里的孤儿 part"，这是本轮唯一会主动删除用户目录文件的地方，必须同时满足"超过保留期 + 任务记录存在 + 用户未在用"。

---

### ADR-011 加固：`device_id` 必须由证书 pin 派生

**状态**：已决策（这是对 v1 的修正，落在 v2 路径；v1 行为暂不改）

**背景**：现有接收端用 `trust.FindByPin(peerPin)` 判定信任，但**没有校验 `HELLO.device_id` 是否真由该 pin 派生**（`src/FileTransferEndpoint.cs:279-304`）；只把清单的 `source_device_id` 和 `HELLO.device_id` 比对（`FileTransferReceiverSession.cs:56-64`）。于是已配对设备 A 可以在 HELLO 里自称 B 的 `device_id`，让接收端把文件记为"来自 B"，历史与界面都会被污染。这一条在只信任已配对设备时危害有限，**在开放未配对直传后就变成"陌生人冒充同事"**。

**决策**

- v2 路径强制：`DeviceIdFor(peerPin) == HELLO.device_id`，否则 `device_id_mismatch`，握手期关闭。
- 弹窗里的"名称"只作显示，与 `device_id` 无关；pin 前 8 位才是可核对的身份线索。

**后果**：`FileTransferIdentity.DeviceIdFor` 已被 `identity.bin` 加载路径复用（`src/FileTransferIdentity.cs:125-126`），直接调用即可，无需新增算法。

---

### ADR-012 交互与文案的四个补充决定

**状态**：已决策（2026-12-14 拷问后拍板）

**012.1 未配对开关在首次启动时引导**

- 新增设置 `FileTransferUnpairedHintShown`（默认 false）。首次启动、且 `FileTransferEnabled` 为真时，弹一条**非模态**提示：本机可以接收未配对设备的文件，但需要每次手动确认；带「去设置」按钮直达文件传输设置页。
- **不预勾选、不预先打开** `FileTransferAllowUnpairedOffers`；提示只说明能力，不代替用户决定。
- 只出现一次；用户点「知道了」或进入过设置页即写入 `HintShown`。不重复打扰。
- 被否决：默认打开开关（等于把所有用户的机器默认暴露在陌生投递面）；每次启动都提示（噪音）。

**012.2 弹窗加第三个按钮「保存并打开文件夹」**

- 按钮顺序：`保存并打开文件夹`（默认焦点在「拒绝」，不在此）／`保存`／`拒绝`。
- 两个接受按钮共享同一套"选目录 → 回 `OFFER_RESULT{accepted:true}`"逻辑，**不新增线缆字段**：是否打开文件夹纯属本机行为，不上线缆。
- 打开时机严格限制在 `COMPLETED` 之后，且只打开一次；失败、取消、过期一律不打开。
- 被否决：在 `OFFER_RESULT` 里回传 `open:true`（让发送方知道接收方会打开文件夹，属于无用的信息泄露）。

**012.3 直传只做文件**

- 见 ADR-008 已并入的条目。`OFFER` 的 `operation` 仍固定为 `copy`，`payload` 只允许 `"files"`；文本仍走剪贴板同步，避免直传变成第二条聊天通道。

**012.4 条目超限文案给出"先压缩再传"**

- `too_many_entries` / `too_many_files` 的用户文案统一为："这次选中的项目有 {n} 个，超过了单次直传上限 {limit} 个。可以先压缩成一个包再传，或者按子目录分几次发送。"
- 理由说明只写**条目数**（索引内存），不写"文件太大"——大文件本来就没有上限，混为一谈会让用户以为限制在体积上。
- 两条绕路都要给：压缩包（1 个条目）与分批（每批都重新报价、重新点保存）。

---

### ADR-013 帧号、窗口体积、分片后缀三条裁决

**状态**：已决策（2026-12-14；冻结后发现与两端既有实现冲突，回填契约）

**背景**：`contract-v2-freeze` 把 v2 帧定成 16–20、窗口定成 ≤8 MiB、分片后缀写作 `.clipman-part`。macOS 侧实现（`feature/direct-send-mac`）暴露三处与现有代码不符：`PAIR_ACCEPTED` 已占用 16（`src/FileTransferFrames.cs:40`、`ClipmanCore/FileTransferFrames.swift`）；控制帧硬上限是 1 MiB（`maximumControlBytes`）；分片后缀实际是 `.clipvault-part`（`src/FileTransferReceiver.cs:16`、`ClipmanCore/FileTransferReceiver.swift`）。

**裁决**

| 项 | 裁决 | 理由 |
| --- | --- | --- |
| 帧号 | `OFFER` 21、`OFFER_RESULT` 22、`MANIFEST_PART` 23、`MANIFEST_WINDOW_ACK` 24、`MANIFEST_END` 25 | v1 的 16–20 已被配对与配对结果占用，且 v1 语义不可改；顺延是唯一不碰 v1 读码路径的做法 |
| 窗口体积 | ≤512 条目且 ≤1 MiB（沿用 `maximumControlBytes`） | 不为 v2 给控制帧开例外；512 条约 100 KB，实际上限落在条目数而非体积 |
| 分片后缀 | 统一 `.clipvault-part`，v2 不新增后缀 | 现存 v1 半成品以此命名，改名等于让所有未完成传输失去续传资格 |

**被否决**

- 复用 16 并在 `mode` 上区分：同一个字节值两套含义，v1 接收端无法判断，等于把兼容性交给运气。
- 给 `MANIFEST_PART` 单独 8 MiB 上限：要改 `FileTransferFrames` 的常量语义，v1 读码路径跟着动。
- 新后缀 `.clipman-part` 并双后缀兼容：多一条永久兼容分支，收益只是文档好看。

**后果**：§3.1/§3.8、`07-glossary.md`、`08-contract-freeze.md`、`01-protocol.md` 与向量生成脚本同步修正；tag `contract-v2-freeze` 保持指向旧提交，新基线打 `contract-v2-freeze-r2`，两端 rebase 到 r2。

---

## 实现状态（2026-12-14 更新）

- 状态：**已决策，Windows、macOS 与 Linux(Go) 均已实现**（Linux 侧见 `10-go-direct-send-report.md`）

**已落地**

| 面 | 载体 |
| --- | --- |
| 契约冻结与共享向量 | `08-contract-freeze.md`、`tools/file-transfer-vectors/`（`gen-v2-vectors.ps1` 生成，勿手改） |
| 报价模型、队列、会话授权 | `src/FileTransferOffer.cs`、`FileTransferOfferQueue.cs`（内含 `FileTransferSessionGrant`） |
| stat-only 扫描与窗口化清单 | `src/FileTransferStreamScanner.cs`、`FileTransferStreamManifest.cs` |
| 直写落盘 | `src/FileTransferDirectWriter.cs`（part、滚动哈希、续传回读、`\\?\` 长路径、三段磁盘检查） |
| 发送会话 | `src/FileTransferDirectSendSession.cs`，入口 `FileTransferService.QueueDirectSend` |
| 接收端 | `src/FileTransferEndpoint.cs`（v2 分支、三分支 `PeerAllowed`、`device_id` 绑定）、`FileTransferOfferForm.cs` |
| 发送界面入口 | 托盘「Send files to a device」、`FileTransferDevicesForm` 的发送按钮与拖放、文件历史右键「Send to device…」，共用 `FileTransferSendPrompt` |
| 未完成分片台账与清理 | `src/FileTransferPendingParts.cs`（`file-transfer-pending.json`）、`Transfer history…` 的「Clean up unfinished parts」、维护任务按保留期清扫 |
| 同目录续传与换目录确认 | 接收端按 `transfer_id` 查台账：同目录复用原落点（不再新建 ` (2)`），换目录先经 `FileTransferOfferForm` 二次确认（ADR-010 的"向用户明示"） |
| 条目索引落磁盘（接收端） | `src/FileTransferStreamIndexTable.cs`：`entries.jsonl` + `offsets.bin` + `slots.bin`，按 `transfer_id` 放在临时目录，会话结束即删除；摘要改为流式哈希，与内存表逐字节一致 |
| 条目索引落磁盘（发送端） | `src/FileTransferStreamSpill.cs`：`FileTransferEntryStore`（内存起步，超过 4096 条搬到临时目录，`source` 列随行保存）、`FileTransferStreamWindowReader`（按需生成窗口）、`FileTransferManifestDigest`（收发共用的流式摘要）；计划实现 `IDisposable`，`FileTransferService.ExecuteDirectSend` 在 `finally` 中释放 |
| 文案 | `locales/zh-CN.json`，`tools/check-localization.py --strict` 通过 |
| 测试 | `tests/FileTransferDirectSendTests.cs`（25 项，新增「发送端大清单落盘」「落盘清单照常发送」），Windows 全量回归通过 |
| **Linux(Go) 协议内核** | `ClipmanLinuxBackend/internal/filetransfer/protocol_v2.go`、`offer.go`、`offerqueue.go`（含 `SessionGrants`）、`streammanifest.go`、`streamspill.go`、`directwriter.go`、`pendingparts.go`、`disk_unix.go` |
| **Linux(Go) 收发会话** | `offersender.go`（`SendDirectOffer`）、`offerreceiver.go`（`ReceiveDirectOffer`，报价审批回调 + 直写落盘 + 每窗一 ack） |
| **Linux(Go) 服务接线** | `service_v2.go`：`QueueDirectSend`、`handleOffer`（未配对开关、会话授权、队列准入）、`OnOffer`、`PendingParts`/`ClearPendingParts`；`Activity.Delivery` 区分 clipboard/direct |
| **Linux(Go) 后端 RPC** | `cmd/clipman-gui-backend/filetransfer_rpc.go`：`filetransfer_send_direct`、`filetransfer_offer_decision`、`filetransfer_pending_parts`、`filetransfer_clear_pending`、`allow_unpaired_offers` 设置；事件 `offer_request` |
| **Linux(Go) 帧表修正** | `frames.go` 改为契约值 1–16（原实现整体差一：`CHUNK_DATA` 写成 5、`TASK_STATE` 写成 8、配对帧写成 11–13），并新增 21–25；`TestFrameNumbersMatchContract` 钉住每个数字。此前 Go 与 Windows/macOS 连 v1 都无法互通 |
| **Linux(Go) 测试** | `v2_vectors_test.go` 消费 `tools/file-transfer-vectors/`（15 条报价 + 9 条清单向量）、窗口上限、落盘与内存摘要一致；`directsend_test.go` 端到端落盘、拒收不落盘、未配对拒绝、续传回读、台账重载与清扫；`go test ./...` 全绿 |

**未落地（下一轮）**

- 抬高 200,000 条目上限（发送端与接收端的内存已与条目数无关，剩下的只是 `MaximumEntriesV2` 与 `slots.bin` 容量的同步放大）。
- Linux GTK 界面接线：`offer_request` 的保存对话框、直传发送入口、未配对开关的界面；后端 RPC 已完成，界面可用现有 `pair_request` 的模式接。
- Android、iOS 实现。
- Go 接收端条目索引仍在内存（200,000 条约几十 MB），未做 Windows 式 `entries.jsonl` + `slots.bin` 落盘；发送端已按 4096 条阈值落盘。

---

本节是下一轮实现的唯一依据；与 `01-protocol.md` 冲突处以本节为准，只在 v2 路径生效。

## 3. 线缆契约（`file-transfer/2`）

### 3.1 帧表（新增部分）

| type | 名称 | 方向 | 说明 |
| --- | --- | --- | --- |
| 21 | `OFFER` | A → B | 报价：顶层名称、估算量、有效期 |
| 22 | `OFFER_RESULT` | B → A | `accepted` + 稳定 `reason`；接受后才允许后续帧 |
| 23 | `MANIFEST_PART` | A → B | 一个清单窗口（≤512 条目且 ≤1 MiB） |
| 24 | `MANIFEST_WINDOW_ACK` | B → A | 该窗口内已收块索引（续传用） |
| 25 | `MANIFEST_END` | A → B | 精确计数 + `manifest_digest`，声明阶段结束 |

帧 1–15 完全沿用。`HELLO.protocol` 决定走 v1 还是 v2；`mode:"offer"` 只在 v2 出现。
16–20 在 v1 已被配对帧与配对结果占用，因此 v2 从 21 起编号，一律不复用（ADR-013）。

### 3.2 `HELLO` / `HELLO_ACK`（v2）

```json
{"protocol":"file-transfer/2","mode":"offer","device_id":"did:clipman:cert:…",
 "device_name":"DESKTOP-7F3A","transfer_id":"8f2c…"}
```

```json
{"protocol":"file-transfer/2","mode":"transfer","ok":true,"device_id":"did:clipman:cert:…",
 "device_name":"MAC-MINI","capabilities":["offer","direct-save","stream-manifest"]}
```

`capabilities` 缺失 → 发送端按"只能 v1"处理，报 `direct_send_unsupported`。

### 3.3 `OFFER`

```json
{"transfer_id":"8f2c…","operation":"copy","payload":"files","layout":"single_root","root_name":"项目资料",
 "top_level":["项目资料"],"entries_estimate":512,"bytes_estimate":1288490188,
 "chunk_size":4194304,"created_unix_ms":1765000000000,"expires_unix_ms":1765000060000}
```

- `bytes_estimate` / `entries_estimate` 允许 `null`。
- `payload` 只允许 `"files"`（缺失时按 `"files"`）；`"text"` 或任何其他值 → `payload_not_supported`，不弹窗（ADR-012.3）。
- `expires_unix_ms` = `created + 60000`，接收端与发送端都按此判定过期。
- 校验顺序（失败即 `OFFER_RESULT{accepted:false}`）：`payload` → `layout` 合法 → `root_name` 合规（`FileTransferPathPolicy.TryValidateRootName`）→ `chunk_size` 在 64 KiB–4 MiB → 条目数估算不超上限 → 未过期（`offer_expired`，**不沿用 v1 的 `expired`**）→ 空间检查（估算已知时）。

### 3.4 `MANIFEST_PART`

```json
{"window":3,"entries":[
  {"entry_id":"d12","relative_path":"项目资料/子目录","type":"directory"},
  {"entry_id":"f31","relative_path":"项目资料/子目录/报告.pdf","type":"file",
   "size":734003200,"modified_unix":1764000000}
]}
```

- **不含 `sha256`**：文件摘要改由 `ENTRY_COMPLETE` 给出（ADR-004）。
- 窗口内条目按深度优先顺序，父目录必须先声明。
- 发送端控制窗口大小；接收端不得要求放大。

### 3.5 `MANIFEST_END` 与摘要

```json
{"total_files":512,"total_directories":30,"total_bytes":1288490188,"windows":8,
 "manifest_digest":"<hex64>"}
```

摘要算法（`manifest-digest/2`，与 v1 的 `§5.2` **刻意不同**，因为此时还没有文件内容哈希）：

```
line_i = i + 0x1F + relative_path + 0x1F + type + 0x1F + size + 0x1F + (is_dir ? "" : modified_unix)
manifest_digest = hex(SHA-256(join("\n", line_i)))
```

接收端在收到 `MANIFEST_END` 时用**自己索引里的条目表**重算并比对，不一致 → `manifest_digest_mismatch`（任何文件落盘前即可发现篡改与错序）。

### 3.6 `ENTRY_COMPLETE`（v2 扩展字段）

```json
{"entry":7,"sha256":"<hex64>","size":734003200,"modified_unix":1764000000}
```

- `sha256` 是发送端对该文件**实际发送字节**的滚动摘要。
- 接收端比对本机滚动摘要；同时比对 `size`/`modified_unix` 与报价 stat 快照（`source_changed`）。
- 通过后才从 `*.clipvault-part` 改名到最终名称（同卷 rename，与 v1 同一策略）。

### 3.7 状态机增量

```
CREATED → OFFERED → ACCEPTED → TRANSFERRING → VERIFYING → COMPLETED   (delivery=direct，终态)
              │
              ├→ DECLINED（新终态）
              ├→ FAILED / CANCELLED / EXPIRED
```

- 新增常量 `OFFERED`、`DECLINED`；`CREATED → OFFERED`、`OFFERED → ACCEPTED|DECLINED|FAILED|CANCELLED|EXPIRED`。
- `COMPLETED` 只在 `delivery=direct` 时是终态；`delivery=clipboard` 仍必须 `COMPLETED → CLIPBOARD_READY`（`src/FileTransferStates.cs:84-127` 加维度参数）。
- `DECLINED` 是终态，清理器可回收（此时磁盘上没有任何东西）。

### 3.8 限额表（v2）

| 参数 | v2 值 | 说明 |
| --- | --- | --- |
| 单文件字节 | 无人工上限 | 寻址约 16 PiB（uint32 块 × 4 MiB） |
| 单任务字节 | 无人工上限 | 只受目标卷剩余空间约束 |
| 条目数 | 200,000 | 发送端清单与报价仍在内存，超出 `too_many_entries`；接收端索引已落磁盘（ADR-003） |
| 清单窗口 | ≤512 条目且 ≤1 MiB | 受控制帧 1 MiB 上限约束（ADR-013） |
| 分片后缀 | `.clipvault-part` | 与 v1 一致，不新增 v2 专属后缀（ADR-013） |
| 路径 | 沿用 v1 | 深度 64、单段 255 字节、总长 4096 字符 |
| 分块 | 4 MiB | 沿用 v1；每块仍做 SHA-256 与单独确认 |
| 报价有效期 | 60 秒 | ADR-009 |
| 报价等待超时 | 120 秒 | ADR-009 |
| 空间余量 | 256 MiB | ADR-005 |

---

## 4. 下一轮实现清单（按文件）

沿用 `02-design-and-platforms.md §1` 的约定：全部平铺在 `src/`，前缀 `FileTransfer*`，不改构建脚本。

| 动作 | 文件 | 内容 |
| --- | --- | --- |
| 新增 | `src/FileTransferOffer.cs` | 报价模型、JSON、校验、过期判定 |
| 新增 | `src/FileTransferOfferForm.cs` | 接收方弹窗：三按钮（保存并打开文件夹／保存／拒绝，默认焦点在拒绝）、pin 前 8 位、"名称由对方自报"、大小未知态、完成后定位落点（ADR-012.2） |
| 新增 | `src/FileTransferOfferQueue.cs` | 待决报价（≤2）、频率限制（60 秒 3 次）、过期回调 |
| 新增 | `src/FileTransferSessionGrant.cs` | 本次授权（内存 pin 集合 + 到期），不落盘 |
| 新增 | `src/FileTransferStreamScanner.cs` | stat-only 遍历 → 窗口化 `MANIFEST_PART` → 逐文件发送 + 滚动哈希 |
| 新增 | `src/FileTransferStreamSpill.cs` | 发送端条目表落盘（阈值 4096、`source` 列）、按需窗口读取器、收发共用的流式 `manifest-digest/2` |
| 新增 | `src/FileTransferDirectWriter.cs` | 目标目录直写、`\\?\` 路径、part 文件、滚动哈希、续传回读前缀、磁盘三段检查 |
| 修改 | `src/FileTransferSession.cs` | 新增 v2 发送会话（`SendOffer`），v1 方法原样保留 |
| 修改 | `src/FileTransferEndpoint.cs` | 接受 `file-transfer/2`、`mode:"offer"` 分支、三分支 `PeerAllowed`、`device_id` 绑定校验（ADR-011） |
| 修改 | `src/FileTransferStates.cs` | `OFFERED`/`DECLINED` + `delivery` 维度终态判定 |
| 修改 | `src/FileTransferProtocol.cs` | 帧 21–25 常量、`ProtocolIdV2`、TXT `cap=offer` |
| 修改 | `src/FileTransferManifest.cs` | `manifest-digest/2` 计算与窗口合并校验 |
| 修改 | `src/FileTransferService.cs` | `QueueDirectSend`、待报价任务、`delivery` 记录 |
| 修改 | `src/ClipmanApplicationContext.cs` | 「发送到设备…」命令、失败清理、`pending` 记录、首次启动的未配对能力提示（ADR-012.1，一次性） |
| 修改 | `src/Models.cs` / `SettingsStore.cs` | `FileTransferAllowUnpairedOffers`（默认 false）、`FileTransferUnpairedHintShown`（默认 false）与归一化 |
| 修改 | `src/FileTransferPreferencesPage.cs` | 新开关 + 说明文案，沿用第 7 页签 |
| 修改 | `src/FileTransferDiscovery.cs` / `FileTransferDns.cs` | TXT 增加 `cap=offer` |
| 修改 | `locales/zh-CN.json` | 新设置项、三按钮、`too_many_entries` / `too_many_files` 文案（含"先压缩再传"两条绕路）、首启提示；交付前跑 `tools/check-localization.py --strict` |
| 新增测试 | `tests/` + `tools/file-transfer-vectors/` | `offer-cases.json`（合法/过期/坏名/超条目/`payload:"text"` 拒绝）、`stream-manifest-cases.json`（窗口顺序、父目录缺失、摘要不一致） |

**必须新增的回归断言**

1. 未点「保存」前，A 的 `bytes_sent == 0` 且 B 的目标目录为空。
2. `bytes_estimate = null` 时，无空间预估也能完成 1 个 3 GiB 文件（本机可行）。
3. 续传：杀进程后重连、选同一目录 → 块数不重传、滚动摘要仍通过。
4. 选不同目录 → 旧 part 不被复用，且过保留期被清理。
5. `device_id` 与证书 pin 不符 → 握手期 `device_id_mismatch`。
6. 拒绝后 60 秒内第 4 次报价 → 不弹窗，`too_many_offers`。
7. `manifest-digest/2` 与 Go 侧（下一轮）对同一向量一致。
8. 两个接受按钮都能开始传输；「保存并打开文件夹」只在 `COMPLETED` 后打开**一次**，取消、失败、过期路径一律不打开。
9. 首次启动的未配对提示只出现一次；出现前后 `FileTransferAllowUnpairedOffers` 的值不变。
10. `too_many_entries` 文案同时包含"压缩"与"分批"两条绕路，且**不得**出现"文件太大"字样。
11. `OFFER{payload:"text"}` → `payload_not_supported`，不弹窗、不建任务目录。

---

## 5. 刻意不做与已拍板事项

**刻意不做（本轮明确排除）**

- 百万级条目（收发两侧的索引都已与条目数无关，但放开上限要同步抬高 `MaximumEntriesV2` 与 `slots.bin` 容量，见 ADR-003 的诚实边界）。
- 滑动窗口并发块（当前是"每块确认"，4 MiB 块在千兆网约摊 2% RTT；够用，先不引入乱序与重排）。
- 多目标广播（一次发给 3 台设备）。
- 断线自动重连并续传：A 断开后必须重新报价并再次经用户点「保存」，不做后台静默重连（ADR-002 的无人门原则）。
- Android / iOS 实现（Windows、macOS、Linux(Go) 三端已按同一契约落地）。

**已拍板（原"待决"四项，2026-12-14）**

| 事项 | 结论 | 落地位置 |
| --- | --- | --- |
| 未配对开关是否首启引导 | **做**。一次性非模态提示 + 「去设置」按钮，不预勾选、不改变默认值 | ADR-012.1 |
| 弹窗是否加第三按钮 | **做**。「保存并打开文件夹」，与「保存」协议完全一致，`COMPLETED` 后才打开 | ADR-012.2 |
| 直传是否允许发文本 | **不允许**。文本留在剪贴板同步，`payload:"text"` → `payload_not_supported` | ADR-012.3 / ADR-008 |
| 条目超限文案是否建议压缩 | **给**。「先压缩成一个包再传」或「按子目录分几次发送」两条绕路，并说明限制在**条目数**而非体积 | ADR-012.4 |

---

## 6. 残余风险（写清楚，不粉饰）

| 风险 | 现实后果 | 处置 |
| --- | --- | --- |
| 陌生设备直传面打开 | 用户点错「保存」即接受陌生文件 | 默认关闭；弹窗默认拒绝；显示 pin 前 8 位与"名称由对方自报"；频率限制 |
| 首启提示被误读为"已经打开" | 用户以为本机已能收陌生文件 | 提示文案写明"还需要在设置页主动打开"，且设置页开关状态随手可见 |
| 无预扫描 | 报价时只有估算大小，装不下要到传输中才发现 | 三段磁盘检查 + 保留 part + 明确 `no_disk_space` |
| 直接落盘 | 用户目录出现 `*.clipvault-part` | 记入 `pending`，活动窗口可清理，保留期后自动删 |
| 条目上限 | 百万文件目录被拒，与"不限制"的直觉有落差 | 文档写死这条边界，文案给出替代路径 |
| 滚动哈希回读 | 1 TB 文件续传要先读一遍已有部分 | 只在续传发生；进度条如实显示"正在校验已有数据" |
| 报价等待占会话槽 | 同时最多 2 个待决 | 第 3 个 `busy`；不与传输并发抢占 |
