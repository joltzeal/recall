import SwiftUI
import RecallContracts

struct SettingsPage: Identifiable {
    enum ID: Hashable {
        case general, colors, shortcuts, module(FeatureLayout), web, assistant, proximity, plugins
        case updates
        #if DEBUG
        case components
        #endif
    }

    let id: ID
    let title: String
    let glyph: String
    let keywords: String
    var modelKeywords = ""

    enum Anchor: Hashable {
        case imports, processing, collectionAI, aliases, decision, models, knowledge, widgets, feedback
    }

    private var destinations: [(anchor: Anchor, keywords: String)] {
        switch id {
        case .module(.bookmarks):
            [(.imports, L10n.searchTerms("导入 自动堆叠 重复文件 Provider 规则 预览图")),
             (.processing, L10n.searchTerms("本地媒体处理 后台识别图片文字 识别图片类别 视觉分类 视频封面 提取主色 OCR 提取 PDF 文字 补齐旧收藏 暂停后台处理")),
             (.collectionAI, L10n.searchTerms("收藏 AI 智能处理 标签 样本 网页分析 调研 智能文件夹 文字 文件摘要 自动归类"))]
        case .web:
            [(.aliases, L10n.searchTerms("标签归一化")), (.decision, L10n.searchTerms("项目匹配 自动关联 项目画像 调研"))]
        case .general:
            [(.feedback, L10n.searchTerms("交互反馈 操作音效 声音 提示音 试听")),
             (.models, modelKeywords),
             (.knowledge, L10n.searchTerms("知识库 管理资料 本地资料"))]
        case .module(.board):
            [(.widgets, L10n.searchTerms("显示组件 小工具 布局 习惯 时区 ") + DashboardWidget.builtins.map { $0.title(plugins: []) }.joined(separator: " "))]
        default: []
        }
    }

    func destination(for query: String) -> Anchor? {
        let terms = query.split(whereSeparator: \.isWhitespace).filter { !title.localizedStandardContains(String($0)) }
        return destinations.first { destination in
            terms.contains { destination.keywords.localizedStandardContains(String($0)) }
        }?.anchor
    }

    var section: String {
        switch id {
        case .general, .colors, .shortcuts, .updates: ""
        case .module: L10n.text("工作台")
        case .web, .assistant, .proximity, .plugins: L10n.text("服务与扩展")
        #if DEBUG
        case .components: L10n.text("开发")
        #endif
        }
    }

    static func pages(in workspace: Workspace, hasAssistant: Bool) -> [Self] {
        var models = workspace.ai?.modelSetting.map { L10n.searchTerms("Magpie AI 模型 ") + $0.label } ?? ""
        if let decision = workspace.decision?.decisionModelSetting {
            models += L10n.searchTerms(" Magpie AI 决策模型 Jev ") + decision.label
        }
        var pages = [
            Self(id: .general, title: L10n.text("通用"), glyph: "gearshape",
                 keywords: L10n.searchTerms("语言 启动 开机自启 自动启动 登录项 登录时启动 打开 置顶项目 侧栏 侧边栏 数量 工作台名称 标题"), modelKeywords: models),
            Self(id: .updates, title: L10n.text("软件更新"), glyph: "arrow.down.circle",
                 keywords: L10n.searchTerms("软件更新 在线更新 检查更新 下载更新 安装并重启 当前版本 更新来源 GitHub Releases")),
            Self(id: .colors, title: L10n.text("配色方案"), glyph: "paintpalette",
                 keywords: L10n.searchTerms("配色方案") + " " + L10n.searchTerms("项目配色 全局 外观 颜色 内置 深色 主题 ") + ColorPreset.builtins.map(\.keywords).joined(separator: " ")),
            Self(id: .shortcuts, title: L10n.text("快捷键"), glyph: "keyboard",
                 keywords: L10n.searchTerms("全局 打开 Recall 主窗口 快速记录 临时笔记 随手记 快捷交办 收藏当前网页 选文 剪贴板 搜索 跳转 侧栏 序号 保存 关闭 浮窗 返回 键盘"))
        ]
        var included = Set<FeatureLayout>()
        for feature in workspace.features where included.insert(feature.layout).inserted {
            let keywords: String
            switch feature.layout {
            case .today: keywords = L10n.searchTerms("今日待办 已完成 进行中项目")
            case .inbox: keywords = L10n.searchTerms("未归类 按类型分组 更新时间 最早更新的记录优先")
            case .plan: keywords = L10n.searchTerms("日期 顺序 未安排 倒序 置顶")
            case .projects: keywords = L10n.searchTerms("项目") + " " + L10n.searchTerms("默认筛选 进行中 暂停中 准备中 已完成 进度 上次 下一步")
            case .tasks: keywords = L10n.searchTerms("任务 默认筛选 未完成 已完成 所属项目")
            case .notes: keywords = L10n.searchTerms("默认筛选 仅看置顶 全部笔记")
            case .board: keywords = L10n.searchTerms("工作台 按项目分组")
            case .tools: keywords = L10n.searchTerms("工具 来源 打开项目 智能体 会话 灵动岛 审批 提醒 快捷操作 临时笔记 截图")
            case .bookmarks: keywords = L10n.searchTerms("收藏") + " " + L10n.searchTerms("显示 布局 网格 瀑布流 列表 排序 评分 文件大小")
            case .list: continue
            }
            pages.append(Self(id: .module(feature.layout), title: feature.label, glyph: feature.glyph, keywords: keywords))
        }
        if workspace.feature(.bookmarks) != nil {
            pages.append(Self(id: .web, title: L10n.text("浏览器与网页"), glyph: "globe",
                              keywords: L10n.searchTerms("收藏 快捷键 分析 选中文字 辅助功能 X 推文 博主 主页 FxEmbed oEmbed API")))
        }
        if hasAssistant {
            pages.append(Self(id: .assistant, title: L10n.text("常驻助手"), glyph: "bubble.left.and.bubble.right",
                              keywords: L10n.searchTerms("主动程度 通知 渠道 Telegram 定时 预算 巡检 静音 记忆")))
        }
        if workspace.makeProximity != nil {
            pages.append(Self(id: .proximity, title: L10n.text("离席锁屏"), glyph: "lock",
                              keywords: L10n.searchTerms("离席 锁屏 蓝牙 手表 自动解锁 返回 设备 校准 Apple Watch iPhone BLE")))
        }
        pages.append(Self(id: .plugins, title: L10n.text("插件"), glyph: "puzzlepiece.extension",
                          keywords: L10n.searchTerms("添加插件文件 安装 更新 停用 卸载 扩展 权限 清单 服务地址 图片源 站点面板 内网优先 凭据库 快速新建凭据 PIN Touch ID Nexus Vault")))
        #if DEBUG
        pages.append(Self(id: .components, title: L10n.text("组件预览"), glyph: "square.grid.2x2",
                          keywords: L10n.searchTerms("组件预览") + " " + L10n.searchTerms("开发 组件库 输入框 搜索框 选择器 下拉 菜单 浮层 按钮 控件 Popover Gallery Alert Toast 提示 确认 弹窗 动效 音效 试听 AI 对话")))
        #endif
        return pages
    }

    func matches(_ query: String) -> Bool {
        let index = ([title, keywords] + destinations.map(\.keywords)).joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { index.localizedStandardContains(String($0)) }
    }

    static func preferred(in pages: [Self], for query: String, selection: ID) -> Self? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return pages.first { $0.title.localizedCaseInsensitiveCompare(term) == .orderedSame }
            ?? pages.first { $0.title.localizedCaseInsensitiveCompare(L10n.text(term)) == .orderedSame }
            ?? pages.first { $0.id == selection }
            ?? pages.first { !term.isEmpty && $0.title.localizedStandardContains(term) }
            ?? pages.first
    }
}

struct SettingsView: View {
    let model: Workbench
    @Binding var grouped: Bool
    let shortcutAvailable: Bool
    let clipAvailable: Bool
    let metrics: Metrics
    let desk: AssistantDesk?
    @State var selection: SettingsPage.ID
    @State var anchor: SettingsPage.Anchor?
    @State var webPolicy: WebPolicy
    @State private var query = ""
    @FocusState private var searching: Bool
    @State private var searchSelection: SettingsPage.ID?
    @State private var assistantPanel: AssistantDesk.Panel?
    @Environment(\.proximity) private var proximity
    #if DEBUG
    @State private var previewToast: RecallToast?
    #endif

    var body: some View {
        let pages = SettingsPage.pages(in: model.workspace, hasAssistant: desk != nil).filter { $0.matches(query) }
        let current = pages.first { $0.id == searchSelection }
            ?? SettingsPage.preferred(in: pages, for: query, selection: selection)
        HStack(spacing: 0) {
            sidebar(pages, current: current?.id)
                .frame(width: metrics.settingsSidebar)
                .background(Palette.surface)
            Palette.divider.frame(width: 0.5)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(L10n.text("设置")).foregroundStyle(Palette.secondary)
                    Glyph("ChevronRight", 12).foregroundStyle(Palette.muted)
                    Text(current?.title ?? L10n.text("搜索")).lineLimit(1).accessibilityAddTraits(.isHeader)
                    Spacer()
                    IconButton("X", L10n.text("关闭设置")) { model.sheet = nil }.recallShortcut(.cancel)
                }
                .font(ContentFont.title)
                .padding(.horizontal, metrics.inset).frame(height: ControlMetrics.titleBar)
                .overlay(alignment: .bottom) { Palette.divider.frame(height: ControlMetrics.hairline) }
                if let current {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: ControlMetrics.readingGap) {
                                content(current.id)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, metrics.inset)
                            .padding(.top, metrics.inset).padding(.bottom, ControlMetrics.readingBottom)
                        }
                        .onChange(of: query, initial: true) {
                            if let target = current.destination(for: query) ?? anchor {
                                proxy.scrollTo(target, anchor: .top)
                            }
                            anchor = nil
                        }
                    }
                    #if DEBUG
                    .recallToast($previewToast)
                    #endif
                    .id(current.id)
                } else {
                    EmptyState("Search", L10n.text("没有匹配的设置"), hint: L10n.text("试试模块名称或设置项关键词。")) {
                        RecallButton(L10n.text("清空搜索")) { query = ""; searching = true }
                    }
                }
            }
        }
        .frame(width: metrics.settingsSize.width, height: metrics.settingsSize.height)
        .background(Palette.modal)
        .recallSheet(item: $assistantPanel) { panel in
            if let desk {
                AssistantSheet(desk: desk, panel: panel, refresh: model.refresh)
            }
        }
    }

    private func sidebar(_ pages: [SettingsPage], current: SettingsPage.ID?) -> some View {
        VStack(spacing: 0) {
            RecallSearchField(L10n.text("搜索设置"), text: Binding(get: { query }, set: { value in
                searchSelection = nil
                query = value
            }), size: .compact, focus: $searching)
                .frame(height: ControlMetrics.titleBar)
                .recallSearchKeys { move($0, in: pages, current: current) } submit: {
                    if let current { select(current) }
                }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(pages) { page in
                            VStack(alignment: .leading, spacing: 2) {
                                settingsDestination(page, pages: pages, current: current)
                            }.id(page.id)
                        }
                    }.padding(.bottom, ControlMetrics.contentTop)
                }
                .background(TracklessScrollMarker())
                .onChange(of: current, initial: true) { if let current { proxy.scrollTo(current) } }
                .onChange(of: query) { if let current { proxy.scrollTo(current) } }
            }
        }.padding(.horizontal, metrics.navInset)
    }

    @ViewBuilder private func settingsDestination(_ page: SettingsPage, pages: [SettingsPage], current: SettingsPage.ID?) -> some View {
        if !page.section.isEmpty && pages.first(where: { $0.section == page.section })?.id == page.id {
            Text(page.section).font(ContentFont.caption).foregroundStyle(Palette.muted)
                .padding(.horizontal, ControlMetrics.inset).padding(.top, 14).padding(.bottom, 4)
        }
        RecallButton { select(page.id) } label: {
            HStack(spacing: ControlMetrics.navGap) {
                Glyph(page.glyph, ControlMetrics.navIcon)
                Text(page.title).lineLimit(1)
            }
            .foregroundStyle(current == page.id ? Palette.ink : Palette.secondary)
            .padding(.horizontal, ControlMetrics.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: metrics.navRow)
        }
        .buttonStyle(FlatButton(.fitted, selected: current == page.id))
        .recallHelp(page.title)
    }

    private func select(_ page: SettingsPage.ID) {
        selection = page
        searchSelection = nil
        query = ""
    }

    private func move(_ step: Int, in pages: [SettingsPage], current: SettingsPage.ID?) -> KeyPress.Result {
        guard let index = pages.firstIndex(where: { $0.id == current }) else { return .ignored }
        if pages.indices.contains(index + step) { searchSelection = pages[index + step].id }
        return .handled
    }

    @ViewBuilder private func content(_ page: SettingsPage.ID) -> some View {
        switch page {
        #if DEBUG
        case .components:
            ComponentGallery(toast: $previewToast, previewSound: model.previewSound)
                .onDisappear { previewToast = nil }
        #endif
        case .updates:
            UpdateSettings(model: model, desk: desk)
        case .general:
            GeneralSettings(model: model)
        case .colors:
            ColorSettings()
        case .shortcuts:
            ShortcutSettings(shortcutAvailable: shortcutAvailable, clipAvailable: clipAvailable,
                             hasAssistant: desk != nil)
        case .module(let layout):
            ModuleSettings(model: model, layout: layout, grouped: $grouped)
        case .web:
            WebSettingsView(model: model, policy: $webPolicy)
        case .assistant:
            if let desk {
                let settings = desk.snapshot.book.settings
                SettingsGroup(L10n.text("主动通知与渠道")) {
                    SettingRow(L10n.text("主动程度")) { Text(settings.initiative.localizedLabel) }
                    SettingRow(L10n.text("macOS 通知中心")) { Text(settings.desktop ? L10n.text("已开启") : L10n.text("已关闭")) }
                    SettingRow(L10n.text("每日定时 AI 预算")) { Text(L10n.text("%@ 次", "\(settings.aiBudget)")) }
                    SettingRow(L10n.text("通知、巡检与 Telegram"), L10n.text("可调整通知时段和每日建议上限。")) {
                        RecallButton(L10n.text("配置…")) { assistantPanel = .preferences }.buttonStyle(Pill())
                    }
                }
                SettingsGroup(L10n.text("当前助手")) {
                    SettingRow(desk.bot.name, L10n.text("编辑角色、指令和独立记忆。")) {
                        RecallButton(L10n.text("编辑…")) { assistantPanel = .profile(desk.bot) }.buttonStyle(Pill())
                    }
                }
            }
        case .proximity:
            if let proximity { ProximitySettingsPage(service: proximity) }
        case .plugins:
            PluginSettings(model: model)
        }
    }
}
