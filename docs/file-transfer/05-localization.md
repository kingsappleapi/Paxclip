# 界面多语言（简体中文）

> **历史记录说明（2026-12-18）**：文中 Web / CLI / 服务端（`ClipmanServerLinux`、`tools/build-{web,cli,server}-localizations.py` 等）的本地化做法已随 `5146f3b`（仅局域网无服务端架构，ADR 0008）移除，仅作历史记录。当前 `tools/check-localization.py` 与 `tools/build-*-localizations.py` 只覆盖 Windows / macOS / iOS / Android / Linux。

本次为 Windows 与 Linux 客户端接入了界面本地化，并附带完整的简体中文语言包；macOS / iOS / Android / Web / CLI / 服务端复用同一语言包接入。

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
| Android 界面（主界面、设置、快速剪贴、跨设备文件、通知与分享入口） | ✅ |
| Web 端（浏览器历史界面与状态/错误提示） | ✅ |
| CLI（命令帮助、行式/全屏界面、状态与错误提示） | ✅ |
| 服务端（CLI 帮助与运行提示、临时设置页） | ✅ |
| 品牌名（Clipman / Paxclip）、单位（GB） | 保留原文 |
| 历史「详细信息」面板的字段名 | 保留英文（它们是 F1 帮助的查找键） |
| 更新/诊断日志 | 保留英文（面向维护者） |

当前语言包共 3,248 条（数字随开发演进，以审计输出为准）。用 `python tools/check-localization.py` 审计覆盖率（同时扫描 Windows / macOS / iOS / Android / Web / CLI / 服务端七端源码，`--only` 可按平台过滤，例如 `--only android`、`--only web`、`--only cli`、`--only server`）；`--strict` 在缺失时返回非零退出码，并额外校验译文的 `{0}` / printf 占位符与 Apple / Android / Web / CLI / 服务端生成目录的新旧。

## 4.1 macOS / iOS 接入方式

Apple 两端不读取 `locales/*.json`，而是通过 `NSLocalizedString` / `String(localized:)` 从 app bundle 的
`zh-Hans.lproj/Localizable.strings`（由 `tools/build-apple-localizations.py` 从同一语言包生成，注意
`zh-CN` 会映射为 Apple 标准语言码 `zh-Hans`）解析。两端各自提供 `Localization.t` / `Localization.format`
包装层，供枚举标签、状态消息等运行时拼接文案使用；macOS 端还通过 `Localization.englishKey(for:)`
做翻译后的英文键反查，保证 F1 上下文帮助依然命中。界面语言跟随系统，不提供运行时热切换。

## 4.2 Android 接入方式

Android 运行时读不到仓库里的 `locales/*.json`，因此通过 `tools/build-android-localizations.py` 把共享语言包
编译成 Kotlin 目录 `ClipmanAndroid/app/src/main/java/me/onj/clipman/LocalizationCatalog.kt`（`ANDROID_CATALOGS`），
界面文案统一走 `Localization.t("English sentence")` / `Localization.format("... {0} ...", arg)`。

- 新增或修改安卓文案：先改 Kotlin 源码，把缺失的英文原句追加到 `locales/zh-CN.json`，再执行
  `python tools/build-android-localizations.py catalog` 重新生成目录；
- 常用命令：`scan`（统计代码里的本地化键）、`missing`（列出语言包中缺失的键）、`catalog`（生成目录）；
- 界面语言跟随系统：简体中文（`zh-CN`、`zh-Hans`、`zh-SG`）使用中文，繁体中文（`zh-Hant`、`zh-TW`、`zh-HK`、`zh-MO`）及其他语言保持英文；
- `res/values/strings.xml` 与 `res/values-zh-rCN/strings.xml` 只保留启动器/通知等少量系统资源文案，审计脚本会核对两边资源名一致；
- 单元测试通过 `Localization.installLookup` 固定翻译表，Gradle 测试任务显式设置 `user.language=en`，避免中文系统上英文断言失效。

## 4.3 Web 端接入方式

浏览器读不到仓库里的 `locales/*.json`，因此通过 `tools/build-web-localizations.py` 把共享语言包
生成 `ClipmanCli/cmd/clipman-web-preview/ui/localizations.js`，由手写的 `ui/localization.js`
提供 `ClipmanLocalization.t` / `format` / `apply` 运行时。

- 静态 HTML 文案使用 `data-i18n`、`data-i18n-aria-label`；JavaScript 文案统一走
  `L.t("English sentence")` 与 `L.format("... {0} ...", arg)`，未翻译时回退英文原句；
- 新增或修改 Web 文案：先改 `index.html` / `app.js` / `rich.js`，补齐 `locales/zh-CN.json`，再执行
  `python tools/build-web-localizations.py catalog` 重新生成 `localizations.js`；
- 常用命令：`scan`（列出扫描到的 Web 本地化键）、`missing`（列出语言包缺失的键）、`catalog`（生成 `localizations.js`）；
- 界面语言跟随浏览器语言列表：简体中文（`zh-CN`、`zh-Hans`、`zh-SG`）使用中文，繁体中文（`zh-Hant`、`zh-TW`、`zh-HK`、`zh-MO`）及其他语言保持英文；
- 新增前端资源文件时，需同步更新 `cmd/clipman-web-preview/main.go`、`ClipmanServer/build_web.py` 与 `ClipmanServerLinux/clipman_server.py` 的资源白名单；
- 单元测试位于 `ui_test/localization.test.cjs`，验证语言解析、回退、占位符格式化与 DOM 应用。

## 4.4 CLI（Go）接入方式

CLI 通过 `ClipmanCli/internal/localization` 读取共享语言包，`catalog_gen.go` 由
`tools/build-cli-localizations.py` 从 `locales/zh-CN.json` 生成。

- 文案统一走 `loc.T("English sentence")` 与 `loc.Format("... %s ...", args...)`；未翻译时回退英文原句；
- 新增或修改 CLI 文案：补齐 `locales/zh-CN.json`，再执行 `python tools/build-cli-localizations.py catalog`；
- 常用命令：`scan`、`missing`、`catalog`；
- 语言跟随 `CLIPMAN_LANG`，未设置时依次检查 `LC_ALL`、`LC_MESSAGES`、`LANG`；简体中文（`zh-CN`、`zh-Hans`、`zh-SG`）使用中文，繁体中文及其他语言保持英文；
- 配置文件 TOML 字段、JSON 协议字段、命令名、品牌名与 `--verbose` 诊断保持英文；
- 单元测试位于 `ClipmanCli/internal/localization/localization_test.go`。

## 4.5 服务端（Python）接入方式

`ClipmanServerLinux/clipman_server.py` 内嵌 `Localization` 运行时与由
`tools/build-server-localizations.py` 生成的翻译目录（标记为 `BEGIN/END GENERATED LOCALIZATION CATALOG`）。

- 命令行与服务端输出使用 `L.t("English sentence")` / `L.format("... %s ...", args...)`；
- 临时设置页按请求的 `Accept-Language` 独立选择语言，未提供或为不支持的语言时显示英文；
- 新增或修改服务端文案：补齐 `locales/zh-CN.json`，再执行 `python tools/build-server-localizations.py catalog`；
- 常用命令：`scan`、`missing`、`catalog`；
- 服务端进程语言跟随 `CLIPMAN_LANG`，未设置时依次检查 `LC_ALL`、`LC_MESSAGES`、`LANG`；协议 JSON 校验错误与诊断日志有意保留英文；
- 单元测试位于 `ClipmanServerLinux/test_clipman_localization.py`。

## 5. 新增一种语言

1. 复制 `locales/zh-CN.json` 为 `locales/<code>.json`（例如 `de-DE.json`）。
2. 逐条替换译文；**空值会被跳过**，键名不要改。
3. 在 `Localization.LanguageChoices()` 里加一行：
   ```csharp
   choices.Add(new KeyValuePair<string, string>("de-DE", "Deutsch"));
   ```
   并在 `SettingsStore.Normalize` 与 `Localization.ResolveLanguage` 里接受该代码。
4. 保留占位符 `{0}`、`{1}` 与转义 `\r\n`、`\t` 不动。
5. 生成各平台目录：`python tools/build-apple-localizations.py`、`python tools/build-android-localizations.py catalog`、`python tools/build-web-localizations.py catalog`、`python tools/build-cli-localizations.py catalog` 与 `python tools/build-server-localizations.py catalog`；Android 还需在 `Localization.resolveLanguage` 中接受新语言代码，Web 还需在 `ui/localization.js` 的 `resolveLanguage` 中接受新语言代码并扩充 `localizations.js` 的目录，CLI 与服务端还需在各自的 `ResolveLanguage` / `resolve_language` 中接受新语言代码。
6. 跑测试：Windows 执行 `powershell -ExecutionPolicy Bypass -File tests/Run-WindowsRegressionTests.ps1`；Android 在 `ClipmanAndroid` 目录执行 Gradle `testDebugUnitTest`。

## 5.1 M1.1 新增文案与单位例外

M1.1 新增的 80 条英文句子（跨设备文件列表、过滤设置、七种状态说明、交付提示）已全部进入
`locales/zh-CN.json`；`tools/check-localization.py --strict` 仍为 0 缺失。

单位不翻译：`GB`、`MB`、`KB` 三条被 `check-localization.py` 的 `IGNORED` 放行（与 `GB` 原先的处理一致），
带占位符的 `"{0} MB"` 一类句子照常登记译文，值保持单位原样。

## 6. 已知限制

- Linux GTK 客户端已复用本仓库的 `locales/*.json`：`Localization` 类在启动时按
  `LANG/LC_ALL/LC_MESSAGES` 解析语言，`Preferences > General > Language` 可切到
  System language / English / 简体中文，切换后菜单、偏好页和文件传输窗口即时刷新；
  GTK 专用字符串（菜单助记符、首选项标签、文件传输文案）已追加到 `zh-CN.json`，
  构建时由 `build.sh` 复制到 `locales/` 目录。
- Android 已接入共享语言包：Compose 界面、设置、文件传输（收件箱、配对、通知渠道、前台服务）与快捷方式/Manifest 标签均已支持简体中文；
  文案走 `Localization.t/format` 和生成的 `LocalizationCatalog.kt`，审计脚本已扫描 Android 并核对目录项与 `strings.xml` 资源名。
  Android 界面语言跟随系统设置，只提供简体中文与英文；繁体中文系统保持英文。
- macOS / iOS 的界面语言跟随系统设置，且只提供简体中文与英文两种。
- Web 端跟随浏览器首选语言，只提供简体中文与英文两种；不提供页面内语言切换。
- 不提供运行时热切换。
- 译文长度按中文设计，切换到更长的语言（如德语）可能出现控件被截断，需要逐窗体核对布局。
- 语言包是本地文件，可被用户修改；它只影响显示文本，无法改变行为或权限。
