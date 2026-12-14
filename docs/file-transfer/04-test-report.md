# 测试报告、性能与已知限制

本文件记录本次增量开发实际运行过的验证、结果、性能数据、覆盖边界，以及**没有**验证的部分。

---

## 1. 环境

| 项目 | 值 |
| --- | --- |
| 主机 | Windows 11（`10.0.26100`），x86-64，交互式会话 |
| .NET Framework | 4.8.1（`Release = 533509`），`csc.exe` 4.0.30319（C# 5 语法） |
| Go | 1.23.12（离线；`ClipmanLinuxBackend/go.mod` 声明 1.25，协议包在临时 `go 1.23` 模块中验证） |
| Python | 3.x（仅用于生成共享测试向量） |
| 分支 | `main` @ `d342385` + 本次增量 |

---

## 2. 如何运行

```powershell
# 完整 Windows 回归（现有 + 新增）
powershell -ExecutionPolicy Bypass -File tests/Run-WindowsRegressionTests.ps1

# 额外：真实系统剪贴板往返（会改写当前剪贴板，默认不跑）
$env:CLIPMAN_LIVE_CLIPBOARD_TESTS="1"; & tests/Run-WindowsRegressionTests.ps1

# 额外：128 MiB 吞吐测量（默认不跑）
$env:CLIPMAN_PERF_TESTS="1"; & tests/Run-WindowsRegressionTests.ps1
```

Go 协议内核：

```bash
# 需要 Go 1.25 的模块环境
cd ClipmanLinuxBackend && CLIPMAN_REPO_ROOT=.. go test ./internal/filetransfer/
```

---

## 3. 结果

| 项目 | 结果 |
| --- | --- |
| Windows 回归总数 | **149 项全部通过，0 失败** |
| 其中既有用例 | 109 项（文本/链接/富文本/图片/文件历史/同步/服务器/快捷键/无障碍…） |
| 其中新增用例 | 40 项常开 + 1 项性能用例（环境变量开启） |
| C# 应用编译 | `csc /target:winexe` 成功（924,672 字节，无错误） |
| Go 协议包测试 | 7 个测试全部通过（含跨端向量） |
| 跨端向量 | C# 与 Go 对同一 `manifest-basic.json` / `path-cases.json` 结论一致 |

### 3.1 新增测试覆盖

**协议内核（12）**：JSON 往返/拒绝畸形输入、Wire 键名、摘要防篡改、Manifest 校验拒绝（穿越/重复/缺父目录/移动语义/计数不符/过期）、路径策略拒绝与接受、路径拼接越界、状态机顺序、帧往返与非法长度。

**扫描（4）**：单根目录（含空目录、中文名、0 字节文件、哈希正确、两次扫描摘要一致）、多文件平铺、重叠选区去重、链接跳过且不上报越界内容、文件数上限。

**接收与缓存（9）**：乱序分块 → 整文件校验 → 发布路径；篡改块被拒；长度不符被拒；崩溃后按磁盘续传并逐字节一致；恶意 Manifest 不产生任何文件；已存在目标不覆盖；保留期尊重剪贴板引用；配额按最旧回收；状态文件往返。

**传输（7）**：真实 TLS 配对、错误码与窗口关闭、未配对被拒且不落盘、文件夹/空目录/大文件传输、断线续传、取消、128 MiB 吞吐。

**发现（4）**：PTR/SRV/TXT/A 编解码、QU 位、压缩指针解析、畸形包拒绝。

**集成（4）**：设置默认值与范围钳制并持久化、首选项页帮助文本完整性、CF_HDROP 载荷结构（含可选真实剪贴板往返）、共享向量一致、服务生命周期（启用→监听→配对窗口→关闭）、只转发 Copy 语义。

### 3.2 真实系统剪贴板往返（已执行一次）

`CLIPMAN_LIVE_CLIPBOARD_TESTS=1` 时，测试用 `Clipboard.SetDataObject` 写入真实 Windows 剪贴板，
再通过 `Clipboard.GetDataObject().GetData(DataFormats.FileDrop)` 读回：**路径与顺序完全一致**。
这证明我们生成的 `DataObject` 被 Windows 接受并按 CF_HDROP 形态交还给下一个程序。

---

## 4. 性能

`CLIPMAN_PERF_TESTS=1` 的一次测量（回环，TLS 1.3，客户端证书，4 MiB 分块，逐块确认）：

```
throughput: 251.9 MiB/s over TLS TLS 1.3 (508 ms)   # 128 MiB
```

含义与边界：

- 引擎（读盘 + SHA-256 + 加密 + 逐块 ACK）不是瓶颈；真实局域网会先被网络本身（千兆约 110 MB/s）限制。
- 逐块确认的设计以**可恢复性与错误定位**优先于极限吞吐；4 MiB/块意味着每秒约 60 次往返，对局域网时延不敏感。
- 未测量：机械硬盘随机读、跨主机 Wi-Fi、超大文件（>10 GB）、海量小文件（10k 个）的端到端时间。

---

## 5. 安全验证

| 项 | 验证方式 | 结果 |
| --- | --- | --- |
| 未配对设备不能传输 | 真实 TLS 连接 + 空信任库 | 通过（握手即被拒，缓存无任何目录） |
| 错误配对码 | 真实连接，错误 6 位码 | 通过（不建立信任） |
| 配对窗口关闭 | 连续 5 次错误后 | 通过（即使正确码也被拒） |
| 篡改 Manifest | 修改条目但保留旧摘要 | 通过（解析阶段拒绝） |
| 篡改文件分块 | 翻转 1 字节 | 通过（`chunk_digest_mismatch`，不落盘） |
| 路径穿越 | `../escape.txt`、`..\\`、绝对路径 | 通过（`path_traversal` / `absolute_path`） |
| 符号链接/联接点逃逸 | 目录联接（junction）指向外部 | 通过（扫描跳过；提交前检查 reparse point） |
| 覆盖已有文件 | 提交前已存在同名文件 | 通过（`destination_exists`，原文件未变） |
| 超大/超多 | 超出文件数、单文件、总字节上限 | 通过（明确拒绝） |
| 磁盘不足 | 预留 64 MiB 余量检查 | 通过（`no_disk_space`，且不建目录） |
| 缓存清理 vs 剪贴板引用 | 保护后执行过期清理与配额回收 | 通过（受保护路径保留） |
| 私钥保护 | PFX + DPAPI(CurrentUser) 落盘 | 通过（文件在身份目录，未进入同步目录） |

未进行：模糊测试（fuzzing）、第三方渗透测试、长时间运行（>72 h）稳定性、恶意设备资源耗尽攻击（部分由入站并发上限缓解）。

---

## 6. 各平台状态

| 平台 | 状态 | 证据 |
| --- | --- | --- |
| Windows | **已完成**（除下述人工验证） | 149 项回归、真实剪贴板往返、真实 TLS 连接与文件传输 |
| Linux | **部分完成** | Go 协议内核 + 测试；会话/TLS/配对/发现运行时、后端 RPC、GUI 接线未实现 |
| macOS | **未实现** | 设计已写入 `02-design-and-platforms.md`；本环境无 Swift 工具链 |
| Android | **未实现** | 同上；本环境无 Android SDK |
| iOS | **受系统限制** | `UIPasteboard` 无文件语义；只能做收件箱 + Files + 分享 |

---

## 7. 已知限制（明确记录，不伪造成功）

1. **Explorer 人工 Ctrl+V 未由本流程点击验证**。已验证的是：`DataObject` 内容正确（CF_HDROP + `Preferred DropEffect`=copy + 文本路径）且 Windows 真实剪贴板能原样读回。真正的「在资源管理器里按 Ctrl+V 落到目标文件夹」需要人工操作一次。
2. **跨主机/跨系统未实测**：本环境只有一台 Windows 主机，全部传输测试走回环（127.0.0.1）。Windows↔Windows 两台真机的局域网路径、防火墙行为、Wi-Fi 切换未验证。
3. **mDNS 多播收发未实测**：编解码有单元测试；两台设备互相发现依赖本机防火墙放行 UDP，未在真实网络验证。发现失败不影响手动配对使用。
4. **TLS 1.3 依赖平台**：Windows 需要 Win11 + .NET 4.8.1；Android 8/9 没有 1.3。策略为「优先 1.3、允许 1.2」，身份由证书 pin 保证。
5. **Cut（剪切）不跨设备**：按范围约定仅实现 Copy；跨设备移动需要确认与回滚机制，属未来工作。
6. **虚拟文件（`CFSTR_FILEDESCRIPTORW` / 延迟渲染）未实现**：当前发布真实缓存路径，这是设计文档中的「第一阶段」；第二阶段不阻塞第一阶段。
7. **iOS 无法把文件放进系统剪贴板**，也无法后台读剪贴板；只能接收、保存到 Files、分享。
8. **Android 无法后台监听剪贴板**（系统自 Android 10 起限制），只能在前台读取。
9. **Linux Wayland**：剪贴板由合成器持有，GUI 进程退出后内容可能失效；缓存保留策略需在 GUI 生命周期内生效。
10. **缓存上限 5 GB / 保留 24 h 为默认值**，不是保证；极端情况下（用户一直粘贴）已引用文件会持续保留。
11. **接收方并发上限 2、发送并发 1–4**：超过的入站连接会被直接关闭（无排队）。

---

## 8. Phase 报告

### Phase 0 — 代码审计（完成）

- 交付：`00-phase0-audit-and-plan.md`（架构、剪贴板位置、文件历史、服务器同步、可复用点、风险、顺序）。
- 结论：跨设备文件粘贴不存在，但三端「路径 → 剪贴板」已具备；`.clipdb` 与服务器无需改动。

### Phase 1 — 传输核心（完成）

- 交付：协议常量/JSON/矩阵摘要、路径策略、扫描器、分块与哈希、状态机、缓存、任务状态存储、接收器。
- 测试：12 + 4 + 9 项，另加 Go 协议包 7 项与跨端向量。
- 期间修复的真实缺陷：单根目录前缀重复导致父目录校验失败；续传依赖状态文件导致崩溃丢进度（改为以磁盘为准）。

### Phase 2 — 局域网通信（完成，单机验证）

- 交付：设备身份（ECDSA + DPAPI）、信任库、ECDH 配对证明、TLS 监听与客户端、会话驱动、mDNS 编解码与发现。
- 测试：真实 TLS 配对/拒绝/传输/续传/取消 6 项 + 发现 4 项。
- 期间修复的真实缺陷：内存中生成的自签证书带临时 CNG 密钥，Schannel 报 `SEC_E_NO_CREDENTIALS`；改为持久化 PFX 后重新导入（并用独立探针确认 TLS 1.3 + 客户端证书可用）。
- 期间修复的另一缺陷：接收方在 `MANIFEST_RESULT` 后紧接着发 `TASK_STATE`，发送方未消费导致 `unexpected_frame`；现允许信息性状态与回复交错。

### Phase 3 — Windows（完成）

- 交付：捕获挂钩、CF_HDROP 发布、回环抑制三道保险、设置页、配对/设备/历史窗口、缓存引用保护。
- 测试：真实剪贴板往返、设置持久化与钳制、首选项帮助完整性、服务生命周期、Copy 语义门控。
- 新增设置默认全部关闭；既有 109 项回归全绿。

### Phase 4–6 — macOS / Linux / Android / iOS（未开始 / 部分）

- Linux 只有协议内核（`ClipmanLinuxBackend/internal/filetransfer`）。
- macOS/Android/iOS 无可用工具链，未编写不可验证的代码。

### Phase 7 — 整体测试与优化（部分）

- 已完成：性能测量、安全用例矩阵、回归。
- 未完成：跨机、跨系统、长时间稳定性、模糊测试。

---

## 9. 变更清单

### 新增（Windows 客户端）

```
src/FileTransferProtocol.cs        src/FileTransferJson.cs
src/FileTransferPathPolicy.cs      src/FileTransferManifest.cs
src/FileTransferManifestRules.cs   src/FileTransferFrames.cs
src/FileTransferStates.cs          src/FileTransferHashing.cs
src/FileTransferScanner.cs         src/FileTransferCache.cs
src/FileTransferTaskStore.cs       src/FileTransferReceiver.cs
src/FileTransferIdentity.cs        src/FileTransferKeyAgreement.cs
src/FileTransferSession.cs         src/FileTransferReceiverSession.cs
src/FileTransferPairingSession.cs  src/FileTransferEndpoint.cs
src/FileTransferService.cs         src/FileTransferHistory.cs
src/FileTransferClipboardAdapter.cs
src/FileTransferDns.cs             src/FileTransferDiscovery.cs
src/FileTransferPreferencesPage.cs src/FileTransferPairForm.cs
src/FileTransferDevicesForm.cs     src/FileTransferHistoryForm.cs
```

### 新增（测试与向量）

```
tests/FileTransferTests.cs           (21 项)
tests/FileTransferCacheTests.cs      (9 项)
tests/FileTransferTransportTests.cs  (7 项，含 1 项性能)
tests/FileTransferDnsTests.cs        (4 项)
tools/file-transfer-vectors/manifest-basic.json
tools/file-transfer-vectors/path-cases.json
```

### 新增（Linux 后端）

```
ClipmanLinuxBackend/internal/filetransfer/protocol.go
ClipmanLinuxBackend/internal/filetransfer/path_manifest.go
ClipmanLinuxBackend/internal/filetransfer/manifest.go
ClipmanLinuxBackend/internal/filetransfer/state.go
ClipmanLinuxBackend/internal/filetransfer/protocol_test.go
```

### 修改（最小侵入）

| 文件 | 改动 |
| --- | --- |
| `src/Models.cs` | `AppSettings` 新增 9 个字段 + 默认值 |
| `src/SettingsStore.cs` | 新设置归一化/范围钳制、默认缓存目录、页签上界 5→6 |
| `src/ClipmanApplicationContext.cs` | 创建服务、捕获挂钩、发布剪贴板、应用设置、释放 |
| `src/PreferencesForm.cs` | 第 7 个页签、构造参数、ApplyTo、Clone 字段、页签帮助 |
| `tests/Run-WindowsRegressionTests.ps1` | 加入 4 个测试源文件 |
| `tests/WindowsRegressionTests.cs` | 调用 4 组新测试 |

### 未修改（红线）

`.clipdb` 格式、`ClipDatabaseFile`、`ServerStorageClient`、`clipman_server.py`、`SyncConflictResolver`、`ClipMerge`、快捷键与 Quick Paste/Quick Clip、既有文件历史语义。

### 界面本地化（2026-12-12 追加）

| 项目 | 结果 |
| --- | --- |
| 语言包条目 | 693 条（`locales/zh-CN.json`） |
| UI 字符串覆盖 | 627 条全部命中，缺失 0（`python tools/check-localization.py`） |
| 回归总数 | 156 项，全部通过 |
| 本地化新增用例 | 7 项：语言包加载、未知句回退英文、占位符格式化、语言解析、缺失语言包回退、F1 匹配键保持、首选项语言选项 |
| 真实渲染验证 | 用 `DrawToBitmap` 截取「常规」与「文件传输」两页，确认中文显示、加速键、下拉选项、说明段落均正常，无截断或乱码 |

已修复的耦合问题（均为翻译会静默破坏逻辑的位置）：

1. `ContextHelp` 用英文字符串匹配控件名，翻译后 F1 退化 → 增加英文原名登记表；
2. `ContextHelp.SelectedEntryDetail` 与 `ControlName` 互相调用导致**栈溢出** → 改为直接查登记表；
3. 首选项多处比较 `SelectedItem` 文本（`Custom` 等）→ 改为英文/译文双向匹配；
4. 历史列表用 `----- Normal entries -----` 作文本标记 → 写入与比较统一走翻译。

未翻译而刻意保留英文的部分：品牌名 `Clipman`、单位 `GB`、历史「详细信息」面板字段名（它们是 F1 查找键）、
更新/诊断技术日志。

```
界面本地化: 627/627 字符串已翻译，156 项测试通过
```

---

## 10. 结论

- Windows 端的「复制 → 传输 → 校验 → 粘贴」链路已实现并通过可自动化的全部验证；
  唯一未做的是**人工在资源管理器按一次 Ctrl+V**，以及两台真机的局域网实测。
- 协议、路径策略、摘要与状态机在 C# 与 Go 两端结果一致，为 macOS/Android/iOS 的后续实现提供了可验收的契约。
- 既有功能零回归（109 项既有用例全绿），且新功能默认关闭。
---

  Label: "1"
  ContentProducer: 001191340100MA8QP9WJ5400000
  ProduceID: 3a0558ba-c1f1-412b-82ed-55f46baaa529:9fb7f3d7-343d-4d03-b669-9749cb9c4dc4
  ReservedCode1: ""
  ContentPropagator: 001191340100MA8QP9WJ5400000
  PropagateID: 3a0558ba-c1f1-412b-82ed-55f46baaa529:9fb7f3d7-343d-4d03-b669-9749cb9c4dc4
  ReservedCode2: ""
---

---

## 缺陷修复：配对按钮在未启用时无响应（2026-12-12）

**现象**：文件传输默认关闭，用户直接点 **Pair a device…** 没有任何反应。

**根因**：两处叠加。

1. `FileTransferPreferencesPage.Refresh` 把按钮设为 `pairDevice.Enabled = on && service != null`，
   未启用时按钮是**禁用态**，点击不会产生任何事件，因此「没有任何反应」。
2. 即使按钮可用，`FileTransferService.BeginPairing` 也要求监听端点已启动，而端点只在启用时才创建。

**修复**：

- 按钮改为 `service != null` 即可点击（`Manage devices`、`Transfer history` 同理）；
- 新增 `FileTransferService.EnsureRunningForPairing()`：按需启动监听端点，
  其接收委托为 `settings.FileTransferEnabled && settings.FileTransferAutoReceive`，
  **未启用期间绝不接收文件**；
- 点击配对时若启动失败，状态栏直接显示 `LastError`，不再静默；
- 未启用但已配对时，状态栏改为「已配对 N 台设备；开启后即可发送和接收」；
- 顺带补译状态栏与传输状态标签（`Listening on port {0}.`、`{0} paired devices.`、状态机 11 个标签等）。

**验证**：

| 项目 | 结果 |
| --- | --- |
| 新用例「未启用时可配对」 | 通过（`EnsureRunningForPairing` 返回 true，`BeginPairing` 产出 6 位码） |
| 新用例「未启用时按钮可点」 | 通过（`pairDevice.Enabled == true`） |
| 真实渲染 | 未启用状态下「配对设备」「管理设备」为可点黑字，「清除缓存」仍为灰（确需启用） |
| 全量回归 | 157 项全部通过 |
---

  Label: "1"
  ContentProducer: 001191340100MA8QP9WJ5400000
  ProduceID: 7b13d4b6-e9a9-4d07-9138-4499ba4d776d:a962a825-cead-4d3e-a13b-9cc4380732d6
  ReservedCode1: ""
  ContentPropagator: 001191340100MA8QP9WJ5400000
  PropagateID: 7b13d4b6-e9a9-4d07-9138-4499ba4d776d:a962a825-cead-4d3e-a13b-9cc4380732d6
  ReservedCode2: ""
---

---

## 缺陷修复：局域网发现永远为 0（2026-12-12）

**现象**：配对对话框始终显示「No Clipman devices」，只能靠手工输入地址；手工填地址后又常失败。

**根因（两个独立 bug 叠加）**：

1. **收不到多播**。发现用的 UDP socket 绑定到 `IPAddress.Any:0`（临时端口），
   而 mDNS 对端只把查询/通告发往 `224.0.0.251:5353`。端口不匹配，双方都收不到对方，
   因此「互相看不见」是必然结果，不是防火墙问题。
2. **通告被标成查询**。`AnnouncePacket` 里写着 `IsResponse = id != 0`，而主动通告的 id 是 0，
   于是通告包被标记成 **query**；收到方按「查询」处理（其问题列表为空）后直接丢弃。
   即使修好了第 1 点，设备仍然发现不了对方。

**修复**：

- socket 先尝试绑定 **5353** 并 `AddMembership(224.0.0.251)`（`SO_REUSEADDR`，可与系统 mDNS 共存），
  失败才回退临时端口并记录日志；
- `AnnouncePacket` 的 `IsResponse` 恒为 `true`（查询回复用 id 匹配事务，主动通告用 id 0）；
- 新增回归测试「two instances discover each other on one machine」：同机两个实例必须互相发现。

**验证**：修复前同机双向 0；修复后 `t=0s` 双方即各看到 1 台，测试稳定通过；全量 **158 项**通过。

**同时修复的可用性问题**：

- 「配对设备」按钮在功能未启用时是禁用的灰按钮（点击毫无反应）→ 改为可点击，配对时按需启动监听；
- 在本机上填自己的地址 + 别人的码会得到「check the code matches」的误导性提示 →
  现在直接识别并提示「该地址和端口属于本机，请到另一台设备操作」；
- 「未发现设备」时给出防火墙与同网段的具体指引。

## Linux（Go 协议引擎 + GTK 接线）测试记录

**环境**：Windows 11 开发主机（Go 1.25 工具链），`CLIPMAN_REPO_ROOT` 指向仓库根以启用共享协议向量。
Python 3.13 可用但本机无 GTK 运行时（`import gi` 失败），因此 GTK 部分只做语法编译检查，未做窗口级
人工验证。

**执行**：

```
cd ClipmanLinuxBackend
$env:CLIPMAN_REPO_ROOT='<repo>'
go test ./internal/filetransfer/ -count=1
```

**通过项（6 个测试）**：

| 测试 | 覆盖 |
| --- | --- |
| `TestIdentity…` / 协议向量 | 身份持久化、pin 派生、与 Windows 共享的帧/摘要向量 |
| `TestPairingAndTextTransfer` | 数字码配对 → 文本清单 → 分块 → 发布回调 |
| `TestFileTransfer…` | 多文件/目录清单、写入校验、发布路径 |
| `TestChecksumMismatch…` | 分块校验失败必须中止并清理 |
| `TestConcurrentTextTransfers` | 3 个并发文本传输互不干扰 |
| `TestDiscoveryFindsAnotherService` | 同机两个 Service 通过 mDNS 组播互相发现 |

**已知限制**：

- 发现优先绑定 5399、失败回退 5353；两者都不可用时退化为临时端口（仅单播回退），不会崩溃。
- 接收文本在发布确认后删除临时文件，传输历史里的路径不再可打开；文件传输的缓存路径可重新复制。
- 跨平台真机（Windows ↔ Linux）的文件粘贴仍需人工验证一次。

## 直传（`file-transfer/2`）测试记录（2026-12-14）

**执行**：

```
cd <repo>
pwsh -NoProfile -File tests/Run-WindowsRegressionTests.ps1
```

**结果**：全部通过。其中直传相关 17 项：

| 测试 | 覆盖 |
| --- | --- |
| direct send frames stay out of the v1 pairing range | 帧 21–25 不与 v1 的 16–20 冲突 |
| direct send adds OFFERED and DECLINED plus a delivery dimension | 新状态与 `delivery` 终态判定 |
| offer vectors agree with the contract | `offer-cases.json` 与 C# 实现一致 |
| stream manifest vectors agree with the contract | `stream-manifest-cases.json` 与 C# 实现一致 |
| manifest windows stay within 512 entries and 1 MiB | 窗口上限 |
| the scanner plans a stat-only quote with a stable digest | 报价不读文件内容、摘要稳定 |
| the direct writer renames a part file only after the digest matches | 摘要通过后才改名 |
| the direct writer resumes from an aligned prefix and re-hashes it | 续传回读前缀重建滚动值 |
| a file digest mismatch deletes the part file | 摘要不符删除分片 |
| the offer queue enforces pending and rate limits | 2 个待决、60 秒 3 次 |
| session grants live in memory and expire | 会话授权只存内存并到期 |
| direct send writes files only after the offer is accepted | 未点保存前 0 字节落地 |
| declining an offer leaves the destination untouched | 拒绝后目标目录为空 |
| the too-many-entries message offers both detours | 文案含"压缩"与"分批" |
| the direct send entry stays inert without a service | `FileTransferSendPrompt` 的空服务兜底 |
| the send target dialog cannot start without a paired device | 目标选择窗在无配对设备时禁用发送 |
| the queued-offer message names the device and the item count | 报价后的状态文案 |
| unfinished parts are recorded, reloaded and removed | `file-transfer-pending.json` 往返、同 `transfer_id` 去重、删除记录即删分片 |
| the pending sweep only removes parts past retention | 保留期外删除、期内保留（可续传） |
| the writer reports the parts an interrupted send left behind | 中断后 `PartsOnDisk` 只报未完成分片，完成后清零 |
| the same folder resumes and another folder starts over | 同目录复用原落点、换目录不覆盖旧落点、`SameDirectory` 判定 |
| an expired pending record no longer offers a resume | 保留期外的记录不再提供续传，期内仍提供 |
| the disk entry table matches the in-memory one | 1201 条目：两张表计数、字节、摘要、逐条读回完全一致；重复名与缺父目录仍被拒；释放后临时目录消失 |

**未覆盖**：发送入口的人工点击路径（托盘菜单、设备窗按钮、拖放、文件历史右键）只做了构造与禁用态的自动断言，
未做窗口级人工验证；**Clean up unfinished parts** 按钮本身（确认对话框与状态文案）同样只做了构造断言。

内容由AI生成

---
AIGC:
  Label: "1"
  ContentProducer: 001191340100MA8QP9WJ5400000
  ProduceID: 9058b363-44c5-41fd-8f36-67a1ac4cfce2:df9a5541-a53e-4050-975f-f3e2a1f61b01
  ReservedCode1: ""
  ContentPropagator: 001191340100MA8QP9WJ5400000
  PropagateID: 9058b363-44c5-41fd-8f36-67a1ac4cfce2:df9a5541-a53e-4050-975f-f3e2a1f61b01
  ReservedCode2: ""
---
