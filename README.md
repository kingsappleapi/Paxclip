<p align="center">
  <img src="Assets/icons/clipvault-icon.png" alt="Paxclip Logo" width="112" />
</p>

# Paxclip

> 由 **ZhuRiver** 发布与维护（基于 MIT 开源协议衍生自原 Clipman 项目）。

[简体中文](README.md) | [English](README.en.md)

Paxclip 是一款无障碍剪贴板管理器，支持 Windows、macOS、Linux、Android、iPhone 和 iPad。它把有用的文本放在触手可及的地方，避免让剪贴板历史变成必须以鼠标为主的流程；在你选择同步时，同一份加密历史还可以在你的设备之间流转。

Paxclip 围绕快速键盘操作和屏幕阅读器使用来设计。历史是一条真正可用的工作列表：可以搜索、给条目命名、调整顺序、分组、固定重要条目、修正错误、保留格式，或者不打开 Paxclip 就直接粘贴某个已保存的条目。

## 获取 Paxclip

- [按平台下载 Paxclip](https://onjlouis.github.io/Clipman/downloads.html)。
- [获取预编译的 Linux 桌面版（x86-64）](https://onjlouis.github.io/Clipman/downloads.html#linux)。
- [下载最新的 Paxclip Server 安装包](https://onjlouis.github.io/Clipman/server/download.html)。
- [从 App Store 下载 iPhone 与 iPad 版 Paxclip](https://apps.apple.com/app/clipman/id6793250105)。
- [阅读入门指南，含屏幕阅读器用户的分步示例](https://onjlouis.github.io/Clipman/getting-started.html)。
- [阅读完整的 Paxclip 手册](https://onjlouis.github.io/Clipman/manual.html)。
- [阅读 Paxclip Server 手册](https://onjlouis.github.io/Clipman/server/manual.html)。
- [浏览全部版本说明与源码归档](https://github.com/OnjLouis/Clipman/releases)。

**仍在使用 Windows 3.1.14 或更早版本？** 在 Paxclip 中使用 **帮助 → 检查更新** 升级到 3.1.16。这次升级会使用旧版更新器；此后 Paxclip 会校验发布者签名。也可以[直接下载 Windows 版 Paxclip 3.1.16](https://github.com/OnjLouis/Clipman/releases/download/v3.1.16/Clipman-Windows-x64-3.1.16.zip)。

Windows 版为便携版；macOS 提供已签名并公证的 Apple Silicon 与 Intel 构建；Linux 提供按用户安装的安装程序；移动端使用各平台常规安装流程。Paxclip Server 是独立的可选下载，普通使用 Paxclip 不需要它。

## 它为什么好用

- **在你选定的设备上共享同一份历史。** Windows 与 Mac 可通过云同步文件夹或网络共享共用历史。Paxclip Server 把加密同步扩展到所有受支持的平台，而且不需要第三方剪贴板账号。可选的同步规则能把共享历史拆分成具名频道，按分组、来源设备或内嵌图片分流，使每台设备只下载自己订阅的频道。频道用于组织和减少传输；共用同一 token 与历史密码的客户端可以访问所有频道，因此频道不是权限边界。
- **为非视觉操作而设计。** 控件暴露有用的名称、角色、状态、值和可预期的键盘行为。列表支持快速移动、键入跳转、搜索，以及简洁的屏幕阅读器朗读。
- **文本、链接、格式、图片和文件各有其位。** 可选的链接视图与富文本视图能减少杂乱，又不必拆分共享的文本数据库。链接会得到有用的离线标签；桌面用户可以有意识地请求某个公开页面标题，或选择自动为新复制的公开链接命名。富文本可在受支持的客户端之间可选地携带受限大小的 PNG 与 JPEG 图片：移动端用户可把照片分享到 Paxclip，并从条目操作中再次保存或分享；桌面用户可在富文本与常规文件管理器之间双向移动图片。桌面的文件历史只把普通复制的文件路径保留在本机，因为这些路径通常只在捕获它的设备上才有意义。
- **重要的剪贴内容始终可达。** 固定条目、归入分组、按分组或来源设备筛选、按设备排序普通条目，并给条目起比完整内容更容易找到的短名称。
- **快速粘贴省去绕路。** 给常用条目分配全局热键，即可不打开历史直接把内容粘贴到当前应用。模板可在使用时解析日期、设备信息等字段。桌面端可选的 ClipMerge 还能在你连续两次快速复制或剪切下一段选区时追加文本或文件选区；只有所有源路径仍存在时，剪切才会合并。
- **快速剪藏直接记录想法。** 不必先在其他应用里复制，就能从 Paxclip 创建并同步新条目。桌面端使用 `Ctrl+N` 或 `Command+N`，并可分配可选的全局快速剪藏热键；移动端在「粘贴」旁提供同一编辑器。
- **隐私功能可选且可见。** 用密码加密历史、忽略指定应用、遵循受支持的私有剪贴板信号，或把可能敏感的取值排除在自动捕获之外。仅本机的「机密」提供对短小私密片段的主动热键访问，而不把它们放进普通共享历史。
- **离线工作不会被丢弃。** 移动端与依赖服务器的客户端会保留本地历史，并在服务器恢复后合并改动。删除与编辑作为变更同步，而不是取决于哪个客户端最后上传。
- **依然小巧直接。** 声音、启动行为、远程剪贴板接收、自动粘贴、监视、更新、保留期和删除确认都可调整，而不改变基本的复制粘贴流程。

## 从这里开始

1. 安装或解压对应平台的构建，然后打开 Paxclip。
2. 复制几段文本，再用应用或其菜单提示的快捷键打开历史。
3. 按回车或激活某个条目，把它送回剪贴板。桌面端「编辑」菜单还提供「复制名称和内容」，便于同时取得条目的短名称与完整内容。
4. 想直接输入新的已保存条目时使用快速剪藏；想启用可选视图、加密、同步、声音等行为时打开「首选项」或「设置」。

以上足以应付日常本地使用。[入门指南](https://onjlouis.github.io/Clipman/getting-started.html)用完整示例走一遍日常任务与共享文件夹设置；[完整手册](https://onjlouis.github.io/Clipman/manual.html)覆盖每条命令、各平台快捷键、无障碍行为、导入导出选项、隐私控制与同步流程。

## 选择历史的存放方式

- **本地：** 历史只留在一台设备上。这是移动端的默认方式，也始终可用。
- **共享文件夹：** 在 Windows 与 Mac 上，把数据文件夹放进云同步文件夹或已挂载的网络共享。
- **Paxclip Server：** 在 Linux、macOS、Windows、树莓派、NAS 或 VPS 上自建服务器。一个 token 可以服务多份彼此独立的历史：历史密码相同的客户端互相同步，不同密码则对应不同的数据库分桶。这不是按用户的服务器访问控制。[了解共用一个服务器的方式](https://onjlouis.github.io/Clipman/server/manual.html#sharing-a-server)。面向公网的服务器必须使用 HTTPS。

服务器无法解密剪贴板历史。服务器连接文件可以携带地址、token，以及可选的私有 CA（用于应用内 HTTPS 信任），因此配置新客户端时无需手工转录凭据。Server 2.6 还能生成短期有效、可撤销的浏览器设置页，把该文件下载到新设备；公开页面要求 HTTPS，且绝不包含历史密码。

## 更多用法

可选的 [HTTPS 浏览器界面](https://onjlouis.github.io/Clipman/server/manual.html#browser-history)让你无需安装客户端即可搜索并复制已有的加密文本、链接和受支持的富文本，或发送快速剪藏。需由服务器管理员启用；请只在可信设备与浏览器上使用。登录状态不会保存，闲置五分钟即断开。

[Paxclip CLI](https://github.com/OnjLouis/Clipman/releases/tag/cli-v0.10.0)是面向 AI 代理、shell 脚本、终端工作流和无头系统的命令行伙伴，支持 Windows、macOS 与 Linux。它可以初始化连接、查看状态、列出、获取、新增、删除并同步服务器端文本历史，支持交互式选择与机器可读的 JSON 输出。可选的、有边界的代理搜索与随附的历史技能，能帮助代理按需找到相关剪贴内容，而不会暴露自动的历史流。它遵循与图形客户端相同的加密格式与同步规则；在接口稳定之前，其当前版本仍是 1.0 之前的预览版。

## 项目

- [版本历史与下载](https://github.com/OnjLouis/Clipman/releases)
- [代码签名与隐私政策](CODE_SIGNING_POLICY.md)
- [安全政策与私密漏洞报告](SECURITY.md)
- [报告问题或提出改进建议](https://github.com/OnjLouis/Clipman/issues)
- [联系 Andre Louis](https://onj.me/contact)
- [支持开发](https://onj.me/donate)

Paxclip 基于 MIT 许可证免费开源。见 [LICENSE.txt](https://github.com/OnjLouis/Clipman/blob/main/LICENSE.txt)。

## 代码签名

免费代码签名由 SignPath.io 提供，证书由 SignPath Foundation 提供。正式的 Windows 签名请求由可信构建从公开源码修订生成，并在发布前人工批准。范围、项目角色、隐私、网络访问和发布完整性等细节见[代码签名政策](CODE_SIGNING_POLICY.md)。
