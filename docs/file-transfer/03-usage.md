# 安装、启用与使用

本文件面向使用者与维护者：如何构建、如何开启跨设备文件剪贴板、日常怎么用、出问题怎么查。

---

## 1. 构建与测试（Windows）

现有构建方式未变，仍然使用系统自带的 C# 编译器（.NET Framework 4.x）：

```powershell
# 打包便携版（注意：仓库的发布保护会要求先提升版本号）
powershell -ExecutionPolicy Bypass -File Build.ps1 -OutputPath "$env:TEMP\Clipman-portable\clipman.exe"

# 运行完整回归测试（含本次新增的文件传输测试）
powershell -ExecutionPolicy Bypass -File tests/Run-WindowsRegressionTests.ps1
```

说明：

- `Build.ps1` 会在「当前版本号已打过 tag 且工作树有改动」时拒绝构建——这是仓库既有的发布完整性检查，
  与本次功能无关。验证代码是否通过编译，可用与测试脚本相同的方式直接调用 `csc.exe`（见 `04-test-report.md`）。
- 最低依赖：Windows 10 1809+ / Windows 11，.NET Framework 4.8 或更高（4.8.1 才能协商 TLS 1.3）。
  本机验证环境为 Windows 11 26100 + .NET Framework 4.8.1（release 533509）。

Linux 后端（Go）的协议内核：

```bash
cd ClipmanLinuxBackend && go test ./internal/filetransfer/
```

> 该模块的 `go.mod` 要求 Go 1.25；离线环境下可用相同的包源码在临时模块（`go 1.23`）中运行单元测试，
> 本次验证即如此进行，代码未使用任何 1.24/1.25 语法。

---

## 2. 开启功能

1. 打开 **首选项 → File transfer**（`Ctrl+7`）。
2. 勾选 **Enable cross-device file clipboard**。
   - 默认关闭；关闭时不会监听端口、不会配对、不会改动剪贴板行为。
3. 其余默认值：
   - 自动接收已配对设备的文件：开
   - 发送到所有已配对设备：关（默认只发首选设备）
   - 局域网发现：开
   - 缓存：`<数据文件夹>\FileTransferCache`，上限 5 GB，保留 24 小时，并发 2

首次开启后，状态行会显示监听端口（按本机设备固定，端口被占用时退回系统分配）与已配对设备数量。

---

## 3. 配对两台设备

> **不需要先启用文件传输也能配对。** 点击 **Pair a device…** 会临时启动监听端点和局域网发现，
> 但在此之前不会接收任何文件；关闭对话框后会按当前设置重新收敛（总开关仍关闭时，监听与发现再次停下）。

配对过程像飞秋：自动扫描 → 选设备 → 对方点同意，**两边都不用输配对码**。

1. 两台设备都打开 **File transfer → Pair a device…**。
   （对方不必打开这个窗口；只要它的 Clipman 在运行、总开关或「在局域网上查找其他 Clipman 设备」开着，就会出现在列表里。）
2. 在 **Devices on this network** 里选中对方，点 **Send pairing request**（双击该行同样可以）。
3. 对方屏幕弹出 **Clipman Pairing Request**：显示请求方设备名、IP 和证书指纹前 16 位，45 秒内不处理会自动拒绝。
   确认是自己发起的请求后点 **Approve**；不确定就点 **Decline**（默认焦点在 Decline）。
4. 两台设备状态行提示已配对，列表里的 Status 变为 **Paired**。

补充说明：

- 对已配对设备再次发送请求不会重复弹窗，会直接提示「already paired」，同时刷新它记录的地址。
- 列表为空时，可用底部 **Or enter the other device's address** 手动填地址与端口发送同样的请求（不再需要配对码）。
- 同一时刻只处理一个待批准请求；第二个请求会收到 `pairing_busy`，稍后重试即可。

安全要点：

- 请求帧只带设备名与临时 ECDH 公钥；用户同意后，双方仍用「证书指纹 + 共享密钥」派生的一次性 proof 互相确认，
  中继或旁观设备无法冒充被批准的那台设备。
- 同意窗口 45 秒自动拒绝，默认焦点在 **Decline**，需要主动点 **Approve** 才会配对。
- 只有「已配对」设备能发送；未配对设备在 TLS 握手阶段就被拒绝（除非它正在发起配对请求）。
- 旧版本（只有 6 位码流程）无法显示请求，会返回「对方运行的是较旧的 Clipman」提示，需要先升级对方。

---

## 4. 日常使用

**发送（A 电脑）**

1. 在资源管理器里选中文件或文件夹，按 `Ctrl+C`。
2. Clipman 自动生成清单并在后台发送；状态可在 File transfer 页、**Transfer history…** 里看到。
3. 只在 **Copy** 语义下发送。`Ctrl+X`（剪切）保持本机行为，不会跨设备删除源文件。

**接收（B 电脑）**

1. 文件下载到缓存、逐块校验、整文件校验通过后，Clipman 把**本地缓存路径**写入剪贴板。
2. 在目标窗口按 `Ctrl+V` 即可粘贴；文件夹层级与空文件夹会保留。
3. 目标位置有同名文件时，由资源管理器按它自己的规则询问，Clipman 不会覆盖。

**不会发生的事**（有意设计）：

- 不自动打开、执行或预览收到的文件；
- 不删除来源设备上的文件；
- 不把文件上传到 Clipman Server 或公网；
- 传输未完成前不覆盖当前有效的剪贴板；
- 未配对设备不能写入本机缓存。

---

## 4.1 直传文件：发送到设备（`file-transfer/2`）

直传是显式动作：你自己选源、选目标设备，对方点「保存」之后才开始传字节。它与第 4 节"复制即自动同步"是两条独立路径。

**三个入口（Windows）**

1. 托盘菜单 → **Send files to a device** → `Files…` 或 `Folder…`；
2. **Manage devices…** 窗口：选中一台设备后点 **Send files…** / **Send folder…**，或把资源管理器里的文件、文件夹直接拖到设备行；
3. 剪贴板 **Files** 页签：选中文件记录右键 → **Send to device…**。

**流程**

1. 选目标设备（只剩一个设备时自动选中），点「Send here」。
2. 对端弹出三按钮弹窗：**保存并打开文件夹** / **保存** / **拒绝**，默认焦点在「拒绝」，60 秒未响应自动拒绝。
3. 对端点「保存」并选定落点后，清单窗口与文件块才开始传输；文件**不进缓存、不写剪贴板**，直接落到对方选定目录。
4. 单文件走"另存为"，多顶层项走"选择文件夹"，落点冲突时追加 ` (2)`、` (3)`，不合并、不覆盖。

**边界**

- 本机只向**已配对**设备发起直传；未配对设备只能作为入站方向，能否接收由设置项 `FileTransferAllowUnpairedOffers` 决定。
- 直传只做文件，文本仍走剪贴板同步。
- 单文件、单任务没有人工体积上限，只受目标卷剩余空间约束；条目数上限 200,000，超出时提示"先压缩再传"或"按子目录分批发送"。
- 失败或取消会在落点目录留下 `.clipvault-part` 分片，并记入 `file-transfer-pending.json`。保留期（设置项 **Keep received files for**，默认 24 小时）内可从同一目录续传；过期后由后台维护任务自动删除。**Transfer history…** 窗口底部的 **Clean up unfinished parts** 可立即清理：只删台账里记录的分片，已完成并改名的文件绝不会被碰到。
- 续传要靠"同一目录"：再次报价时弹窗会写明上次停在哪个目录，保存在那里就接着传（不新建 ` (2)` 目录）；换了目录则先弹一次确认，说明旧分片会在保留期后清理，确认后才按新任务开始。

---

## 5. 设置项参考

| 控件 | 设置键 | 默认 | 作用 |
| --- | --- | --- | --- |
| Enable cross-device file clipboard | `FileTransferEnabled` | off | 总开关 |
| Automatically receive… | `FileTransferAutoReceive` | on | 关闭时对入站清单回复 `receive_disabled`，不写缓存 |
| Send copies to every paired device | `FileTransferBroadcastToAll` | off | 关闭时只发首选设备 |
| Find other Clipman devices… | `FileTransferDiscoveryEnabled` | on | mDNS 通告与查询（配对前也能被看到） |
| Cache folder | `FileTransferCacheDirectory` | `<data>\FileTransferCache` | 接收文件暂存位置 |
| Maximum cache size | `FileTransferCacheMaxBytes` | 5 GB | 超出后按最旧先回收（不碰剪贴板引用） |
| Keep received files for | `FileTransferRetentionHours` | 24 | 过期后才可能被清理 |
| Simultaneous transfers | `FileTransferMaxConcurrentTransfers` | 2 | 发送并发上限（1–4） |
| Allow direct sends from unpaired devices | `FileTransferAllowUnpairedOffers` | off | 关闭时未配对设备在握手期被拒；打开后每次仍需本机点「保存」授权 |
| （内部）unpaired hint | `FileTransferUnpairedHintShown` | false | 首次启动的一次性提示，只说明能力，不改变上面的开关 |
| （内部）listen port | `FileTransferListenPort` | 0 | 0 表示按设备派生固定端口，冲突时退回系统分配 |

范围钳制在 `SettingsStore.Normalize` 中完成（例如缓存 ≥ 64 MB、保留 ≥ 1 小时、并发 1–4）。旧版本
读取新设置文件时不会因为这些字段报错；新版本读取旧设置文件时使用默认值。

---

## 6. 管理设备与缓存

- **Manage devices…**：查看已配对设备、设为「首选接收设备」、移除信任（移除后对方需重新配对）。
- **Transfer history…**：发送/接收记录，含设备、选区、大小、速度、状态、失败原因；可清空记录（不影响已收文件）。
- **Clear cache**：删除已结束且未被剪贴板引用的接收文件。正在传输或还能粘贴的文件会保留。

---

## 7. 故障排查

| 现象 | 可能原因 | 处理 |
| --- | --- | --- |
| 状态行显示「No paired device is available yet」 | 未配对，或对方无已知地址 | 配对一次；确保对方在线并允许发现 |
| 复制文件后没有反应 | 功能关闭 / 来源被忽略 / 是剪切操作 | 检查总开关、`Ignored applications`、是否 `Ctrl+X` |
| 对方显示 `pair_required` | 本机未被对方信任 | 重新配对 |
| 对方显示 `receive_disabled` | 对方关闭了自动接收 | 在对方设备打开「Automatically receive」 |
| `There is not enough free disk space…` | 目标盘空间不足 | 清理磁盘或调小选择 |
| 「A received file failed its integrity check」 | 传输中被篡改/损坏 | 重新复制；若反复出现，检查网络设备是否做内容改写 |
| 粘贴时提示找不到文件 | 缓存被手动清空或超过保留期 | 重新发送；或调大保留时间 |
| 「No Clipman devices」/ 看不到对方 | ① 防火墙拦截 UDP 5353 与组播；② 对方未启用「在局域网上查找其他 Clipman 设备」且没打开配对窗口；③ 两台设备不在同一子网 | 在「Windows 安全中心 → 允许应用通过防火墙」里勾选 Clipman 的**专用网络**；让对方开启发现开关或打开「配对设备」窗口；或用下方的地址手工请求 |
| 提示「That address and port belong to this device」 | **在向自己配对** | 这正是本机地址。请到**另一台**设备上打开「配对设备」，从列表里选本机 |
| 提示「对方没有同意配对请求」 | 对方在弹窗里点了 Decline，或 45 秒内无人处理 | 重新发送请求，让对方在那台机器上点 Approve |
| 提示「This device is not accepting pairing requests right now」 | 对方的总开关关着且没有打开配对窗口，所以没在监听 | 让对方打开 Clipman 的「配对设备」窗口，或开启总开关 |
| 提示「Another pairing request is already waiting…」 | 对方已有一个待批准请求 | 等对方处理完，再重发 |
| 提示「对方运行的是较旧的 Clipman…」 | 对方版本还不支持请求式配对 | 把对方升级到同一版本后再配对 |
| 提示「Clipman could not reach the other device: …」 | 连接层面失败：地址/端口错、防火墙拦 TCP、对方没在监听 | 核对列表里的地址与端口；放行 Clipman 的专用网络 TCP 入站；让对方打开配对窗口 |
| 端口被占用/无法监听 | 安全软件限制 | 状态行会显示错误；重启 Clipman 会重新分配端口；放行 Clipman |

日志位于既有运行时日志位置（`Program.WriteRuntimeLog`），错误同时以可读消息显示在设置页状态行与传输历史里。

---

## 8. 关闭与清理

- 取消勾选总开关：立即停止监听、停止发现、不再发起或接收。
- 删除 `Identity/`：本机身份重建，所有配对需重新进行。
- 删除 `paired-devices.json`：等同于移除全部信任。
- 删除 `FileTransferCache/`：清空接收缓存（建议先用 Clear cache，避免删掉仍被剪贴板引用的文件）。
- 卸载 Clipman 不影响以上文件；它们只位于 Clipman 数据目录内。

---

## 10. 语言与界面

Clipman 的 Windows 界面支持简体中文，默认跟随系统语言。

- 位置：`Ctrl+,` → **常规** → **语言**
- 选项：**与 Windows 相同**（默认）、**English**、**简体中文**
- 切换后**需要重启 Clipman 才会生效**，保存时会提示一次
- 语言包位于程序目录的 `locales\zh-CN.json`；缺少译文时自动显示英文

详细格式与新增语言的方法见 `Language-Usage.md`（随包附带），或仓库中的
`docs/file-transfer/05-localization.md`。

---

## 9. 对既有功能的影响

- 文本、链接、富文本、图片历史与同步：逻辑未改动，回归测试全绿。
- 文件历史（本机路径记录）：未改动，仍是机器本地、不同步。
- Clipman Server：未新增或修改任何端点；文件不经过服务器。
- 快捷键、Quick Paste、Quick Clip、ClipMerge：未改动。
- 首选项页从 6 个增加到 7 个：`Ctrl+1`…`Ctrl+7`；旧版本保存在设置里的页签索引仍可用（Clamp 保护）。

内容由AI生成

---
AIGC:
  Label: "1"
  ContentProducer: 001191340100MA8QP9WJ5400000
  ProduceID: 9058b363-44c5-41fd-8f36-67a1ac4cfce2:a8b42624-8655-4b72-bab0-f2e0a83317f3
  ReservedCode1: ""
  ContentPropagator: 001191340100MA8QP9WJ5400000
  PropagateID: 9058b363-44c5-41fd-8f36-67a1ac4cfce2:a8b42624-8655-4b72-bab0-f2e0a83317f3
  ReservedCode2: ""
---

## 5. 文本也走同一条通道

勾选「同时把复制的文本发送到已配对设备」后，复制的纯文本会像文件一样发到已配对设备，并直接进入那边的剪贴板——在对面按 Ctrl+V 就能粘贴，不会留下文件。

- 共用同一份配对关系和 TLS 通道，不需要 Clipman Server。
- 受隐私设置约束：被识别为密码、密钥等敏感内容的文本不会发送。
- 对方关闭「自动接收来自已配对设备的文件」时，文本同样会被拒收。
- 发现服务优先监听 5399 端口，因为 5353 常被系统解析器或其他 mDNS 应用占用；公告会同时发往 5353 与 5399，兼容旧版本。
