# 技术设计与平台适配

本文件说明 File Transfer Engine 的结构、与现有 Clipman 的接缝、以及各平台目前的状态。

---

## 1. 模块划分（不含 UI）

| 设计文档中的模块 | 实现位置 | 职责 |
| --- | --- | --- |
| **FileManifest** | `src/FileTransferScanner.cs`、`src/FileTransferManifest.cs`、`src/FileTransferManifestRules.cs`、`src/FileTransferStreamScanner.cs`、`src/FileTransferStreamManifest.cs`、`src/FileTransferStreamIndexTable.cs`、`src/FileTransferStreamSpill.cs` / Go `internal/filetransfer/manifest.go` | 扫描选区、建立目录树、流式 SHA-256、空目录、特殊文件跳过、链接防护、上限检查；v2 的 stat 快照与收发两侧的条目索引落盘 |
| **DeviceDiscovery** | `src/FileTransferDns.cs`、`src/FileTransferDiscovery.cs` | mDNS/DNS-SD 通告与查询，维护在线设备 |
| **DeviceSecurity** | `src/FileTransferIdentity.cs`、`src/FileTransferKeyAgreement.cs`、`src/FileTransferPairingSession.cs` | 设备证书、pin 信任库、配对证明、TLS 参数 |
| **FileTransferEngine** | `src/FileTransferSession.cs`、`src/FileTransferReceiverSession.cs` | 握手、Manifest 交换、分块推送、逐块确认、整文件校验、取消/过期 |
| **TransferCache** | `src/FileTransferCache.cs`、`src/FileTransferTaskStore.cs` | 任务目录、配额、保留期、剪贴板引用保护、断点状态 |
| **RemoteClipboard** | `src/FileTransferService.cs`、`src/FileTransferClipboardAdapter.cs` | 接收完成 → 发布剪贴板、回环抑制、保护缓存路径 |
| **PlatformClipboardAdapter** | Windows：`FileTransferClipboardAdapter` + `ClipmanApplicationContext.WriteReceivedFilesToClipboard` | CF_HDROP 写入，泛化逻辑与平台 API 分离 |
| 协议常量与帧 | `src/FileTransferProtocol.cs`、`src/FileTransferFrames.cs`、`src/FileTransferJson.cs`、`src/FileTransferStates.cs`、`src/FileTransferPathPolicy.cs`、`src/FileTransferHashing.cs` | 与平台无关的契约 |
| **元数据先行（v3，M1.1）** | `src/FileTransferMeta.cs`、`src/FileTransferClipAnnouncer.cs`、`src/FileTransferClipStore.cs` | `FILE_CLIP_META` 的字段、`meta_digest`、校验顺序与原因码；公告会话；发送端/接收端各自的公告台账 |
| **按需拉取（v3，M1.1）** | `src/FileTransferPullServer.cs`、`src/FileTransferPullClient.cs`、`src/FileTransferPullTarget.cs` | `pull` 会话的收发两端：范围请求、逐块校验、stat 复核、整文件摘要确认后才落位 |
| **传输前过滤与策略** | `src/FileTransferFilter.cs`、`src/FileTransferDefaults.cs` | 敏感过滤判定顺序、20 MB / 1 GB / 7 天默认值、旧设置的一次性迁移 |
| **缓存去重与引用计数** | `src/FileTransferBlobIndex.cs` | 按 SHA-256 内容寻址的 `blobs/<sha256>` + 硬链接；引用计数、孤儿回收、启动一致性自检 |
| **剪贴板防覆盖** | `src/FileTransferClipboardGuard.cs` | `GetClipboardSequenceNumber` 比对；自动写剪贴板默认关闭 |
| **Relay 信封密码** | `src/FileTransferCrypto.cs` | ECDH P-256 + SHA-256(Z) + HKDF-SHA256 + AES-256-CBC/HMAC-SHA256（ADR-0005） |
| **跨设备文件列表** | `src/FileTransferClipStates.cs`、`src/FileTransferClipCenterForm.cs` | 七状态与可用操作的唯一判定；下载/复制/打开/另存/删除入口 |

### 1.1 为什么是这些文件

- 仓库的构建脚本（`Build.ps1:150`、`tests/Run-WindowsRegressionTests.ps1:26`）以**非递归** `Get-ChildItem src -Filter *.cs` 收集源文件。新代码全部平铺在 `src/`，命名统一 `FileTransfer*`，因此**不需要改动构建脚本**（只改了测试脚本的 sources 列表以加入新测试文件）。
- 传输核心不依赖 WinForms，因此可以在回归测试中以控制台方式直接调用（`FileTransferSession.Send/Receive`）。
- 只有剪贴板写入与窗口相关代码落到 `ClipmanApplicationContext`、`PreferencesForm` 等既有类里，并且全部包在 `settings.FileTransferEnabled` 之后。

### 1.2 运行时对象图

```
ClipmanApplicationContext
├─ fileEventStore (既有，机器本地文件历史，未改动)
├─ fileTransfer : FileTransferService
│   ├─ FileTransferIdentity  (Identity/identity.bin + identity.json)
│   ├─ FileTransferTrustStore (paired-devices.json)
│   ├─ FileTransferCache     (FileTransferCache/incoming/<transfer_id>/…)
│   ├─ FileTransferHistoryStore (file-transfer-history.json)
│   ├─ FileTransferEndpoint  (TcpListener + SslStream，入站)
│   ├─ FileTransferDiscovery (UDP mDNS 通告/查询)
│   └─ sender worker         (有界并发，§ 见下)
└─ invoker (既有 Control，用于跨线程封送)
```

线程模型：

- **入站**：accept 线程接受连接后交给线程池；同时最多 2 个入站会话（`MaximumInboundSessions`），超出的直接关闭。
- **出站**：单个 worker 线程从队列取任务，最多按 `FileTransferMaxConcurrentTransfers` 并行执行；每任务一个线程池工作项。
- **剪贴板写入**必须回到 UI 线程：`PublishReceivedFiles` 通过既有 `invoker.BeginInvoke` 封送，并等待最多 10 秒。
- **维护**：`System.Threading.Timer` 每 10 分钟做一次过期清理与配额回收，并修剪已完成的活动记录。

---

## 2. 与现有功能的接缝（Windows）

| 位置 | 改动 | 影响 |
| --- | --- | --- |
| `ClipmanApplicationContext.HandleClipboardUpdate` 文件分支 | 在既有的 `HandleCapturedFileEvent` 之后追加：若启用且**不是**「保存当前剪贴板」这类显式捕获，则 `QueueClipboardCopy(files, operation)` | 只在 `Copy` 语义下工作；`Move` 一律不发 |
| `MyClipboard` 写入路径 | 新增 `WriteReceivedFilesToClipboard`，复用既有 `SetClipboardIgnoringNotification` | 自写剪贴板不会触发再次捕获（另加 10 秒路径指纹兜底） |
| `ApplyPreferences` | 复制 9 个新设置字段，并调用 `fileTransfer.ApplySettings()`（按需启停监听） | 既有字段顺序与语义不变 |
| `PreferencesForm` | 新增第 7 个页签（Ctrl+7），构造参数追加可选 `FileTransferService` | 既有 6 页、既有快捷键、既有帮助文本不变；`LastPreferencesTab` 上界 5 → 6 |
| `Models.cs` / `SettingsStore.cs` | 9 个设置字段 + 归一化（范围钳制、默认缓存目录） | 旧版本读新设置会忽略未知字段；新版本读旧设置走默认值；`.clipdb` 未改 |
| `dispose` | 释放服务、监听与发现 | 无 |

**没有改动**：`.clipdb` 容器格式、`ServerStorageClient`、`clipman_server.py`、`ClipSync`、`ClipMerge`、快捷键、Quick Paste/Quick Clip。

### 2.1 回环抑制的三道保险

1. `SetClipboardIgnoringNotification`：写入后记录剪贴板序列号，监听器看到该序列号直接忽略。
2. `FileTransferService.IsOwnClipboardWrite`：10 秒内路径集合完全相同的文件事件直接丢弃（防止 OLE 刷新等边界情况）。
3. 协议层面：接收方不转发收到的文件（`operation` 只有 `copy`，且远程事件不进入本机文件历史）。

### 2.2 缓存与剪贴板引用的竞态

Explorer 在**粘贴时**才读取文件内容。因此：

- 发布后调用 `cache.ProtectAll(paths, now + retention)`；
- 清理器（过期清理、配额回收、手动清缓存）都先检查 `IsProtected`（含子路径）；
- 已发布但未粘贴的文件在保留期内不会被删；超过保留期且不再被剪贴板引用才回收。

---

## 3. 数据文件布局

| 文件/目录 | 位置 | 内容 |
| --- | --- | --- |
| `identity.bin` | `<data>/Identity/` | DPAPI 加密的 PFX（设备证书 + 私钥） |
| `identity.json` | `<data>/Identity/` | `device_id`、`certificate_pin`、名字、创建时间 |
| `paired-devices.json` | `<data>/` | 已配对设备：id、名字、pin、地址、端口、首选标记、时间 |
| `file-transfer-history.json` | `<data>/` | 最多 100 条传输记录（方向、设备、大小、状态、原因、峰值速度） |
| `FileTransferCache/incoming/<transfer_id>/` | 用户可配置 | 接收中的 `*.clipvault-part` 与已校验文件 |
| `FileTransferCache/incoming/<transfer_id>/transfer-state.json` | 同上 | Manifest、已收块、已完成条目、待发布路径、状态 |
| `FileTransferCache/blobs/<sha256>` | 缓存根 | 校验通过的物理副本；每个 clip 条目是与它的硬链接（卷不支持硬链接时退化为普通副本） |
| `FileTransferCache/blob-index.json` | 缓存根 | `{sha256, size, refs:[clip_id]}`；无引用即回收，启动/维护时自检 |
| `file-clips-outgoing.json` | `<data>/` | 本机公告出去的 clip：元数据、**源路径（只在本机）**、状态、过期时间 |
| `file-clips.json` | `<data>/` | 收到的公告：元数据、缓存路径、状态；**永不保存对端路径** |

`<data>` 即 `SettingsStore.SettingsDirectory`（便携版为 `Settings/`，否则为用户选择的资料夹）。

---

## 4. 平台状态

| 平台 | 状态 | 已实现 | 待完成 | 说明 |
| --- | --- | --- | --- | --- |
| **Windows** | **v1/v2 已完成（本机验证）+ M1.1 与 M1.3 已落地（自动测试通过）** | 既有：捕获 CF_HDROP、`Preferred DropEffect` 判定、发送、接收、校验、CF_HDROP 发布、设置页、配对/设备/历史窗口、发现。M1.1 新增：剪贴板交付默认关闭 + Clipboard Guard、v3 公告与按需拉取、敏感过滤与 20 MB/1 GB/7 天默认值（仅新装或未定制）、七状态跨设备文件列表、`CF_HDROP` 不再附带纯文本路径 | 两台真机的局域网配对/传输、Wi-Fi 切换、资源管理器人工 Ctrl+V | 见 `04-test-report.md` §M1.1、`12-file-transfer-3-contract-freeze.md` |
| **Linux** | **v1 + v2 已完成（Go 内核与 RPC 测试通过）** | Go：TLS 1.2+ 双向证书、身份与信任库、配对（数字码与请求批准）、mDNS 发现（5399/5353 + 组播加入）、发送/接收会话、断点续传缓存、历史与配额、后端 RPC 与事件；**v2：`OFFER`/窗口化清单/直写落盘/续传/未完成分片台账/会话授权/帧表修正**；GTK：首选项页、设备/配对/活动窗口、剪贴板发布与自动收发；界面中文本地化复用 `locales/zh-CN.json` | GTK 直传界面（offer 保存对话框、发送入口、未配对开关）；实机双机 Explorer/Nautilus 人工粘贴验证 | 见 `04-test-report.md`、`10-go-direct-send-report.md` |
| **macOS** | **v1 + v2 已完成（Swift）** | `ClipmanCore`：缓存、清单、接收器、发送会话、状态机、信任库；`Clipman`：发现、DNS、配对、服务、设置、设备/历史窗口；v2 的 `OFFER`、窗口化清单、直接落盘、未配对开关；11 个 `FileTransfer*` XCTest | 发送端条目表落盘（对齐 Windows/Go）；实机双机验证 | 应用未启用 App Sandbox，文件 URL 粘贴可用 |
| **Android** | **M1.2-b + M1.2-c 已落地（自动化验证：内核 46 项、Gradle 244 项、跨进程互通 10 项）；真机已验收件全链路，发送侧待真机复测** | `me.onj.clipman.filetransfer`：严格 JSON、协议常量、`FILE_CLIP_META` 解析与 12 步校验、`meta_digest`、敏感过滤与大小策略、信封（ECDH/HKDF/AES-CBC+HMAC）与分块密封、SHA-256 内容寻址缓存与引用计数、信任库与撤销、拉取客户端、**免码配对服务端 + TLS 监听（`pull`/`clip_meta`/`transfer` 三路）**、`v1` 推送收发、`v3` 公告收发、**作为 `pull` 服务端**（`FileTransferPullServer`）、**公告台账与回收**（`FileTransferOutboxStore`，含 `SERVED`）、**多选 SAF 暂存与发送编排**（`FileTransferStaging`/`FileTransferSender`）、**多文件单清单推送**、前台服务、`FileProvider` + `ClipData.newUri` / 分享 / 打开 / SAF 保存、七状态收件箱界面 + 「Offered by this phone」区、`NsdManager` 局域网发现（含 pin 与信任库比对、组播锁、查询串行化）、设置页「跨设备文件」入口与桌面快捷方式；APK `dist/android/Paxclip-Android-3.1.7.apk`（`versionCode=35`，调试证书） | 真机发送侧回归（文档选择器多选、>20 MB 公告 + 桌面拉取、供应区撤回）、厂商 ROM/微信兼容矩阵、手机侧 Relay、App 内阈值与过滤设置项、`pull` 严格授权名单 | 无法后台监听剪贴板；Android 8/9 无 TLS 1.3；`pull` 只在监听端点存在时可用（即接收开关打开时）；APK 用调试证书签名（与既有直装通道一致），未做发布签名 |
| **iOS** | **受系统限制** | 设计 | 收件箱、保存到 Files、分享扩展扩展 | `UIPasteboard` 无文件语义，无法把文件放进系统剪贴板；后台不能读剪贴板 |

“未实现”不等于“不可行”：协议与 Windows 实现已经把跨端契约固定下来，其余平台属于同类工作
（每个平台约 1 个会话文件 + 1 个剪贴板适配器 + 1 个发现适配器）。

---

## 5. 安全模型小结

| 威胁 | 处置 |
| --- | --- |
| 陌生设备连接 | TLS 阶段拒绝（pin 不在信任库且未开配对窗口） |
| 未配对设备发送 | 即使握手成功（配对窗口期），`HELLO_ACK{ok:false, pair_required}` 且不读 Manifest |
| 中间人替换证书 | 配对 proof 绑定双方 pin；后续传输直接比对 pin |
| 冒名发起配对请求 | 请求方必须持有与其 `device_id` 一致的证书；用户同意后仍要完成双向 proof，中继无法替代 |
| 请求式配对被滥用 | 同一时刻只处理一个待批准请求（`pairing_busy`）；45 秒自动拒绝；弹窗默认焦点在「拒绝」 |
| 重放旧配对 proof | proof 绑定当次临时 ECDH 公钥 |
| 篡改 Manifest | `manifest_digest` + 计数器 + 逐条规则；解析阶段即拒绝 |
| 篡改分块 | 每块 SHA-256 恒定时间比对，失败立即中止并记录 |
| 半成品被粘贴 | 只有整文件校验通过并改名后才出现在发布路径中 |
| 路径穿越 / 符号链接逃逸 | 双重路径策略 + 目录遍历时不跟随 reparse point + 提交前检查路径链上是否有 reparse point |
| 覆盖已有文件 | 接收只写缓存；提交用「不存在才改名」；粘贴冲突交给文件管理器询问 |
| 缓存被清导致粘贴失败 | 剪贴板引用保护 + 保留期 |
| 自动执行文件 | 不打开、不执行、不自动删除源文件 |
| 历史同步机密被挪用 | 设备身份使用独立自签证书，与历史密码无关 |

---

## 6. 用户可见的错误

所有失败都同时具备：稳定 `reason`（日志/测试）+ 可读 `message`（UI）。示例：

| reason | message（英文 UI） |
| --- | --- |
| `pair_required` | This device is not paired with Clipman here. Pair it in File transfer settings first. |
| `pairing_declined` | The other device did not approve the pairing request. |
| `pairing_busy` | Another pairing request is already waiting on this device. Try again in a moment. |
| `receive_disabled` | This device is not accepting files automatically. Turn on automatic receive in File transfer settings. |
| `no_disk_space` | There is not enough free disk space to receive this selection… |
| `path_traversal` | The sending device proposed a file name Clipman will not create. |
| `chunk_digest_mismatch` | A file chunk failed its integrity check and was rejected. |
| `file_digest_mismatch` | A received file failed its integrity check and was not placed on the clipboard. |
| `destination_exists` | A received file already existed in the cache. |
| `source_changed` | A source file changed after it was scanned, so the transfer was stopped. |

日志通过 `Program.WriteRuntimeLog` 写入既有运行时日志（含轮转与上限）。

内容由AI生成

---
AIGC:
  Label: "1"
  ContentProducer: 001191340100MA8QP9WJ5400000
  ProduceID: 9058b363-44c5-41fd-8f36-67a1ac4cfce2:bbaec02c-4979-4f90-bb98-d2c33229343b
  ReservedCode1: ""
  ContentPropagator: 001191340100MA8QP9WJ5400000
  PropagateID: 9058b363-44c5-41fd-8f36-67a1ac4cfce2:bbaec02c-4979-4f90-bb98-d2c33229343b
  ReservedCode2: ""
---
