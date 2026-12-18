# 跨设备文件剪贴板文档索引

| 文件 | 内容 |
| --- | --- |
| `00-phase0-audit-and-plan.md` | Phase 0 代码审计报告与增量开发计划（**历史快照**；含已移除的 Server / Sync Rules 内容） |
| `01-protocol.md` | `file-transfer/1` 协议：发现、身份与配对、TLS、分帧、Manifest、分块续传、状态机 |
| `02-design-and-platforms.md` | 技术设计：模块映射、Windows 接缝、数据布局、线程模型、各平台状态、安全模型 |
| `03-usage.md` | 构建、启用、配对、日常使用、设置项、故障排查、清理 |
| `04-test-report.md` | 测试结果、性能数字、安全用例矩阵、已知限制、Phase 报告、变更清单（**历史记录**；M1.3 Relay 章节已随 `5146f3b` 移除） |
| `05-localization.md` | 界面多语言：语言包格式、如何新增语言、已知约束（**历史记录**；Web/CLI/服务端部分已移除） |
| `06-direct-send-adr.md` | 直传（类 feiq，`file-transfer/2`）决策记录：12 条 ADR、线缆契约、实现清单、残余风险 |
| `07-glossary.md` | 直传术语表：模式、报价、窗口化清单、滚动摘要、落点与"无人工上限"的准确说法 |
| `08-contract-freeze.md` | `file-transfer/2` 契约冻结：冻结项、reason 表、验收向量、分支与共享面归属 |
| `11-cross-device-file-clipboard-audit-and-design.md` | **Cross-device File Clipboard 项目审查与最小改动设计报告**（**历史设计**；含已作废的 Server Relay / 跨网配对方案） |
| `12-file-transfer-3-contract-freeze.md` | **`file-transfer/3` 契约冻结（M1.0）**：帧 26–27、`pull` 会话、过滤顺序、向量与自检结论 |
| `14-android-device-matrix.md` | **Android 真机兼容矩阵（M1.2 待实测）**：测试链路、按厂商的表格模板与判定口径（行 9 已作废，行 10 待实测） |
| `15-handoff-prompt.md` | **交接提示词（可直接投喂其他 AI Agent）**：2026-12-18 按仅局域网无服务端架构修订——已完成范围、冻结契约速查、验证命令、当前基线、剩余路线图、红线与验收标准 |

> 仓库级权威术语表见 [GLOSSARY.md](../../GLOSSARY.md)，核心架构决策记录见 [docs/adr/](../adr/)。

共享测试向量：`tools/file-transfer-vectors/`。v1 两份（`manifest-basic.json`、`path-cases.json`）已由 C# 与 Go 同时通过；
v2 两份（`offer-cases.json`、`stream-manifest-cases.json`）由 `gen-v2-vectors.ps1` 生成，**不要手改**。
v3 三份向量（`v3-meta-cases.json`、`filter-cases.json`、`pair-proof-cases.json`）由 `gen-v3-vectors.ps1` 生成，**不要手改**；C# 见 `tests/FileTransferV3VectorTests.cs` 与 `tests/FileTransferPairProofTests.cs`，Go 见 `internal/filetransfer/v3_vectors_test.go`，Kotlin 见 `ClipmanAndroid/.../FileTransferContractTest.kt`（见 `12-file-transfer-3-contract-freeze.md` §8）。

其它工具：

- `tools/check-localization.py`：审计语言包覆盖率（`--strict` 在缺失时报错退出）。
- `locales/zh-CN.json`：简体中文语言包，随程序目录发布。

内容由AI生成

---
AIGC:
  Label: "1"
  ContentProducer: 001191340100MA8QP9WJ5400000
  ProduceID: 9058b363-44c5-41fd-8f36-67a1ac4cfce2:cf72ea6c-0637-4072-9cae-32082dcc9242
  ReservedCode1: ""
  ContentPropagator: 001191340100MA8QP9WJ5400000
  PropagateID: 9058b363-44c5-41fd-8f36-67a1ac4cfce2:cf72ea6c-0637-4072-9cae-32082dcc9242
  ReservedCode2: ""
---
