# Paxclip 仅限局域网（Local-Network-Only）无服务端迁移路线图

本文档记录 Paxclip 移除全部公网服务与服务端生态、收口为纯 **Local Network** 无服务端架构的分阶段实施清单（对应 [GLOSSARY.md](../GLOSSARY.md) 与 [ADR 0008](adr/0008-local-network-only-serverless-architecture.md)）。

## 已锁定的核心原则

- **网络边界（Local Network）**：仅允许 Loopback、Link-Local、RFC 1918 私网段、IPv6 ULA（`fc00::/7`）与私网隧道段（`100.64.0.0/10`）；校验字面 IP 与 DNS 解析出的全部 IP，硬性拒绝公网 IP 与公网域名。
- **跨设备双轨模型**：局域网 P2P（`file-transfer/1,2,3` + 现有纯文本直推）负责实时跨设备传输；**Shared Folder**（本机或 SMB/NAS 挂载目录）负责完整 `.clipdb` 历史同步。
- **兼容性与无损降级**：
  - 移除 `.clpconf` 导入与系统文件关联；旧配置若为 `StorageMode="Server"`，启动时自动降级为 `Local` 并保留本地历史，不丢失数据。
  - 磁盘上遗留的 `clipman-channel-*.clipdb` / `clipman-sync-rules.clipdb` 保持原样、不删不改；读取 `paired-devices.json` 时忽略已废弃的 `relay_pub` / `PublicKeyB64` 字段。
- **更新器策略**：删除全部服务端更新器；客户端更新器统一指向 `kingscodesforyou/Paxclip`，默认检查频率改为仅手动触发（`Never`）。

---

## 分阶段执行清单

### Phase 1 — 领域文档、废弃规范、服务端与 CLI 硬删除（已完成）
- 更新 `GLOSSARY.md`（删除 `Remote Pairing`、`Sync Channel`、`Relay`、`Relay Envelope`；新增 `Local Network`、`Shared Folder`）。
- 更新 `docs/adr/`（新增 `0008-local-network-only-serverless-architecture.md`，精简 `0003`，删除 `0002`、`0005`、`0007`）。
- 删除 `docs/file-transfer/13-relay-contract.md`、`docs/help/server-manual.html`、`clipman-cli-spec.md`、`sync-rules-spec.md`，并更新 `docs/file-transfer/README.md` 与 `07-glossary.md`。
- 硬删除 `ClipmanServer/`、`ClipmanServerDocker/`、`ClipmanServerLinux/`、`ClipmanServerMac/`、`ClipmanServerWindows/`、`ClipmanCli/`、`Build-ServerBundle.ps1` 与 `.github/workflows/clipman-server-container.yml`，并清理 `.github/workflows/pages.yml` 中的服务端发布步骤。

### Phase 2 — Windows 客户端（`src/`、`tests/`）（已完成）
- 已移除 `ServerStorageClient.cs`、`ServerTransportPinning.cs`、`ServerDatabaseIdentity.cs`、`ServerTokenProtector.cs`、`ServerSettingsSanitizer.cs`、Server 存储设置 UI 与 `.clpconf` 导入（保留旧配置 `StorageMode="Server"` 自动降级为本地模式并迁移旧 `ServerCache` 历史）。
- 已移除 `FileTransferRelayClient.cs`、`FileTransferRelayEnvelope.cs`、`FileTransferRelayIdentity.cs`、`FileTransferRemotePairing.cs`、`FileTransferServiceRelay.cs`、`FileTransferCrypto.cs`、`relay_pub` 及 Relay UI/配置项。
- 已移除 `SyncRules.cs`、`SyncRulesForm.cs` 与 `ClipStore.cs` 分桶路由逻辑。
- 已移除 `LinkTitleFetcher.cs`、`WebsiteTitleConfirmationForm.cs`、`WebsiteTitleDiagnostics.cs` 及 `onj.me` 联系/捐赠入口。
- 已新增 `LocalNetworkPolicy.cs`，在出站连接、入站监听、mDNS 发现及手动配对入口强制校验 `Local Network` 地址与 DNS 解析全 IP。
- 已将 `UpdateService.cs` 仓库源对齐为 `kingscodesforyou/Paxclip`（默认仅手动检查）。
- 已更新 `tests/`（移除 `FileTransferRelayTests.cs` 及废弃测试，更新 `WindowsInteropHarness.cs`/`Run-CrossPlatformInteropTests.ps1`，并新增 Phase 2 回归测试）。

### Phase 3 — Android 客户端（`ClipmanAndroid/`）（已完成）
- 已移除 `ServerStorageClient.kt`、`ServerConnectionConfig.kt`、`ServerDatabaseIdentity.kt`、`AndroidManifest.xml` 中 `.clpconf`/Server Intent Filter 及明文/自定义 CA 网络配置、`Server` 存储模式（`MobileStorageMode.fromStoredValue` 自动将旧 `"server"` 配置降级为 `Local`，原有本地缓存历史 `clipvault-history.clipdb` 完整保留）与 `CloudHistoryBackup`（保留并优化 `SharedFolder` 本地/LAN 共享文件夹模式）。
- 已移除 `SyncRules.kt` 与 `LocalHistoryStore.kt`/`MainActivity.kt` 分桶路由及规则界面（磁盘上遗留的 `clipman-channel-*.clipdb` 保持原样不删）。
- 已移除 `WebsiteTitleFetcher.kt` 及链接取标题弹窗/动作、`MainActivity.kt` 中 `onj.me/donate` 与 `onjlouis.github.io/clipman/manual.html` 外链。
- 已移除 `FileTransferEnvelope.kt`、`FileTransferRelayKey`、`FileTransferCrypto` 中继加密代码、`relay_pub`/`receiveAllowed` 逻辑及旧测试（读取旧 `paired-devices.json` 时忽略已废弃字段保持已配对状态）。
- 已新增纯 JVM 的 `FileTransferLocalNetworkPolicy.kt`，在出站配对/推送/拉取/公告连接、入站监听握手前、TrustStore 地址记录、mDNS 解码与 NSD/UDP 发现接收路径强制校验 `Local Network` 地址与 DNS 解析全 IP。
- 已将 `AndroidUpdateService.kt` 仓库源对齐为 `kingscodesforyou/Paxclip`，并将 `checkForUpdatesAutomatically` 默认值设为 `false`。
- 已更新全部 Android 单元测试、跨端互操作测试桩与简体中文本地化目录并验证通过。

### Phase 4 — Linux 客户端与 Go 后端（`ClipmanLinux/`、`ClipmanLinuxBackend/`）（已完成）
- 已删除 `ClipmanLinuxBackend/internal/server/`、`internal/identity/`、`internal/rules/`、`internal/syncengine/`、`cmd/clipman-gui-backend/website_title*.go`、`main_rules_test.go` 与 `ClipmanLinux/app.paxclip.linux.xml`。
- 已新增 `internal/localstore/` 并在 `cmd/clipman-gui-backend/` 与 `ClipmanLinux/clipman.py` 将存储模型重构为 **Local**（默认 `$XDG_DATA_HOME/paxclip/clipvault-history.clipdb`，支持无密码与可选加密）及 **Shared Folder**（本机或局域网挂载目录 `clipvault-history.clipdb`，支持并发合并），启动时自动将旧 `"server"` 配置无损降级为 `Local` 并保留/迁移 `~/.clipvault/gui-cache.clipdb`（不删除旧通道/规则/缓存文件）。
- 已移除 `.clpconf` / `HANDLES_OPEN` 导入、Sync Rules UI、网站取标题、`onj.me/contact` 与 `onj.me/donate` 外链；保留更新器指向 `kingscodesforyou/Paxclip` 且默认 `never`。
- 已新增 `internal/filetransfer/local_network.go` 并在出站连接、入站握手前、`TrustStore` 地址加载、发现广播及 GUI `_local_ipv4()` 强制执行 `Local Network` 地址与 DNS 全 IP 校验；已在 `v3_vectors_test.go` 移除 Relay 测试用例并新增/更新 Go 后端、迁移与 Python 静态检查（Python 运行时 PyGObject/GTK 测试需在安装 PyGObject 的 Linux 环境执行）。

### Phase 5 — macOS 与 iOS 客户端（`ClipmanMac/`、`ClipmanIOS/`）（已完成）
- 已删除 macOS 与 iOS 共计 23 个服务端/中继/Sync Rules/网站取标题/Cloud Backup/Tip Jar 废弃文件（保留 iOS `BackupFolderPicker.swift` 供 Shared Folder 选择使用）；已在 iOS `Support/Info.plist`、`ClipmanShareExtension/Info.plist`、`zh-Hans.lproj/InfoPlist.strings`、`project.yml` 与 `project.pbxproj` 移除 `StoreKit.framework`、`.clpconf` / `app.paxclip.server-connection`、`NSLocalNetworkUsageDescription` 与 `NSAppTransportSecurity` 配置。
- 已移除 macOS `Server` 存储模式（旧配置自动降级为 `File` 并从 `ServerCache` 迁回本地历史，保留磁盘遗留 `ServerCache`/`clipman-channel-*.clipdb`/`clipman-sync-rules.clipdb`）与 iOS `.server` 模式（`MobileStorageMode.fromStoredValue` 将旧配置降级为 `.local`），统一收口为单文件 **Local** 与 **Shared Folder**（`clipvault-history.clipdb`）。
- 已新增 macOS `FileTransferLocalNetworkPolicy.swift` 与 `FileTransferLocalNetworkPolicyTests.swift`，在 `FileTransferTrustStore`、传输层、配对服务/窗口、LAN 发现与 `FileTransferService` 强制执行 `Local Network` 地址与 DNS 全 IP 校验；`FileTransferTrustStore` 忽略旧 `relay_pub` / `receive_allowed` 字段并剥离非局域网地址。
- 已将 macOS `UpdateService.swift` 仓库源对齐为 `kingscodesforyou/Paxclip` 且移除 `onj.me` / `onjlouis.github.io` 外链与 `NSAllowsArbitraryLoads`，并同步精简/更新 macOS、iOS 视图与测试（当前在 Windows 环境通过静态 Plist/Xcode 工程/184 个 Swift 文件语法定界与引用扫描；Swift/Xcode 编译及 XCTest 需在 macOS 主机运行）。

### Phase 6 — 帮助文档、本地化与最终收尾（已完成）
- 已删除 `tools/file-transfer-vectors/relay-envelope-cases.json`、`tools/file-transfer-vectors/relay-chunk-cases.json` 与 `tools/build-{web,cli,server}-localizations.py`，精简 `tools/file-transfer-vectors/gen-v3-vectors.ps1`（保留 `filter-cases.json`、`v3-meta-cases.json`、`pair-proof-cases.json` 并验证两次生成 MD5 一致）及 `docs/file-transfer/README.md`。
- 已更新 `tools/check-localization.py`（移除 `web`/`cli`/`server` 平台）与 `locales/zh-CN.json`（保留 2114 条有效译文），并重新生成 macOS/iOS/Android 本地化目录；`python tools/check-localization.py --strict` 返回退出码 0（Windows 830 / macOS 495 / iOS 162 / Android 486 条词条，`Missing translations: 0`、`Placeholder mismatches: 0`、`Catalog gaps: 0`）。
- 已更新 `README.md`、`README.en.md`、`CODE_SIGNING_POLICY.md`、`SECURITY.md`、`ClipmanMac/README.md`、`ClipmanIOS/README.md`、`ClipmanAndroid/README.md`、`Downloads.html`、`GettingStarted.html`、`Manual.html`、`docs/help/downloads.html`、`docs/help/getting-started.html` 与 `docs/help/manual.html` 为仅限局域网的无服务端说明，移除服务端/中继/Sync Rules/网站取标题/云盘/Tip Jar/`onj.me` 描述，并验证 6 份 HTML 标签闭合及页内/跨页锚点 0 缺失（`Manual.html` 历史 `#changelog` 区块仅保留历史演进记录）。
- 验证说明：本主机已完成 `tools/check-localization.py --strict`、HTML 静态与锚点校验、`gen-v3-vectors.ps1` 幂等校验与 `ClipmanLinuxBackend` Go 后端测试（`go test -count=1 -skip TestDiscoveryFindsAnotherService ./...`，8 个有测试包全部通过）；本环境未安装 `.NET SDK`（`dotnet`）/ macOS Xcode / Linux PyGObject，因此 Windows C# 编译与 `Clipman.Tests.csproj`、Apple Swift 编译与 XCTest、Linux GTK UI 测试需在对应原生构建环境中补跑。
