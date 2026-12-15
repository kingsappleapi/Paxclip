# 界面多语言（简体中文）

本次为 Windows 与 Linux 客户端接入了界面本地化，并附带完整的简体中文语言包；macOS / iOS 复用同一语言包接入，Android 尚未接入。

---

## 1. 设计：英文原文就是 key

Clipman 原有约 1,400 条界面字符串全部硬编码为英文。直接给每条重新起 ID 会是一次大规模重构，
所以这里采用 gettext 风格——**英文原句本身是查找键**：

```json
{
  "Cancel": "取消",
  "File transfer": "文件传输",
  "&Language:": "语言(&L)："
}
```

由此得到三个性质：

1. **未翻译的句子自动回退英文**，不会出现空白或乱码；
2. **现有代码不需要改**，只有需要翻译的地方才包一层 `Localization.T(...)`；
3. **翻译者只改 JSON**，不必重新编译，也不必懂 C#。

语言包放在程序目录的 `locales/` 下：

```
clipman.exe
locales/
  zh-CN.json
```

## 2. 如何切换语言

`Ctrl+,` 打开首选项 → **常规** → **语言**：

| 选项 | 行为 |
| --- | --- |
| 与 Windows 相同（默认） | 跟随系统界面语言；`zh` 系列落到简体中文，其余落到英文 |
| English | 强制英文 |
| 简体中文 | 强制中文 |

更改会写入设置，**下次启动 Clipman 时生效**，并给出一次提示。之所以不做热切换，是因为
托盘图标、菜单和已打开的窗口都在启动时构建，热切换会留下半中半英的界面。

## 3. 两条关键约束（改代码时请注意）

### 3.1 F1 上下文帮助靠英文字符串匹配

`ContextHelp` 用 `Instructions["Clipman sections"]` 这类**英文键**去匹配控件名。控件标签一旦
翻译，匹配就会失败，F1 会静默退化成通用文案。

处理方式：翻译控件文本时，同时把英文原文登记到 `ConditionalWeakTable`，
`ContextHelp.ControlName` 优先读取登记的英文。

```csharp
Localization.Text(label, "Cache folder:");   // 显示中文，同时记住英文
```

`ContextHelp.Prepare` 已经在递归里自动调用 `Localization.ApplyToControl`，所以控件树里的
标签、按钮、选项卡、菜单都会被翻译并登记，无需逐处调用。

### 3.2 下拉选项被代码用于判断

`PreferencesForm` 里多处比较 `SelectedItem` 的文本（例如判断是否为「Custom」）。
选项翻译后会变成「自定义」，比较失败。

处理方式：
- `NewComboBox` 在内部翻译选项，因此调用处仍写英文；
- `StoredXxx(...)` 改用 `MatchesChoice(value, "Custom")`，**英文和中文都接受**；
- 列表项里用作逻辑标记的 `----- Normal entries -----`，写入和比较都走 `Localization.T(...)`。

**新增类似逻辑时，务必检查是否有字符串比较，否则翻译会静默破坏功能。**

## 4. 已翻译范围

| 范围 | 状态 |
| --- | --- |
| 首选项全部 7 个标签页（含新增文件传输页） | ✅ |
| 历史记录窗口（标签、状态栏、命令） | ✅ |
| 托盘图标菜单与提示 | ✅ |
| 所有对话框（配对、设备、传输历史、删除确认、密码、搜索、导出等） | ✅ |
| 全部 MessageBox 正文与标题（74 处调用） | ✅ |
| 文件传输的状态与错误提示 | ✅ |
| 品牌名（Clipman）、单位（GB） | 保留原文 |
| 历史「详细信息」面板的字段名 | 保留英文（它们是 F1 帮助的查找键） |
| 更新/诊断日志 | 保留英文（面向维护者） |

当前语言包共 1,874 条（数字随开发演进，以审计输出为准）。用 `python tools/check-localization.py` 审计覆盖率（同时扫描 Windows / macOS / iOS 三端源码，`--only` 可按平台过滤）；`--strict` 在缺失时返回非零退出码，并额外校验译文的占位符与 `Localizable.strings` 生成目录的新旧。

## 4.1 macOS / iOS 接入方式

Apple 两端不读取 `locales/*.json`，而是通过 `NSLocalizedString` / `String(localized:)` 从 app bundle 的
`zh-Hans.lproj/Localizable.strings`（由 `tools/build-apple-localizations.py` 从同一语言包生成，注意
`zh-CN` 会映射为 Apple 标准语言码 `zh-Hans`）解析。两端各自提供 `Localization.t` / `Localization.format`
包装层，供枚举标签、状态消息等运行时拼接文案使用；macOS 端还通过 `Localization.englishKey(for:)`
做翻译后的英文键反查，保证 F1 上下文帮助依然命中。界面语言跟随系统，不提供运行时热切换。

## 5. 新增一种语言

1. 复制 `locales/zh-CN.json` 为 `locales/<code>.json`（例如 `de-DE.json`）。
2. 逐条替换译文；**空值会被跳过**，键名不要改。
3. 在 `Localization.LanguageChoices()` 里加一行：
   ```csharp
   choices.Add(new KeyValuePair<string, string>("de-DE", "Deutsch"));
   ```
   并在 `SettingsStore.Normalize` 与 `Localization.ResolveLanguage` 里接受该代码。
4. 保留占位符 `{0}`、`{1}` 与转义 `\r\n`、`\t` 不动。
5. 跑测试：`powershell -ExecutionPolicy Bypass -File tests/Run-WindowsRegressionTests.ps1`。

## 6. 已知限制

- Linux GTK 客户端已复用本仓库的 `locales/*.json`：`Localization` 类在启动时按
  `LANG/LC_ALL/LC_MESSAGES` 解析语言，`Preferences > General > Language` 可切到
  System language / English / 简体中文，切换后菜单、偏好页和文件传输窗口即时刷新；
  GTK 专用字符串（菜单助记符、首选项标签、文件传输文案）已追加到 `zh-CN.json`，
  构建时由 `build.sh` 复制到 `locales/` 目录。
- Android 仍是纯英文。
- macOS / iOS 的界面语言跟随系统设置，且只提供简体中文与英文两种。
- 不提供运行时热切换。
- 译文长度按中文设计，切换到更长的语言（如德语）可能出现控件被截断，需要逐窗体核对布局。
- 语言包是本地文件，可被用户修改；它只影响显示文本，无法改变行为或权限。
