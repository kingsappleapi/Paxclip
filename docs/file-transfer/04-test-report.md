# 测试报告、性能与已知限制

> **历史记录说明（2026-12-18）**：本文件按时间顺序记录各阶段实际跑过的验证，保持原样。其中 **M1.3 服务端中转、客户端 Relay、`relay_pub`、`ClipmanServerLinux` 测试**相关内容已随 `5146f3b`（仅局域网无服务端架构，ADR 0008）整体移除，仅作历史记录，不再是当前功能或自检项；§6「各平台状态」与 Windows 回归的 219 项等数字也是迁移前的旧基线（迁移后为 177 项）。当前状态、基线与待办以 `15-handoff-prompt.md` 为准。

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
| Windows | **已完成**（除下述人工验证） | 215 项回归、真实剪贴板往返、真实 TLS 连接与文件传输 |
| Linux | **部分完成** | Go 协议内核 + 测试；会话/TLS/配对/发现运行时、后端 RPC、GUI 接线未实现 |
| macOS | **未实现** | 设计已写入 `02-design-and-platforms.md`；本环境无 Swift 工具链 |
| Android | **部分完成**（协议内核 + 应用层已编译，APK 已产出） | 协议内核 19 项向量测试；`:app:testDebugUnitTest` 178 项通过；`:app:assembleRelease` 产出 `dist/android/Paxclip-Android-3.1.6.apk`；真机与微信矩阵未实测 |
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

## M1.0 / M1.1 测试记录（2026-12-15）

**执行**：

```
cd <repo>
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run-WindowsRegressionTests.ps1
python -X utf8 tools/check-localization.py --strict
powershell -NoProfile -ExecutionPolicy Bypass -File tools/file-transfer-vectors/gen-v3-vectors.ps1
```

**结果**：全部通过。Windows 回归共 **205 项 PASS、0 项 FAIL**（新增 25 项）。语言包 `--strict` 报 0 缺失、
0 占位符不符、0 目录差异；向量生成脚本连续两次运行的三个 JSON 输出 md5 相同（逐字节可复现）。

### M1.0 契约与向量（9 项）

| 测试 | 覆盖 |
| --- | --- |
| HKDF-SHA256 matches the published RFC 5869 cases | 用 RFC 5869 用例 1/3 锚定派生，而不是自证 |
| the relay envelope vectors agree with the frozen profile | 共享密钥（独立 P-256 验算）、包裹 CEK、元数据密文与 tag、非接收方解不开 |
| the relay envelope refuses a tampered tag or iv | tag / IV / 密文 / 错密钥四种篡改全部拒绝 |
| the v3 metadata vectors agree with the other clients | 3 通过 + 9 拒绝，含 `meta_digest` 被篡改 |
| the sensitive filter vectors agree with the frozen order | 17 条判定 + 3 条整批规则，顺序敏感（隐藏优先于扩展名等） |
| the clip list has exactly seven states with the documented actions | 只有「已缓存」可复制、「等待下载」可下载、「失败」可重试 |
| a clip ledger round trips without losing its sources | 发送端保存源路径；接收端即使收到也不保存 |
| the clipboard guard only blocks a real change | 序列号 0 视为未知、不单独阻止；记下自己的写入序号 |
| legacy cache defaults move once and custom quotas stay | 旧 5 GB / 24 小时迁移一次；用户自选的 3 GB / 12 小时不动 |

### M1.1 Windows 最小改造（12 项）

| 测试 | 覆盖 |
| --- | --- |
| the file drop payload matches what Explorer expects | `CF_HDROP` + `Preferred DropEffect`；**断言不再附带 `UnicodeText`** |
| an announced clip stores metadata only until it is downloaded | 真 TLS 连接：公告后只有元数据、无缓存目录；下载后逐字节一致 |
| a pull refuses a source that changed after the announcement | 公告后改动源文件 → `source_changed`，0 字节落盘 |
| an unpaired device cannot announce a clip | 未配对在握手阶段被拒，接收端不写入任何公告 |
| an expired announcement is refused and reported | `clip_expired` |
| file transfer settings persist with safe defaults | 1 GB / 168 小时 / 20 MB / 自动写剪贴板关闭 |
| the file transfer settings page has useful help text | 新控件逐个有 F1 说明，且能往返缓存阈值、模式、黑名单、排除目录 |
| desktop dialog controls have tailored context help | 新窗口（跨设备文件列表）同样逐控件有说明 |
| history explanations are reserved for F1 help | 文件历史面板新增「跨设备文件…」入口，快捷按钮计数不变 |
| only copy operations are forwarded between devices | 既有语义保持 |
| a paired transfer delivers verified files and folders | 既有推送通路未受影响（仍走 v1 线缆） |
| clipboard text travels as a marked one-file transfer | 既有文本通路未受影响 |

### 缓存去重与引用计数（4 项）

| 测试 | 覆盖 |
| --- | --- |
| two clips with the same bytes share one physical copy | 同内容两个 clip：1 个 blob、2 个引用、物理空间只占一份 |
| deleting one clip leaves the other clip's file intact | 删除一条不影响另一条（硬链接是真文件） |
| a blob without references is reclaimed by the sweep | 引用归零后物理副本被回收，clip 自身文件仍在 |
| the blob index survives a restart and repairs itself | 索引重启后仍有效；blob 被外部删除时自检会清掉悬空条目 |

### M1.0 的 Go 端交叉验证

`ClipmanLinuxBackend/internal/filetransfer/v3_vectors_test.go` 读同一批向量，检查 ECDH/HKDF/AES-CBC/HMAC、
`meta_digest` 行格式与拒绝原因、过滤判定顺序。**结果通过**，但环境有限制：本机 Go 为 1.23，
而 `go.mod` 要求 1.25（`golang.org/x/net@v0.55.0` 亦如此），无网络无法取工具链。因此该测试是在只含
`protocol.go` 与向量测试的临时模块中以 Go 1.23 执行的，`package filetransfer` 与被测逻辑未改动；仓库的
`go.mod` 未改。装有 Go 1.25 的环境应直接 `go test ./internal/filetransfer/ -run 'V3|Relay|Hkdf|Filter'`。

### 未覆盖（如实记录）

- 两台真实设备的局域网公告/下载/配对与 Wi-Fi 切换：本机只能验证回环 TLS 与代码路径。
- 在资源管理器里人工按一次 Ctrl+V 落盘（既有结论仍然有效，本轮未重做）。
- 跨设备文件列表的按钮点击（下载在后台线程执行、打开/另存/删除）只做了构造与可用性判定断言。
- Android/Server 端：当时尚未实现；M1.2/M1.3 的结论见本文件后面的「M1.2 / M1.3 测试记录」。

## M1.2 / M1.3 测试记录（2026-12-15）

**执行**：

```
cd ClipmanServerLinux
python -m unittest -q test_clipman_server test_clipman_relay test_clipman_web

cd <repo>
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run-WindowsRegressionTests.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File ClipmanAndroid/verify-filetransfer-kernel.ps1
python -X utf8 tools/check-localization.py --strict
```

**结果**：

| 范围 | 命令 | 结果 |
| --- | --- | --- |
| Paxclip Server（既有 + 中转） | `unittest test_clipman_server test_clipman_relay test_clipman_web` | **85 项通过**，0 失败（其中中转 26 项） |
| Windows 客户端 | `Run-WindowsRegressionTests.ps1` | **215 项通过**，0 失败（M1.3 新增 8 项，发现层新增 2 项） |
| Android 协议内核（纯 Kotlin，无需 SDK） | `ClipmanAndroid/verify-filetransfer-kernel.ps1` | **19 项通过**（共享向量 9 项 + 缓存/信任库 5 项 + 收件箱 5 项） |
| Android 全量单元测试 + APK 构建 | `gradle :app:testDebugUnitTest` / `:app:assembleRelease` | **178 项通过**；`dist/android/Paxclip-Android-3.1.6.apk`（8.3 MB，调试证书签名） |
| 界面多语言 | `check-localization.py --strict` | 0 缺失、0 占位符不符 |

### M1.3 服务端中转（26 项，`test_clipman_relay.py`）

| 测试 | 覆盖 |
| --- | --- |
| every relay endpoint is absent while disabled | 关闭时全部 404，且不创建 `Relay/` |
| health reports relay as disabled / advertises capabilities | `RelayEnabled`、配额、TTL、块大小与既有字段共存 |
| an envelope reaches only its targets | 只有目标设备能收到 `envelope` 事件 |
| an envelope is stored opaque and outside the database root | 存盘为不透明 base64，且不生成 `Databases/` |
| creating the same envelope twice is idempotent | 重试不重复投递，`AlreadyCreated=true` |
| a transfer id cannot be claimed by another sender | 换发送者 → 409 |
| envelope validation rejects foreign and incomplete input | 空 recipients / 错目标 / 未知 mode / 超配额 / 大写 ID / 非 base64 → 400 |
| long poll returns as soon as an envelope arrives | 长轮询在事件到达即返回，早于 `wait` 超时 |
| chunks travel only between the two devices | 陌生人读 403、写 403；目标读取字节一致 |
| an identical chunk upload is accepted as unchanged | 幂等 `Unchanged=true` |
| different bytes for the same chunk replace it | 覆盖语义 |
| a chunk larger than the limit is refused | 413 |
| a request for an unknown chunk is a 404 | 404 |
| the quota stops new blocks without losing existing ones | 507，且已有块仍可读 |
| an expired transfer is swept and frees its space | 过期清理 |
| the quota evicts the transfer that expires first | 按到期时间驱逐 |
| a pull request reaches the sender | `pull_requested` 事件；陌生人 403 |
| acknowledging from every target clears the relay immediately | 全员签收即删，末事件为 `cleared` |
| a cancelling acknowledgement clears everything | 单个 `cancelled` 即删 |
| an invalid acknowledgement status is refused | 400 |
| the sender can cancel and only the sender | 非发送者 403，发送者删除成功 |
| a portrait of the transfer is available to participants | `GET /transfers/{id}` 返回信封与记账 |
| a pairing token is claimed once and reports both sides | 二次认领 409，`Claim.proof` 可读回 |
| an unknown pairing token is a 404 | 404 |
| a pairing token requires a valid device identity | 非法 pin → 400 |

### M1.3 Windows 客户端（8 项，`tests/FileTransferRelayTests.cs`）

| 测试 | 覆盖 |
| --- | --- |
| relay chunk vectors agree with the frozen profile | `relay-chunk-cases.json` 逐字节一致；错槽位被拒 |
| a relay envelope opens only for the devices it was wrapped for | 两目标信封、元数据摘要跨加密保持、非目标设备被拒 |
| a revoked device is not wrapped into a new envelope | 仅剩被撤销设备时拒绝生成信封；`RelayTargets()` 同步收缩 |
| a pairing code round trips through its QR text | `paxclip-pair://1/...` 编解码、服务器提示、指纹分组 |
| a tampered pairing proof is refused | 跨设备 ID / 垃圾签名均被拒且不抛异常 |
| the relay client speaks HTTP/1.1 to a server | 真实 socket：信封 POST、分块 PUT/GET（二进制不变）、事件解析、设备头 |
| the relay client reports an exhausted quota | 507 → `relay_quota_full`，保留 HTTP 状态 |
| relay settings stay off until asked for | 默认关闭；缺地址/令牌时无客户端；TTL 夹取到 168 |

### 发现层对齐（2 项，`tests/FileTransferDnsTests.cs`）

| 测试 | 覆盖 |
| --- | --- |
| the announcement publishes the pin and v3 support | `v` 仍是 `file-transfer/1`（旧版本只认它）；`v3=1`、`pin=`、`cap` 同时含 `offer` 与 `metadata-first` |
| a peer that announces v3 is discovered with its pin | 合成 v3 通告被接受：名称/端口/地址、`SupportsMetadataFirst`、pin 全部记录，且不误加 direct-send 能力 |

### M1.2 Android 协议内核（19 项）

| 测试 | 覆盖 |
| --- | --- |
| metadataVectorsMatchTheFrozenValidation | `v3-meta-cases.json` 全部通过/拒绝原因一致 |
| anEditedFileTableIsRefusedByItsDigest | 改一个文件名即 `meta_digest_mismatch` |
| sensitiveFilterVectorsAgreeWithTheFrozenOrder | `filter-cases.json` 17 条判定 + 顺序 + 原因码 |
| batchVectorsDecideTheWholeSelection | 3 条整批规则 |
| relayEnvelopeVectorsAgreeWithTheFrozenProfile | 共享密钥、包裹 CEK、元数据密文与 tag 全部一致 |
| relayChunkVectorsBindEveryChunkToItsSlot | 分块密文一致；AAD 错槽位被拒 |
| anEnvelopeOpensOnlyForItsRecipient | 非收件人 `not_a_recipient`；换密钥无法开块 |
| aRevokedDeviceIsNotWrappedIntoANewEnvelope | 撤销后拒绝生成信封 |
| theJsonReaderRefusesWhatTheContractForbids | 重复键、尾随内容、超大整数 |
| aVerifiedFileIsStoredOnceAndSharedByDigest | 同内容一个物理副本、删除单条不减引用 |
| aFileThatDoesNotMatchItsDigestIsNeverStored | `chunk_auth_failed` 且不留残件 |
| retentionAndQuotaBothReleaseSpace | 配额回收 |
| theLedgerSurvivesARestart | 台账重载 |
| onlyAllowedDevicesAreRelayTargets | 撤销持久化、指纹分组 |
| anAnnouncementBecomesAWaitingEntry | 公告落成“等待下载”条目，元数据可读回 |
| aCachedEntryKeepsItsFilesWhenTheAnnouncementRepeats | 已缓存条目不因重复公告丢失文件 |
| anExpiredAnnouncementIsNeverLeftWaiting | 过期公告直接落为“已过期” |
| theInboxSurvivesARestart | 收件箱重载与删除 |
| aDamagedInboxFileStartsEmptyInsteadOfCrashing | 损坏台账不致崩溃 |

### M1.2 Android 端仍未实测（不得当作已通过）

- **无法在本机构建 APK**：本机没有 Android SDK（`ANDROID_HOME` 为空、无 `android.jar`、无 `gradlew`），
  `./gradlew test` 与 `assembleDebug` 均未运行。因此**没有任何 Android 界面/服务/清单的编译结论**。
- 只有协议内核（纯 Kotlin + JCA）是真实编译并跑通向量的；Android 相关的
  `FileTransferIdentity`、`FileTransferTls`、`FileTransferPuller`、`FileTransferForegroundService`、
  `FileClipboardAdapter`、`FileTransferInboxScreen`、清单与 `file_paths.xml` **未经编译验证**。
- **微信 PDF 真机矩阵未执行**：没有真机。矩阵模板见 `14-android-device-matrix.md`，
  每一条都必须由人填写实测结论，不得预填“通过”。
- 本轮新增的 `FileTransferDiscovery.kt`（`NsdManager`）、`FileTransferInboxScreen.kt` 的设备区与
  `MainActivity` 的设置入口同样**未经编译**；`NsdManager` 只能在真机上验证，无法用 JVM 测试替代。
- 因此 M1.2 的准确状态是：**协议内核已完成并验证；发现与界面入口已接线，Android 应用层仍未经编译与真机验证**。

## M1.2-b 测试记录（2026-12-15）

本轮补齐了 Android TLS 监听端点（`FileTransferListener`）、免码配对服务端（`FileTransferPairingServer`）、v3 `clip_meta` 公告接收、v1 `transfer` 推送接收（`FileTransferPushReceiver`）、`FileTransferPuller` 线上帧与续传修复、`NsdManager` 服务广播与线程安全刷新（`FileTransferDiscovery`）、前台服务收件生命周期（`FileTransferForegroundService` / `FileTransferRuntime`）以及收件箱开关/配对审批弹窗/SAF 另存界面（`FileTransferInboxScreen`）。

同时定位并修复了一处跨端配对证明历史偏差：Windows 原 `FileTransferKeyAgreement.DeriveSharedSecret` 使用 `ECDiffieHellmanCng.DeriveKeyMaterial`（返回 `SHA-256(Z)` 而非原始 X 坐标 `Z`），且 `FileTransferPairing.DeriveProof` 分配 `sharedSecret.Length + 16` 缓冲区导致 14 字节 `"clipman-pair/1"` 末尾多出 2 个 `0x00` 字节。现已改为 `DerivePairingKey`（`DeriveKeyFromHash` 直接以原始 `Z` 拼接 `"clipman-pair/1"`）与精确长度拷贝，并与新增共享向量 `tools/file-transfer-vectors/pair-proof-cases.json`、Go 后端及 Android 端完全一致（Windows 既已配对的 `paired-devices.json` 条目不受影响，新配对可在 Windows ↔ Android / Linux / macOS 间互通）。

### 执行命令与结果（自动化已验证）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools/file-transfer-vectors/gen-v3-vectors.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run-WindowsRegressionTests.ps1
cd ClipmanServerLinux; python -m unittest -q test_clipman_server test_clipman_relay test_clipman_web
powershell -NoProfile -ExecutionPolicy Bypass -File ClipmanAndroid/verify-filetransfer-kernel.ps1
$env:JAVA_HOME = 'E:\Program Files\Java\jdk-17'
gradle.bat :app:testDebugUnitTest :app:assembleRelease --no-daemon --console=plain
aapt2.exe dump badging ClipmanAndroid/app/build/outputs/apk/release/app-release.apk
apksigner.bat verify --verbose ClipmanAndroid/app/build/outputs/apk/release/app-release.apk
python -X utf8 tools/check-localization.py --strict
```

| 范围 | 命令 / 目标 | 结果 |
| --- | --- | --- |
| 共享向量可复现性 | `gen-v3-vectors.ps1` 连续执行两次 | `VECTORS_IDENTICAL=True`（5 份 JSON SHA-256 逐字节一致） |
| Windows 回归测试 | `tests/Run-WindowsRegressionTests.ps1` | **219 项通过**，0 失败（新增配对证明向量 + 2 项 mDNS 分包合并 + 1 项 `DeviceId` 去重测试） |
| 跨进程互通集成（C# ↔ Kotlin） | `tests/Run-CrossPlatformInteropTests.ps1` | **8 项全部通过**，0 失败（Windows Schannel ↔ JDK 17 JCA 真实 `127.0.0.1` 双向 TLS 互打） |
| Paxclip Server | `unittest test_clipman_server test_clipman_relay test_clipman_web` | **85 项运行，OK（skipped=5）** |
| Go 向量子集（隔离模块） | `go test -v ./internal/filetransfer`（临时 `go 1.23` 模块） | **18 项通过**，0 失败（含 `TestPairProofVectors`） |
| Android 协议内核 | `ClipmanAndroid/verify-filetransfer-kernel.ps1` | **26 项通过**，0 失败（新增帧号、`pair-proof-cases.json`、`FileTransferFrames`、`FileTransferManifest`、`FileTransferDns`、`acceptText`） |
| Android 完整单元测试 | `:app:testDebugUnitTest` | **209 项通过**，0 失败，0 错误，0 跳过（含新增回环 mTLS 24 项） |
| Android Release APK | `:app:assembleRelease` + `dist/android/Paxclip-Android-3.1.6.apk` | 构建成功（8,400,364 字节）；`aapt2` 与 `apksigner` 校验通过 |
| Windows 桌面产物 | `Build.ps1 -DesktopOnly -OutputPath dist/Clipman-Windows-x64-3.1.17-m12e/clipman.exe` | 构建成功（1,228,800 字节，含 `DeriveProof`、mDNS 查询/合并、`DeviceId` 去重、`already_paired` 端口修复与 `relay_pub` 交换修复） |
| 界面多语言 | `tools/check-localization.py --strict` | 0 缺失、0 占位符不符、0 目录缺口 |

APK 检查摘要：
- `aapt2 dump badging`：`package: name='app.clipvault' versionCode='34' versionName='3.1.6'`, `minSdkVersion:'26'`, `targetSdkVersion:'35'`, `compileSdkVersion:'35'`, `application-label:'Paxclip'`
- `apksigner verify --verbose`：`Verifies`，`Verified using v2 scheme (APK Signature Scheme v2): true`，`Number of signers: 1`

### M1.2-b 新增自动化测试覆盖

| 测试类 | 项数 | 覆盖要点 |
| --- | --- | --- |
| `FileTransferDnsTests`（Windows 新增 2 项） | 2 | 分包 mDNS（先 `PTR` 后 `SRV`+`TXT`+`A`）合并发现；后续 `A` 记录补全先收到的 `SRV`+`TXT` 设备 |
| `FileTransferContractTest`（内核新增 6 项） | 6 | 冻结帧号与 `ModeClipMeta`、`pair-proof-cases.json` 跨端证明、`FileTransferFrames` 44 字节块头编解码、`FileTransferManifest` 摘要与路径安全、`FileTransferDns` 查询/公告编解码往返 |
| `FileTransferInboxStoreTest`（内核新增 1 项） | 1 | `acceptText` 文本剪贴板条目持久化（不落文件路径） |
| `FileTransferListenerTest`（回环 mTLS） | 10 | 未配对设备发 `clip_meta`/`transfer`/`pull` 立即 `pair_required` 断连；`pair_request` 批准持久化及二次 `already_paired`；拒绝/错证明/错 `device_id`/并发 `pairing_busy`/撤权 `receive_disabled`；`clip_meta` 先落盘后 ACK 及 4 类校验拒因；拒绝 `pull` |
| `FileTransferPairingClientTest`（回环 mTLS） | 3 | 手机端主动发起 `pair_request`：批准后双端写信任库（含 `listen_port` 与 `relay_pub`）及二次 `already_paired`、拒绝后双端不落盘、pin 不符 TLS 拒绝 |
| `FileTransferPushReceiverTest`（回环 mTLS） | 5 | v1 多文件+0 字节推送与七状态流转；篡改分块拒收不落盘；整文件摘要不符删临时文件；路径穿越/反斜杠/`CON.txt` 拒绝；断线按已校验分块断点续传 |
| `FileTransferPushSenderTest`（回环 mTLS） | 2 | 手机端 `sendText` 投递 UTF-8 文本且不生成缓存文件；`sendFile` 多分块推送至缓存入库 |
| `FileTransferPullerTest`（回环 mTLS） | 4 | 对接 Windows v3 `pull` 线协议（44 字节块头、穿插 `TASK_STATE_UPDATE` 与 `PING`/`PONG`、`ENTRY_COMPLETE` 校验）；错整文件摘要/错块摘要拒绝落盘；按对齐前缀截断尾部并断点续传 |
| `Run-CrossPlatformInteropTests.ps1`（C# ↔ Kotlin 跨进程） | 8 | ① UDP/mDNS 编解码互通；② 双端未配对拒绝；③ PC→手机配对拒绝/批准/重复及 `relay_pub` 交换；④ 手机→PC 配对拒绝/批准/重复及 `listen_port` 保留；⑤ PC→手机文本（`payload="text"`，缓存 0 字节）；⑥ PC→手机多文件+0 字节+中文名推送；⑦ PC→手机 v3 公告+按需拉取+`source_changed` 拒拉；⑧ 手机→PC 文本与文件推送 |

### 小米 `M2101K9C` 真机无线 ADB 全链路实测（2026-12-16 追加）

在真实设备 **Xiaomi `M2101K9C`**（Android 13 / SDK 33，MIUI 14 `V140`，`wlan0: 192.168.8.107`，微信 `8.0.69`）安装 `dist/android/Paxclip-Android-3.1.6.apk`（`app.clipvault`）后，与局域网 Windows 测试桩（`192.168.8.103`，Schannel）实测通过以下项目：

1. **AndroidKeyStore 真机 TLS 与单卡局域网发现**：开启接收开关后 `FileTransferForegroundService`（`foregroundId=4201`）稳定运行；Windows 端首次查询即发现单一 `M2101K9C` 记录（无蜂窝 IP 泄露），手机端以单一卡片发现 Windows 端（`count=1`）。
2. **真机双向免码配对**：
   - PC → 手机：`M2101K9C` 弹出包含设备名、IP、8 组指纹及 45s 倒计时的 `Approve` 弹窗，确认后双端写入信任库（`trustCount=1`，正确保存手机监听端口）。
   - 手机 → PC：手机端点击 `Pair` 向 `WIN-B-*` 发起配对，Windows 端写入信任库并完整保留手机监听端口与 `relay_pub`，手机卡片状态转为 `Paired` 并显示 `Send clipboard` / `Send file`。
3. **原生文本与小文件收发、打开、分享与 SAF 另存**：
   - Windows `SEND_TEXT`（`"Paxclip 实测文本 Hello 2026"`，23 字符）在手机端生成原生 `Clipboard text` 卡片（`Copy text` / `Share` / `Remove`，未生成 `.txt` 文件）。
   - 50 KB `test-small.pdf` 自动入库 `Cached`，`Copy as file` 提示 `"Copied. Paste it in another app."`，`Open` 唤起系统 `MiuiResolverActivity`（含「小米PDF查看器」），`Share` 唤起 `MiuiChooserActivity`（携带 `0-test-small.pdf`），`Save` 经 `com.google.android.documentsui` 保存至 `/sdcard/Download/0-test-small.pdf` 且 `sha256sum` 与 Windows 源文件逐字节一致。
   - 手机点击文本卡片 `Copy text` 后，在已配对桌面卡片点击 `Send clipboard`，Windows 端通过 `WAIT_RECEIVED` 原样收到 `payload=text` 的 UTF-8 `"Paxclip 实测文本 Hello 2026"`，手机界面提示 `"Sent clipboard text to ..."`。
4. **>20 MB 大文件 `on_demand` 按需拉取**：Windows `ANNOUNCE_CLIP` 通告 21.0 MB（22,020,096 B）`test-large.pdf` 后，手机显示 `Waiting for download`，点击 `Download` 后耗时 **5.5 秒** 拉取校验完成并转为 `Cached`。
5. **未配对 / 换身份拒绝**：新证书身份 `WIN-RK-*` 在手机端显示 `Not paired with this phone.` 且无传输入口，其发起的 `ANNOUNCE_CLIP` 与 `SEND_FILES` 均被 `pair_required` 拒绝、不产生收件箱条目；全过程 `logcat -d -s PaxclipFileTransfer:V AndroidRuntime:E` 无未捕获异常。
6. **真机实测期间定位并修复的 Android 发现缺陷（`ClipmanAndroid/app/src/main/java/me/onj/clipman/filetransfer/android/FileTransferDiscovery.kt`）**：
   - 同端点 UDP 去重 + 45s UDP TTL 清理 + 在线 UDP 记录优先覆盖过期 `NsdManager` 缓存，消除同一 `IP:port` 同时出现已配对与未配对两张卡片的问题；
   - 将 `PaxclipUdpAdvertiser` 与 `PaxclipUdpBrowser` 收到的 UDP `5399` 报文经进程内分发总线共享给所有活跃广播器/浏览器，避免同进程双 socket 抢占端口导致发现延迟。

### 仍需人工或后续里程碑验证的部分

- `14-android-device-matrix.md` 行 1–3 中微信聊天气泡长按粘贴与微信内点击发送联系人未由自动化操作代点（需人在微信内实际确认）。
- 手机端多文件浏览器勾选 `Send file`（依赖真机系统文件选择器交互选择文件）与行 9 蜂窝网络 Relay 中转（需 M1.3 服务器）未在本轮实测；**本轮范围外（未实现）** 仍为手机端 `pull` 服务端、手机侧 Relay、Android 多语言包、Cut 语义、文件夹跨端同步。

## M1.2-c 测试记录（2026-12-16）

M1.2-c 让手机成为**发送端**：多选文件 → 按大小策略决定「立即推送」还是「公告后按需下载」，并且手机自己承担 `pull` 服务端的角色，让桌面把字节拉走。M1.2-b 时这一侧只有一段固定的拒绝文案（`This phone does not serve outbound pull requests.`），现已替换为真实的会话实现。

### 新增模块（Android）

| 文件 | 层 | 职责 |
| --- | --- | --- |
| `filetransfer/FileTransferOutboxStore.kt` | 内核 | 公告台账：`clip_id` → meta、逐条源文件路径、状态（`WAITING_DOWNLOAD` / `TRANSFERRING` / `SERVED` / `FAILED` / `EXPIRED` / `CLEANED`）、到期与回收 |
| `filetransfer/FileTransferClipAnnouncer.kt` | 内核 | 由暂存文件构建 `FILE_CLIP_META`（只读名称/大小/修改时间，小文件才计算摘要），并发起 `HELLO(clip_meta)` → `HELLO_ACK` → 帧 26 → 帧 27 |
| `filetransfer/FileTransferPullServer.kt` | 内核 | `pull` 服务端：按请求段读源文件、每块 SHA-256、`ENTRY_COMPLETE` 复核整文件摘要、原因码与桌面逐字一致 |
| `android/FileTransferStaging.kt` | 平台 | SAF 多选 → 拷入 `files/file-transfer/outbox/<clip_id>/`（名称净化、重名/密钥类扩展名拒绝、大小上限） |
| `android/FileTransferOutbox.kt` | 平台 | 进程内唯一台账实例，供发送器、监听器与界面共享 |
| `android/FileTransferSender.kt` | 平台 | 一次发送的编排：暂存 → 策略判定 → 推送或公告 → 失败时清理暂存 |

修改：`FileTransferListener`（新增 `outboxStore`/`onClipServed`，`pull` 分支落地、`pull` 不再被「接收开关」挡下）、`FileTransferForegroundService`（接台账、按结果回写状态、启动时回收）、`FileTransferPushSender`（新增 `sendFiles`，一次清单装多文件；`sendFile` 改为单文件封装）、`FileTransferInboxScreen`（多选文件选择器、`Offered by this phone` 区、撤回）、`verify-filetransfer-kernel.ps1`（新增 3 个内核源文件与 2 个测试类）。

### 契约与取舍

- **暂存而非直读 `content://`**：`pull` 可能在公告后数分钟才发生，SAF 授权可能已失效，因此先复制到应用私有目录，并让公告的 `size`/`modified_unix_ms` 与暂存副本一致。
- **大小策略沿用桌面**：`FileTransferFilter.modeForSelection` 判定 `auto_cache` → 走 v1 推送（字节立刻过去）；`on_demand` → 公告 + 桌面按需拉取。默认阈值仍是 20 MB / 7 天。
- **`pull` 的门槛是配对，不是接收开关**：拉取是手机自己在供应已经公告出去的文件，与「是否接收对方的文件」无关（与 Windows `FileTransferEndpoint.HandleV3` 一致）。`receiveAllowed=false` 仍可下载，已用回环测试固定。
- **早期拒绝同时发 `ERROR` 与 `TASK_STATE_UPDATE`**：`clip_unknown` / `clip_expired` / `clip_unreadable` / `mode_not_supported` 先写 `ERROR`，让只读 `ERROR` 的对端立刻拿到原因；桌面原先在这种情形只会看到 `sender_disconnected`。这是新增的诊断信息，不改任何既有帧格式。
- **多文件一次清单**：`sendFiles` 让「选 3 个小文件」到桌面是一个条目，而不是 3 条。

### 执行命令与结果（自动化已验证）

| 范围 | 命令 / 目标 | 结果 |
| --- | --- | --- |
| Android 协议内核 | `ClipmanAndroid/verify-filetransfer-kernel.ps1` | **46 项通过**，0 失败（新增 `FileTransferOutboxStoreTest` 9 项、`FileTransferPullServerTest` 11 项） |
| Android 完整单元测试 | `:app:testDebugUnitTest` | **244 项通过**，0 失败，0 错误，0 跳过（本轮新增 27 项：outbox 9 + pull server 11 + 回环 mTLS 5 + 多文件推送 2） |
| 跨进程互通（C# ↔ Kotlin） | `tests/Run-CrossPlatformInteropTests.ps1` | **10 项全部通过**（新增：手机公告 → Windows `FileTransferPullClient` 拉取校验，手机多文件推送） |
| Windows 回归 | `tests/Run-WindowsRegressionTests.ps1` | **219 项通过**，0 失败（未改 Windows 源码，未退化） |
| Paxclip Server | `unittest test_clipman_server test_clipman_relay test_clipman_web` | **85 项运行，OK（skipped=5）**（未触及中转代码） |
| 界面多语言 | `python -X utf8 tools/check-localization.py --strict` | 0 缺失、0 占位符不符、0 目录缺口（Android 目录 678 条） |
| Android Release APK | `:app:assembleRelease` → `dist/android/Paxclip-Android-3.1.7.apk` | 构建成功（8,433,296 字节）；`aapt2` 报 `versionCode='35' versionName='3.1.7'`，`apksigner` 报 `Verifies` / v2 签名 |

### 本轮新增自动化覆盖

| 测试类 | 项数 | 要点 |
| --- | --- | --- |
| `FileTransferOutboxStoreTest` | 9 | 公告只带名称/大小/摘要（小文件有摘要、大文件无摘要）；重名、缺文件、错 `clip_id` 拒绝；台账重启后仍可取源路径；到期后置 `EXPIRED` 并回收暂存；孤儿目录清理不误删在用目录；撤回与 `SERVED` 记录 |
| `FileTransferPullServerTest` | 11 | 三段分块按序供应并拼回原文；0 字节文件按 1 个空块；`clip_unknown`/`clip_expired`/`clip_mismatch`/`entry_out_of_range`/`chunk_out_of_range`/`chunk_request_invalid`/`source_missing`/`source_changed`（长度变化与同长度内容变化两条路径）、`unexpected_frame`、`mode_not_supported`；对端取消 → `CANCELLED`；对端断连 → `peer_closed` 且台账仍为 `WAITING_DOWNLOAD` |
| `FileTransferServeAndAnnounceTest`（回环 mTLS） | 7 | 桌面用真实 `FileTransferPuller` 从手机拉取并逐字节比对；未配对设备 `pair_required` 且不落盘；`receiveAllowed=false` 仍可下载；撤回后 `clip_unknown`；公告落到对端收件箱为 `WAITING_DOWNLOAD`（不缓存字节）、重复公告 `already_cached`、随后可拉取；未配对桌面拒绝公告；应答身份不符 `device_mismatch` |
| `FileTransferPushSenderTest`（新增 2 项） | 4 | `sendFiles` 两文件（含 0 字节）作为**一个** clip 落到收件箱；重名在发送前就被拒绝 |
| `Run-CrossPlatformInteropTests.ps1`（新增 2 项） | 10 | ① 手机公告 260 KB + 文本 → Windows 归档 `CACHED`，两文件 SHA-256 逐个比对，手机台账转 `SERVED` 并记录下载方名称；② 手机一次推送两文件（含 0 字节）→ Windows 单次 `WAIT_RECEIVED` 收齐 |

### 明确未验证（不得当作已通过）

- **真机未复测**：本轮没有连接真机，手机 ↔ 桌面的 Wi-Fi 实测（含文档选择器交互、多选、>20 MB 文件的公告 + 桌面拉取、`Offered by this phone` 区的显示与撤回）**尚未在真机上跑过**。自动化证明的是两端实现按契约互通（C# Schannel ↔ JDK JCA，`127.0.0.1` 真实 mTLS），不是 Wi-Fi 链路、Doze/省电策略与厂商 ROM 行为。
- 手机侧 `pull` 仍只校验「对方已配对」，严格授权名单（例如按设备限制可拉取的 `clip_id`）留待 M1.3 之后的收口项。
- 手机仍是「接收开关打开时」才持有监听端点，因此关闭接收后桌面无法再拉取已公告的文件；界面已把这类记录显示为仍在等待并在到期后回收，但没有独立的「供应开关」。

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
