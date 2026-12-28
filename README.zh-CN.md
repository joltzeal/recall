<p align="center">
  <img src="Sources/RecallDesignSystem/Resources/Recall.png" width="112" height="112" alt="Recall 应用图标">
</p>

<h1 align="center">Recall</h1>

<p align="center">
  <a href="README.md">English</a> · 简体中文 · <a href="https://github.com/joltzeal/recall/releases/latest">下载 macOS 版</a> · <a href="#界面预览">界面预览</a> · <a href="LICENSE">MIT 许可证</a>
</p>

Recall 是一款本地优先的 macOS 原生个人工作台，帮你接着上次的进度继续做项目。把 Mac 上的文件夹与待办、Markdown 笔记、文档和收藏关联起来，切换项目前记下做到哪了、下一步要做什么。

下次按 **⌘K**，输入项目名、一段路径或笔记中的一句话，就能找回相关记录。打开项目后，可以回顾进度历史，把下一步转成待办，或在 Finder 中打开关联文件夹。

![Recall 工作台展示今日日程、任务进度、近期项目、笔记和收藏](.github/images/dashboard-zh.webp)

## 功能

- **项目**　关联本地文件夹，记录进度，比较项目文档的历史版本。
- **待办**　在今天和计划中安排任务，用看板调整状态，用甘特图查看时间线。
- **笔记**　通过菜单栏随手记录，编辑 Markdown，添加截图，恢复历史版本。
- **收藏**　保存网址、文字和文件，按项目、文件夹或标签整理，跨模块搜索资料。
- **看板**　按需排列日程、世界时钟、番茄钟和习惯等组件。
- **可选服务**　通过本机 Magpie 网关使用 AI 功能，按需安装凭据库和站点面板插件。

## 界面预览

以下截图来自示例项目「潮间带观察手册」。点击图片可查看原图。

| 任务看板 | 甘特图 |
| :---: | :---: |
| [![按状态分列的插画和印刷任务](.github/images/kanban-zh.webp)](.github/images/kanban-zh.webp) | [![在时间线上查看野外观察和插画绘制的排期与进度](.github/images/timeline-zh.webp)](.github/images/timeline-zh.webp) |

### Markdown 笔记

[![带有标签、引文和下次出发前检查清单的北湾观察记录](.github/images/notes-zh.webp)](.github/images/notes-zh.webp)

## 安装

Recall 需要 macOS 14 或更高版本。使用 Apple 芯片的 Mac 可从 [GitHub Releases](https://github.com/joltzeal/recall/releases) 下载磁盘映像及配套的 `.sha256` 文件。暂无发行版时，可[从源码构建](#从源码构建)。

在下载目录运行以下命令校验安装包。

```sh
shasum -a 256 -c Recall-*.dmg.sha256
```

打开磁盘映像，将 **Recall** 拖入「应用程序」。构建产物使用本地临时签名，首次打开时 macOS 可能需要在「系统设置 → 隐私与安全性」中确认。

在「设置 → 通用 → 语言」选择英文、简体中文或跟随系统。重新打开 Recall 后生效。系统首选语言均未受支持时使用英文。

## 快速上手

1. 把本地文件夹拖入「项目」，新建一条待办并安排到今天。
2. Recall 运行时，在任意应用中按 **⌥⌘N** 快速记录，按 **⌘Return** 保存。在「收集箱」里把未归类的记录分配给项目。
3. 打开项目，选择「记录进度」，填写「做到哪了」和「下一步」，按 **⌘Return** 保存。
4. 下次打开项目时，点击「下一步」旁的 **+** 就能创建待办。

需要扩展功能时，打开「设置 → 插件 → 添加插件文件」，核对权限并安装。仓库包含[凭据库](plugins/credentials/Credentials.recallplugin)和[站点面板](plugins/sites/Sites.recallplugin)清单。

## 数据与网络

工作台数据库位于 `~/Library/Application Support/Recall/workspace.sqlite`。开发版也使用此位置。备份时请先退出 Recall，再复制整个工作台文件夹。

读取网页、监控站点、请求模型和检查更新会访问网络。启用 AI 任务前，请检查所选材料与自动化设置。服务商和密钥由 Magpie 管理，在 Recall 中选择模型。本机网关默认使用回环地址的 `3425` 端口。开发时可通过启动环境变量 `RECALL_MAGPIE_PORT` 和 `RECALL_MAGPIE_TOKEN` 指定端口与令牌。

## 从源码构建

安装 Xcode 27 和 Python 3，使用 Xcode 自带的 Swift 工具链。用 Xcode 打开 [Package.swift](Package.swift)，或在仓库根目录运行以下命令。SwiftPM 会在首次构建时下载锁定版本的依赖。

```sh
swift package resolve
python3 Scripts/check-boundaries.py
swift test
swift test --package-path plugins/nexus-vault
zsh Scripts/package.sh release
```

应用输出到 `.build/Recall.app`。使用 `swift run Recall` 启动开发版。运行 `RECALL_LANGUAGE=en swift test` 验证英文界面，替换为 `zh-Hans` 可验证简体中文。

| 目录 | 用途 |
| --- | --- |
| [Sources](Sources/) | Swift 模块、界面组件和多语言资源 |
| [Tests](Tests/) | 功能测试与集成测试 |
| [plugins](plugins/) | 插件源码、原生适配层和宿主插件清单 |
| [Packaging](Packaging/) | 应用信息、权限说明和图标 |
| [Scripts](Scripts/) | 架构检查与 macOS 打包脚本 |

## 发布与在线更新

GitHub Actions 在推送代码或提交拉取请求时核对提交作者，运行中英文测试并构建应用。推送 `v主版本.次版本.修订号` 格式的正式标签后，工作流会创建 GitHub Release，上传 DMG 和 SHA-256 校验文件。应用版本取自标签，更新源取自当前 GitHub 仓库。[构建工作流](.github/workflows/build.yml)

在「设置 → 软件更新」点击「检查更新」，发现新版本后点击「安装并重启」。Recall 会下载适配当前架构的最新正式版磁盘映像，核对大小、SHA-256、应用标识和代码签名，原位替换应用。新版启动后旧进程自动退出，启动失败时自动恢复旧版。请从可写目录运行 Recall，并在更新前保存草稿。当前发行包采用临时签名，发布者身份依赖配置的 GitHub 仓库及其发布信息。

本地打包默认从 joltzeal/recall 的 GitHub Releases 检查更新。需要更换更新源时，可将 `RECALL_REPOSITORY` 设为公开 GitHub 仓库的 `所有者/仓库名`。运行 `RECALL_DMG=1 zsh Scripts/package.sh release`。版本默认取自 [Info.plist](Packaging/Info.plist)，可用 `RECALL_VERSION` 指定。磁盘映像输出至 `.build/distribution/`。

## 作者

[joltzeal](https://github.com/joltzeal)
