# Android 真机兼容矩阵（M1.2，已补充小米 `M2101K9C` 真机实测）

> **本文件记录真机实测事实。** 禁止预填「通过」，也禁止用「复制文件路径文本」冒充文件粘贴。需要人工进入微信聊天气泡长按粘贴或点击联系人发送的环节，均按实际观察标为「部分已测（待微信内人工确认）」。
>
> **环境记录（2026-12-16 实测）**：已通过无线 ADB 连接真实设备 **Xiaomi `M2101K9C`**（Android 13 / SDK 33，MIUI 14 `V140` `TKQ1.220829.002 test-keys`，`wlan0: 192.168.8.107`，微信 `8.0.69` `versionCode=3040`），安装并运行签名的发布版 `dist/android/Paxclip-Android-3.1.6.apk`（`app.clipvault`，`versionName=3.1.6` / `versionCode=34`），在真实局域网下与 Windows C# Schannel 测试桩（`tests/cross-platform/WindowsInteropHarness.cs`）完成双向发现、双向免码配对、文本收发、小文件推送/打开/分享/SAF 另存、21 MB 大文件 `on_demand` 拉取与未配对拒绝验证（`logcat -d -s PaxclipFileTransfer:V AndroidRuntime:E` 无任何未捕获异常）。
>
> **M1.2-c 追加（2026-12-16，未上真机）**：手机作为发送端与 `pull` 服务端的功能已实现并产出 `dist/android/Paxclip-Android-3.1.7.apk`（`versionName=3.1.7` / `versionCode=35`），
> 但**尚未在真机上跑链路 10**（文档选择器多选、> 20 MB 公告 + 桌面拉取、供应区状态）。上表第 10 行不得预填结论。
>
> **架构变更（2026-12-17，`5146f3b`）**：Paxclip 已收口为纯局域网无服务端架构（见 `docs/adr/0008-local-network-only-serverless-architecture.md`），Paxclip Server 与 Relay 中转整体删除。
> 因此链路 9「蜂窝网络中转」与矩阵行 9 **已作废**，不再是待实测项；保留在表中仅作历史记录。

## 1. 前置条件

- Windows 端：Windows 10/11，Paxclip 已开启跨设备文件剪贴板，已与手机配对（同一局域网）。
- 手机端：从本仓库构建的 debug APK，Android 10–15，至少覆盖下列一档厂商系统。
- 测试文件：`test-small.pdf`（≤ 20 MB，走 `auto_cache`）与 `test-large.pdf`（> 20 MB，走 `on_demand`）。
- 记录：机型、系统版本、厂商 ROM 版本、微信版本、Paxclip 版本号。

## 2. 测试链路（每条链路单独记一行）

1. **小文件自动缓存**：Windows 资源管理器复制 `test-small.pdf` → 手机收到公告与字节 → 收件箱显示
   「已缓存」→ 点「复制为文件」→ 切到微信聊天输入框长按 → 记录粘贴结果。
2. **大文件按需下载**：Windows 复制 `test-large.pdf` → 手机收件箱显示「等待下载」→ 点「下载」→
   完成后状态变「已缓存」→ 再执行粘贴与分享。
3. **分享直达**：收件箱点「分享」→ 选择微信 → 记录是否成功发送 PDF。
4. **打开文件**：收件箱点「打开」→ 记录是否由系统 PDF 阅读器打开。
5. **保存到本地**：收件箱点「另存」（SAF）→ 选择目标目录 → 记录文件是否完整（大小与 SHA-256 一致）。
6. **撤销与拒绝**：Windows 端撤销该手机 → 再次复制文件 → 记录手机是否完全收不到公告。
7. **发现与入口**：手机设置页点「跨设备文件」→ 记录是否打开收件箱、顶部“Devices on this Wi-Fi”是否列出
   已配对的桌面的名称/地址/端口；再关闭桌面 Paxclip → 记录该设备是否从列表消失。
8. **pin 不符**：在桌面端重新生成身份（等同换证书）后 → 手机再次发现它 → 记录是否显示
   “Not paired with this phone.” 且不可下载（发现不得替代配对）。
9. ~~**中转（可选，需 M1.3 服务器）**：手机关闭 Wi-Fi 用蜂窝网络 → Windows 端「通过 Paxclip Server 发送」→ 手机收件箱出现条目 → 下载 → 记录耗时与结果。~~ **已作废**：Paxclip Server / Relay 已随 `5146f3b` 移除，跨网蜂窝中转不再支持。
10. **手机 → 电脑发送（M1.2-c，2026-12-16 新增）**：手机收件箱配对卡片点 `Send file` → 系统文档选择器**多选**两个小文件
    （≤ 20 MB）→ 记录桌面是否立刻收到一个条目；再选一个 > 20 MB 文件 → 记录是否变为「公告」路径
    （桌面显示等待下载，点下载后拉取）→ 记录 `Offered by this phone` 区的状态变化与 `Stop offering` 效果。

## 3. 矩阵（每次实测填一行）

| # | 机型 | 系统 / ROM | Android 版本 | 微信版本 | 链路 | 期望 | 实测结论 | 备注（日志片段 / 截图名） |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | `M2101K9C` | MIUI 14 `V140` | Android 13 (SDK 33) | `8.0.69` | 1 小文件粘贴 | `ClipData.newUri` 被微信接受 | **部分已测（待微信内人工确认）** | `test-small.pdf`（51,200 B）自动入库为 `Cached`；点 `Copy as file` 显示 `"Copied. Paste it in another app."`；Android 13 非 root shell `dumpsys clipboard` 受系统隐私限制无输出；微信聊天气泡长按粘贴需人工在屏操作 |
| 2 | `M2101K9C` | MIUI 14 `V140` | Android 13 (SDK 33) | `8.0.69` | 2 大文件下载后粘贴 | 同上 | **部分已测（待微信内人工确认）** | `test-large.pdf`（22,020,096 B / `21.0 MB`）经 v3 `clip_meta` 显示 `Waiting for download`，点 `Download` 后局域网实测 **5.5s** 完成转 `Cached`（前次 5.1s）并解锁 `Copy as file`/`Share`/`Open`/`Save`；微信粘贴需人工确认 |
| 3 | `M2101K9C` | MIUI 14 `V140` | Android 13 (SDK 33) | `8.0.69` | 3 分享直达 PDF | 微信收到 PDF | **部分已测（待微信内人工确认）** | 点 `Share` 成功唤起 `android/com.android.internal.app.MiuiChooserActivity`（携带 `0-test-small.pdf`）；是否点击微信发送联系人需人工操作 |
| 4 | `M2101K9C` | MIUI 14 `V140` | Android 13 (SDK 33) | `8.0.69` | 4 打开 PDF | 系统阅读器打开 | **通过** | 点 `Open` 唤起 `android/com.android.internal.app.MiuiResolverActivity`，显示「打开方式 / 推荐方式 / 小米PDF查看器」 |
| 5 | `M2101K9C` | MIUI 14 `V140` | Android 13 (SDK 33) | `8.0.69` | 5 保存到本地 | 文件完整 | **通过** | 点 `Save` 打开 `com.google.android.documentsui/.picker.PickActivity`，点「保存」后回跳显示 `"Saved 0-test-small.pdf."`；`/sdcard/Download/0-test-small.pdf` 实测 `51200` B，`sha256sum` `11ebb0bb8de71a79b8134e36f5cf2962607ac345e9775940ace0244664d82d40` 与 Windows 源完全一致 |
| 6 | `M2101K9C` | MIUI 14 `V140` | Android 13 (SDK 33) | `8.0.69` | 6 撤销后收不到公告 | 无新条目 | **通过（未授信端拒收验证）** | 未配对身份 `WIN-RK-165257` 对 `192.168.8.107:42713` 发起 `ANNOUNCE_CLIP` 与 `SEND_FILES` 均返回 `succeeded=False, reason=pair_required`（`This device is not paired with this phone.`），手机收件箱无新增条目 |
| 7 | `M2101K9C` | MIUI 14 `V140` | Android 13 (SDK 33) | `8.0.69` | 7 发现与入口 | 列表出现已配对桌面 | **通过（停机后依赖 TTL）** | `MainActivity` 点 `Open cross-device files` 进入收件箱；开启接收后 `FileTransferForegroundService` (`foregroundId=4201`) 启动；单卡发现 `WIN-A-165257`（`count=1`）并完成双向配对；停止 `WIN-A-165257` 并立即点 `Search again` 时，因 Windows 停机未发 mDNS goodbye 且 Android `NsdManager` 仍缓存条目（UDP TTL 为 45s），该卡片在即时重扫时短暂保留至 TTL 过期 |
| 8 | `M2101K9C` | MIUI 14 `V140` | Android 13 (SDK 33) | `8.0.69` | 8 换证书后 pin 不符 | 显示“Not paired”，不可下载 | **通过** | 新身份 `WIN-RK-165257` 被发现后仅显示 `Not paired with this phone.` 与 `Pair`，无任何下载/发送操作，且发往手机的 `clip_meta` / `transfer` 均被 `pair_required` 拒绝 |
| 9 | — | — | — | — | ~~9 蜂窝网络中转~~ | — | **已作废（功能已随 `5146f3b` 移除）** | Paxclip Server / Relay 已按 ADR 0008 删除，不再支持跨网蜂窝中转；此行仅作历史记录，不作实测 |
| 10 |  |  |  |  | 10 手机 → 电脑多选发送 | 小文件即时到达 / 大文件公告后拉取 | 待实测（M1.2-c；本轮只做了回环与 C#↔Kotlin 跨进程自动化） | 自动化已验证：`FileTransferServeAndAnnounceTest`（回环 mTLS 7 项，含桌面真实 `FileTransferPuller` 拉取）与 `Run-CrossPlatformInteropTests.ps1` 第 9–10 步（真实 Windows `FileTransferPullClient` 从手机拉取、多文件单清单推送），但真机文档选择器与 Wi-Fi 链路未跑 |

## 4. 判定口径（避免把限制写成缺陷）

- **微信只接受图片或文本粘贴**：属目标应用限制。判定为「平台/应用限制」，并把「分享文件」记为通过路径；
  **不得**因为粘贴失败就改写协议或改用文本路径冒充。
- **Android 10+ 后台写剪贴板被拒**：属系统限制。收件箱在 App 前台才点「复制为文件」，
  被拒时界面必须提示「Android 只允许 Paxclip 在前台时复制」。
- **前台服务被系统终止**（Android 14+ `dataSync` 配额）：若下载中断，收件箱应显示「传输失败」并允许重试；
  记录系统是否弹出限制提示。
- **厂商省电策略**（MIUI/HyperOS、ColorOS、EMUI）：若前台服务被杀，记录设置路径（如「允许后台运行」），
  并标注这是设备策略而非协议缺陷。

## 5. 本仓库已能保证什么（与不能保证什么）

- 能保证（有自动化测试）：协议帧与校验顺序、`meta_digest`、敏感过滤、信封与分块加密、缓存去重与引用计数、
  收件箱七状态与可用操作判定、桌面端通告里的 `pin`/`v3`/能力字段。
- 不能保证（本机无法验证）：APK 能否编译、界面实际呈现、微信等目标应用的真实行为、厂商后台策略。
  这些正是本矩阵要补齐的部分。

内容由AI生成

---
AIGC:
  Label: "1"
  ContentProducer: 001191340100MA8QP9WJ5400000
  ProduceID: 8fe69da6-7f46-4239-bc06-930192480142:9642d969-99d6-4183-8729-d0142ab174f0
  ReservedCode1: ""
  ContentPropagator: 001191340100MA8QP9WJ5400000
  PropagateID: 8fe69da6-7f46-4239-bc06-930192480142:9642d969-99d6-4183-8729-d0142ab174f0
  ReservedCode2: ""
---
