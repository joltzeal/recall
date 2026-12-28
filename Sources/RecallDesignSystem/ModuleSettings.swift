import SwiftUI
import RecallContracts

struct ModuleSettings: View {
    let model: Workbench
    let layout: FeatureLayout
    @Binding var grouped: Bool
    private var preferences = ListPreferences()
    @AppStorage(NoteOrganization.preference) private var organize = true

    init(model: Workbench, layout: FeatureLayout, grouped: Binding<Bool>) {
        self.model = model
        self.layout = layout
        self._grouped = grouped
    }

    var body: some View {
        switch layout {
        case .today:
            SettingsGroup(L10n.text("今天显示的内容")) {
                SettingToggle(L10n.text("显示今天已完成的待办"), L10n.text("关闭后只列出未完成和逾期的待办。"),
                              isOn: preferences.$showCompleted)
                SettingToggle(L10n.text("显示进行中项目"), L10n.text("在今日待办下方列出项目和下一步。"),
                              isOn: preferences.$showProjects)
            }
        case .inbox:
            SettingsGroup(L10n.text("未归类记录")) {
                SettingToggle(L10n.text("按类型分组"), L10n.text("分别列出待办、笔记和收藏。"), isOn: preferences.$groupByType)
                SettingToggle(L10n.text("最早更新的记录优先"), L10n.text("分组时在各组内按更新时间排序。"),
                              isOn: preferences.$oldestFirst)
            }
        case .plan:
            SettingsGroup(L10n.text("日期顺序")) {
                SettingToggle(L10n.text("按日期倒序排列"), L10n.text("从最晚的计划日期开始。"), isOn: preferences.$reverseDays)
                SettingToggle(L10n.text("将未安排的待办置顶"), L10n.text("把没有日期的待办放在所有日期之前。"),
                              isOn: preferences.$unscheduledFirst)
            }
        case .projects, .tasks, .notes:
            SettingsGroup(L10n.text("列表")) {
                if let filter = ModuleFilter(layout) { FilterSetting(model: model, filter: filter, layout: layout) }
                if layout == .projects {
                    SettingToggle(L10n.text("优先显示上次进度"), L10n.text("有进度记录时，用它替代列表中的下一步。"),
                                  isOn: preferences.$lastFirst)
                }
                if layout == .tasks {
                    SettingToggle(L10n.text("显示所属项目"), L10n.text("在待办标题旁显示关联的项目名称。"),
                                  isOn: preferences.$showTaskProject)
                }
            }
            if layout == .notes && model.workspace.ai != nil {
                SettingsGroup(L10n.text("写作")) {
                    SettingToggle(L10n.text("默认勾选 AI 整理"), L10n.text("正文满 %@ 字时，勾选后保存会将正文发送给 AI 生成摘要和标签。", "\(NoteOrganization.minimum)"),
                                  isOn: $organize)
                }
            }
        case .bookmarks:
            BookmarkSettings(model: model)
        case .board:
            SettingsGroup(L10n.text("视图")) {
                SettingToggle(L10n.text("看板按项目分组"), L10n.text("在同一项目下查看待办、笔记和收藏。"), isOn: $grouped)
                    .onChange(of: grouped) { _, value in
                        if model.active?.layout == .board && model.route.detail == nil {
                            model.route.tab = value ? .grouped : .all
                        }
                    }
            }
            SettingsGroup(L10n.text("工作台组件")) {
                DashboardWidgetOptions(model: model, inMenu: false)
            }.id(SettingsPage.Anchor.widgets)
        case .tools:
            SettingsGroup(L10n.text("项目工具")) {
                SettingToggle(L10n.text("显示来源"), L10n.text("显示本机检测到的应用、命令行和配置来源。"),
                              isOn: preferences.$showAgentSources)
            }
        case .list:
            EmptyView()
        }
    }
}

private struct FilterSetting: View {
    let model: Workbench
    let filter: ModuleFilter
    let layout: FeatureLayout
    @AppStorage private var value: PageTab

    init(model: Workbench, filter: ModuleFilter, layout: FeatureLayout) {
        self.model = model
        self.filter = filter
        self.layout = layout
        _value = AppStorage(wrappedValue: .all, filter.key)
    }

    var body: some View {
        SettingRow(L10n.text("默认筛选"), L10n.text("从侧栏进入时使用，也可在页面中临时切换。")) {
            RecallSelect(title: L10n.text("默认筛选"), selection: $value, options: filter.choices)
                .onChange(of: value) { _, tab in
                    guard model.active?.layout == layout, model.route.detail == nil else { return }
                    model.route.scroll = nil
                    model.route.tab = tab
                }
        }
    }
}

private struct BookmarkSettings: View {
    let model: Workbench
    private var display = CollectionDisplayPreferences()
    @AppStorage(CollectionBatch.stackingKey) private var stack = true
    @AppStorage(CollectionProcessingOptions.Key.duplicates) private var duplicates = true

    init(model: Workbench) {
        self.model = model
    }

    var body: some View {
        SettingsGroup(L10n.text("显示")) {
            SettingRow(L10n.text("布局")) {
                RecallSelect(title: L10n.text("布局"), selection: display.$layout, options: CollectionLayout.allCases.map { ($0, $0.localizedLabel) })
            }
            SettingRow(L10n.text("排序")) {
                RecallSelect(title: L10n.text("排序"), selection: display.$sort, options: CollectionSort.allCases.map { ($0, $0.localizedLabel) })
            }
        }
        SettingsGroup(L10n.text("导入")) {
            SettingToggle(L10n.text("自动堆叠"), L10n.text("将同一次导入的多项收藏合为一叠。"), isOn: $stack)
            SettingToggle(L10n.text("识别重复文件"), L10n.text("完全相同的文件共用原件，各自保留标签和归属。"), isOn: $duplicates)
            SettingRow(L10n.text("Provider 规则"), L10n.text("按来源和文件类型自动添加标签、分类和标题。")) {
                RecallButton(L10n.text("管理规则…")) { model.collectionPanel = .rules(nil) }.buttonStyle(Pill())
            }
        }.id(SettingsPage.Anchor.imports)
        CollectionProcessingSettings(model: model).id(SettingsPage.Anchor.processing)
        CollectionAISettings(model: model).id(SettingsPage.Anchor.collectionAI)
    }
}
