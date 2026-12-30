#if DEBUG
import SwiftUI

/// The preview lives in the normal settings scroll view. All values are local to this visit.
struct ComponentGallery: View {
    @Binding var toast: RecallToast?
    let previewSound: @MainActor (RecallSound) -> Void
    @State private var disabled = false
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                RecallCheckbox(L10n.text("预览禁用状态"), isOn: $disabled)
                Spacer()
                RecallButton(L10n.text("重置示例")) {
                    toast = nil
                    disabled = false
                    revision += 1
                }.buttonStyle(Pill())
            }
            GallerySamples(toast: $toast, previewSound: previewSound).id(revision).disabled(disabled)
        }
    }
}

private struct GallerySamples: View {
    @Namespace private var sidebarSelection
    @State private var sidebarItem = 0
    private let options = [L10n.text("设计"), L10n.text("开发"), L10n.text("测试"), L10n.text("文档"), L10n.text("运营"), L10n.text("产品"), L10n.text("调研"), L10n.text("归档"), L10n.text("其他")]
        .enumerated().map { (value: $0.offset, title: $0.element) }
    @State private var name = ""
    @State private var password = ""
    @State private var tags = L10n.text("工作 阅读")
    @State private var notes = L10n.text("输入多行文字，试试换行和滚动。\n第一行\n第二行\n第三行\n第四行")
    @State private var query = ""
    @State private var address = "example"
    @State private var number = 3
    @State private var lower = 0
    @State private var upper = 100
    @State private var selection = 0
    @State private var palette = ColorPreset.graphite.id
    @State private var group = 1
    @State private var multiple: Set<Int> = [0, 1]
    @State private var scope = 0
    @State private var notifications = true
    @State private var pinned = false
    @State private var archived = true
    @State private var date = Date()
    @State private var showPanel = false
    @State private var quickText = ""
    @State private var quickNote = false
    @State private var showSheet = false
    @State private var confirm = false
    @State private var chooseAction = false
    @Binding var toast: RecallToast?
    let previewSound: @MainActor (RecallSound) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var alertMessage: String?
    @State private var noteFocused = false
    @State private var actionNotice = false
    @State private var fileName: String?
    @State private var tab = 0
    @State private var hasTag = true
    @State private var referenced = false
    @State private var showResult = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            actions
            notificationsPreview
            section(L10n.text("动效与音效")) {
                HStack {
                    RecallActivitySignal(style: .pixel, state: .running)
                    RecallActivitySignal(style: .cat, state: .idle)
                    RecallActivitySignal(style: .dog, state: .running)
                    RecallActivitySignal(style: .wave, state: .approval)
                    RecallActivitySignal(style: .lights, state: .done)
                }
                HStack {
                    RecallCheckbox(L10n.text("置顶"), isOn: $pinned)
                    RecallSegmentedControl(title: L10n.text("显示范围"), selection: $scope,
                                           options: [(0, L10n.text("全部")), (1, L10n.text("进行中")), (2, L10n.text("已完成"))])
                }
                if reduceMotion {
                    Text(L10n.text("已跟随系统减少动态效果")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                }
                RecallSoundSamples(play: previewSound)
            }
            inputs
            section(L10n.text("拖动调整宽度")) { WidthSample() }
            section(L10n.text("AI 对话与成果")) { AssistantSamples() }
            selectionControls
            section(L10n.text("配色选择器")) {
                RecallPalettePicker(options: Array(ColorPreset.builtins.prefix(4)), selection: $palette)
            }
            section(L10n.text("侧栏导航")) {
                HStack {
                    ForEach(Array([L10n.text("看板"), L10n.text("今天")].enumerated()), id: \.offset) { index, title in
                        RecallButton(title) { sidebarItem = index }
                            .buttonStyle(FlatButton(.quiet))
                            .padding(ControlMetrics.inset)
                            .modifier(SidebarSurface(active: sidebarItem == index, selection: sidebarSelection))
                    }
                }
            }
            section(L10n.text("状态历史与趋势")) {
                RecallHistoryStrip(colors: (0..<60).map { index in
                    if index < 12 { return nil }
                    return index == 35 ? DashboardTheme.rose : DashboardTheme.mint
                })
                RecallTrend(series: [
                    .init(values: [7, 14, 12, 26, 11, nil, 12, 14], tint: DashboardTheme.sky),
                    .init(values: [4, 7, 3, 4, 5, 8, 5, 3], tint: DashboardTheme.mint)
                ], showScale: true).frame(height: SiteTheme.chartHeight)
            }
            section(L10n.text("甘特图")) {
                let now = DateInput.calendar.startOfDay(for: date)
                let end = DateInput.calendar.date(byAdding: .day, value: 3, to: now) ?? now
                RecallGantt(items: [
                    GanttItem(id: UUID(), title: L10n.text("整理资料"), status: L10n.text("已完成"), tint: Palette.tones[2],
                              dates: now...now, percent: 100) { toast = RecallToast(L10n.text("整理资料")) },
                    GanttItem(id: UUID(), title: L10n.text("撰写初稿"), status: L10n.text("进行中"), tint: Palette.gold,
                              dates: now...end, percent: 45) { toast = RecallToast(L10n.text("撰写初稿")) },
                    GanttItem(id: UUID(), title: L10n.text("校对"), status: L10n.text("待办"), tint: Palette.muted,
                              dates: nil, percent: 0) { toast = RecallToast(L10n.text("校对")) }
                ], now: now)
                .frame(height: ControlMetrics.tabBar + ControlMetrics.ganttRowHeight * 3)
            }
            tagsAndFiles
            presentation
            feedback
            SettingsGroup(L10n.text("设置行")) {
                SettingToggle(L10n.text("接收提醒"), L10n.text("控制上方的提醒时间选项"), isOn: $notifications)
                SettingRow(L10n.text("快速操作")) {
                    AddAction(title: L10n.text("添加标签")) { tags += L10n.text(" 示例") }
                }
            }
        }
    }

    private var actions: some View {
        section(L10n.text("按钮与操作菜单")) {
            HStack(spacing: ControlMetrics.inset) {
                Glyph.mark("CalendarDays")
                Glyph.mark("hourglass")
                Glyph.mark("globe")
                Glyph.mark("FileText")
            }.accessibilityLabel(L10n.text("单色内容图标"))
            HStack {
                RecallSubmitButton(title: L10n.text("保存")) { toast = RecallToast(L10n.text("已保存示例")) }
                RecallButton(L10n.text("置顶")) { pinned.toggle() }.buttonStyle(Pill(selected: pinned))
                RecallButton(L10n.text("取消")) { toast = nil }
                RecallButton { toast = RecallToast(L10n.text("已收藏示例")) } label: {
                    Glyph("star", ControlMetrics.navIcon)
                        .frame(width: ControlMetrics.railButton, height: ControlMetrics.railButton)
                }
                .buttonStyle(FlatButton(.fitted, radius: ControlMetrics.navRadius))
                .accessibilityLabel(L10n.text("收藏示例")).recallRailHelp(L10n.text("收藏示例"))
                Spacer()
                RecallMenu(L10n.text("更多")) {
                    RecallButton(L10n.text("生成副本")) { name += L10n.text(" 副本") }
                    RecallMenuToggle(L10n.text("置顶"), isOn: $pinned)
                    RecallSubmenu(L10n.text("填入名称")) {
                        ForEach(options, id: \.value) { item in
                            RecallButton(item.title) { name = item.title }
                        }
                    }
                    Divider()
                    RecallButton(L10n.text("清空名称…"), role: .destructive) { confirm = true }
                }
            }
            HStack {
                if let url = URL(string: "https://example.com") {
                    RecallLink(L10n.text("示例链接"), destination: url)
                        .environment(\.openURL, OpenURLAction { _ in
                            toast = RecallToast(L10n.text("已触发示例链接"))
                            return .handled
                        })
                }
                Spacer()
                Text(L10n.text("右键菜单")).recallContextMenu { sampleCommands }
                RecallIconMenu(title: L10n.text("示例操作")) { sampleCommands }
            }
        }
        .recallConfirmation(L10n.text("清空示例名称？"), isPresented: $confirm) {
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(L10n.text("清空"), role: .destructive) { name = ""; toast = RecallToast(L10n.text("已清空名称")) }
        }
    }

    private var notificationsPreview: some View {
        section(L10n.text("提示与确认")) {
            HStack {
                RecallButton(L10n.text("Alert 提示")) { alertMessage = L10n.text("示例已保存。") }
                RecallButton(L10n.text("清空名称…")) { confirm = true }
                RecallButton(L10n.text("普通 Toast")) { toast = RecallToast(L10n.text("已保存示例")) }
                RecallButton(L10n.text("可撤销 Toast")) {
                    let original = pinned
                    pinned.toggle()
                    toast = RecallToast(pinned ? L10n.text("已置顶示例") : L10n.text("已取消置顶")) { [binding = $pinned] in
                        binding.wrappedValue = original
                    }
                }
            }.buttonStyle(Pill())
            if actionNotice {
                RecallActionToast(symbol: "bookmark", message: L10n.text("将示例收藏关联到项目？"), duration: .persistent,
                                   dismiss: { actionNotice = false }, expire: {}) {
                    HStack {
                        RecallButton(L10n.text("关联")) {
                            actionNotice = false
                            toast = RecallToast(L10n.text("已关联示例"))
                        }.buttonStyle(PrimaryButton())
                        RecallButton(L10n.text("稍后")) { actionNotice = false }
                    }
                }
            } else {
                RecallButton(L10n.text("预览应用内建议")) { actionNotice = true }
            }
        }
        .recallAlert(L10n.text("保存结果"), message: $alertMessage)
    }

    @ViewBuilder private var sampleCommands: some View {
        RecallButton(L10n.text("使用示例名称")) { name = L10n.text("示例") }
        RecallMenuToggle(L10n.text("置顶"), isOn: $pinned)
        RecallButton(L10n.text("清空名称…"), role: .destructive) { confirm = true }
    }

    private var inputs: some View {
        section(L10n.text("输入与校验")) {
            RecallTextField(L10n.text("名称"), text: $name)
            RecallTextField(L10n.text("快速输入"), text: $name, size: .quick)
            HStack {
                RecallTextField(L10n.text("紧凑输入"), text: $name, size: .compact)
                RecallTextField(L10n.text("行内输入"), text: $name, size: .inline)
            }
            RecallSecureField(L10n.text("密码"), text: $password)
            RecallTagField(title: L10n.text("标签"), text: $tags)
            RecallTextField(L10n.text("网址"), text: $address,
                            error: address.hasPrefix("https://") ? nil : L10n.text("请以 https:// 开头"))
            RecallTextArea(title: L10n.text("备注"), text: $notes, noteFocus: $noteFocused).frame(height: 78)
            RecallTextField(L10n.text("输入已禁用"), text: .constant(L10n.text("只读示例"))).disabled(true)
            HStack {
                RecallNumberField(title: L10n.text("数量"), value: Binding(
                    get: { number }, set: { number = min(100, max(0, $0)) }
                )).frame(width: 90)
                RecallStepper(L10n.text("数量 %@", "\(number)"), value: $number, in: 0...100)
            }
            HStack {
                RecallStepper(L10n.text("最小值 0 · %@", "\(lower)"), value: $lower, in: 0...100)
                Spacer()
                RecallStepper(L10n.text("最大值 100 · %@", "\(upper)"), value: $upper, in: 0...100)
            }
        }
    }

    private var selectionControls: some View {
        section(L10n.text("选择与筛选")) {
            HStack {
                Text(L10n.text("分类"))
                Spacer()
                RecallSelect(title: L10n.text("分类"), selection: $selection, options: options)
                RecallSelect(title: L10n.text("紧凑分类"), selection: $selection, options: options, symbol: "tag", compact: true)
            }
            HStack {
                Text(L10n.text("可搜索单选"))
                Spacer()
                RecallSearchSelect(title: L10n.text("分组"), selection: $group, options: options)
            }
            HStack {
                Text(L10n.text("多选"))
                Spacer()
                RecallMultiSelect(title: L10n.text("选择分类"), selection: $multiple, options: options)
                    .frame(maxWidth: 240, alignment: .trailing)
            }
            HStack {
                RecallCheckbox(L10n.text("归档"), isOn: $archived)
                Spacer()
                RecallToggle(L10n.text("接收提醒"), isOn: $notifications)
            }
            Group {
                RecallDatePicker(title: L10n.text("日期"), selection: $date, displayedComponents: .date)
                RecallDatePicker(title: L10n.text("时间"), selection: $date, displayedComponents: .hourAndMinute)
                RecallDatePicker(title: L10n.text("提醒时间"), selection: $date)
            }.disabled(!notifications)
        }
    }

    private var tagsAndFiles: some View {
        section(L10n.text("标签与文件")) {
            HStack {
                RecallTab(title: L10n.text("标签"), selected: tab == 0, symbol: "tag") { tab = 0 }
                RecallTab(title: L10n.text("文件"), selected: tab == 1, symbol: "Folder") { tab = 1 }
            }
            if tab == 0 {
                HStack {
                    if hasTag {
                        RecallTagChip(title: L10n.text("设计"), note: "2/3", removeTitle: L10n.text("移除设计标签")) { hasTag = false }
                    } else {
                        AddAction(title: L10n.text("添加设计标签")) { hasTag = true }
                    }
                    RecallChoiceChip(title: L10n.text("工作台资料"), selected: referenced,
                                     actionTitle: referenced ? L10n.text("移除引用") : L10n.text("引用资料")) { referenced.toggle() }
                    Spacer()
                    RecallTaskMark(done: referenced)
                    Text(referenced ? L10n.text("已完成") : L10n.text("未完成"))
                }
            } else {
                HStack {
                    RecallButton {
                        if let url = RecallFilePanel.open(.filesAndDirectories, title: L10n.text("预览文件选择"), prompt: L10n.text("选择")).first {
                            fileName = url.lastPathComponent
                        }
                    } label: {
                        RecallLabel(L10n.text("选择文件或目录"), symbol: "Folder")
                    }.buttonStyle(Pill())
                    if let fileName {
                        Text(verbatim: fileName).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
        }
    }

    private var presentation: some View {
        section(L10n.text("浮层与对话框")) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    RecallTab(title: L10n.text("待办"), selected: !quickNote, symbol: "CircleCheck") { quickNote = false }
                    RecallTab(title: L10n.text("笔记"), selected: quickNote, symbol: "FileText") { quickNote = true }
                    Spacer()
                    RecallButton(L10n.text("清空")) { quickText = "" }
                }.panelHeader(floating: true)
                RecallTextField(quickNote ? L10n.text("写下想法…") : L10n.text("接下来要做什么？"), text: $quickText, embedded: true)
                    .font(ContentFont.fieldTitle)
                    .padding(ControlMetrics.panelInset)
                    .recallInputGroup(prominent: true)
                    .padding([.horizontal, .bottom], ControlMetrics.floatingInset)
            }.floatingPanelSurface()
            HStack {
                RecallButton(L10n.text("编辑标签")) { showPanel = true }
                    .buttonStyle(Pill())
                    .recallPopover(isPresented: $showPanel) {
                        RecallPopover(symbol: "tag", title: L10n.text("标签")) {
                            RecallButton(L10n.text("完成")) { showPanel = false }
                        } content: {
                            RecallTagField(title: L10n.text("标签"), text: $tags, size: .compact)
                                .onSubmit { showPanel = false }
                        }
                    }
                RecallButton(L10n.text("查看日历")) { showSheet = true }
                    .buttonStyle(Pill())
                    .recallSheet(isPresented: $showSheet) {
                        VStack(spacing: 0) {
                            HStack {
                                Text(L10n.text("选择日期")).font(ContentFont.title)
                                Spacer()
                                RecallButton(L10n.text("完成")) { showSheet = false }
                                    .buttonStyle(PrimaryButton()).recallShortcut(.cancel)
                            }.panelHeader()
                            RecallCalendar(title: L10n.text("日期"), selection: $date, showsLunarDates: true, onMonthChange: { date = $0 }) { day in
                                let marked = DateInput.calendar.isDateInWeekend(day)
                                let label = DateInput.label(day, components: .date)
                                return (marked, marked ? label + L10n.text(" · 周末") : label)
                            }
                            .padding(.horizontal, ControlMetrics.panelInset)
                            .scrollableFields(failure: nil)
                        }.frame(width: ControlMetrics.popoverWidth)
                    }
                RecallButton(L10n.text("设置名称…")) { chooseAction = true }
                    .recallActionDialog(L10n.text("设置示例名称"), isPresented: $chooseAction) {
                        RecallButton(L10n.text("使用分类名称")) { name = options[selection].title }
                        RecallButton(L10n.text("使用分组名称")) { name = options[group].title }
                        RecallButton(L10n.text("取消"), role: .cancel) {}
                    }
            }
        }
    }

    private var feedback: some View {
        section(L10n.text("搜索与状态反馈")) {
            RecallSearchField(L10n.text("搜索分类"), text: $query)
            let matches = options.filter { query.isEmpty || $0.title.localizedStandardContains(query) }
            if matches.isEmpty {
                EmptyState("Search", L10n.text("没有匹配的分类")) {
                    RecallButton(L10n.text("清空搜索")) { query = "" }
                }
            } else {
                PopoverList(count: matches.count, visibleRows: 3) {
                    ForEach(matches, id: \.value) { item in
                        PopoverChoice(title: item.title, selected: selection == item.value) { selection = item.value }
                    }
                }
            }
            RecallLoading(L10n.text("正在载入"), showsLabel: true, delayed: true)
            RecallSkeleton(lines: 2)
            HStack {
                RecallGeneratedText(text: showResult ? L10n.text("沿海湿地的候鸟迁徙与栖息地保护") : L10n.text("观鸟记录"),
                                    generated: true, loading: false)
                RecallButton(L10n.text("替换文字")) { showResult.toggle() }.buttonStyle(Pill())
            }
            RecallProgress(value: Double(matches.count), total: Double(options.count))
                .accessibilityLabel(L10n.text("匹配比例"))
            RecallDisclosure(L10n.text("键盘操作")) {
                HStack {
                    KeyHint(text: "Tab")
                    Text(L10n.text("移动焦点"))
                    KeyHint(text: "↑ ↓")
                    Text(L10n.text("浏览搜索结果"))
                    KeyHint(text: "↩")
                    Text(L10n.text("选择"))
                    KeyHint(text: "Esc")
                    Text(L10n.text("关闭"))
                }
                .font(ContentFont.caption).foregroundStyle(Palette.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.text("按 Tab 移动焦点。在可搜索单选中用上下键浏览，按回车选择，按 Esc 关闭。"))
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(ContentFont.heading).foregroundStyle(Palette.secondary).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 12, content: content)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
        }
    }
}

private struct WidthSample: View {
    @State private var width: CGFloat = 200
    @State private var preview: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let current = min(proxy.size.width, preview ?? width)
            Text(L10n.text("宽度 %@", "\(Int(current))"))
                .padding(.leading, ControlMetrics.inset)
                .frame(width: current, height: ControlMetrics.tabBar, alignment: .leading)
                .background(Palette.action, in: RoundedRectangle(cornerRadius: ControlMetrics.radius))
                .overlay(alignment: .trailing) {
                    RecallWidthHandle(active: preview != nil) { event in
                        switch event {
                        case .changed(_, let translation), .ended(_, let translation):
                            preview = min(proxy.size.width, max(100, width + translation.width))
                            if case .ended = event {
                                width = preview ?? width
                                preview = nil
                            }
                        case .cancelled: preview = nil
                        }
                    }
                }
        }.frame(height: ControlMetrics.tabBar)
    }
}

struct AssistantSamples: View {
    @State private var input = ""
    @State private var question = L10n.text("总结今天的进度")
    @State private var attached = true
    @State private var preview = false
    @State private var version = 0
    @FocusState private var focused: Bool

    var body: some View {
        let code = version == 0 ? "let progress = 1.0" : "let progress = 0.5"
        VStack(alignment: .leading, spacing: ControlMetrics.inset) {
            RecallAIConversation(compact: true) {
                RecallAIQuestion(text: question)
                RecallAIRunActivity(title: L10n.text("执行过程"), detail: L10n.text("2 次调用")) {
                    RecallLabel(L10n.text("核对资料"), symbol: "checkmark.circle")
                    RecallLabel(L10n.text("生成摘要"), symbol: "checkmark.circle")
                }
                RecallAIResponse(text: "```swift\n\(code)\n```") {
                    RecallButton(L10n.text("填入输入框")) { input = question }
                }
            }.frame(height: 210)
            RecallAIArtifact(title: L10n.text("进度摘要")) {
                RecallButton(L10n.text("切换版本")) { version = 1 - version }
            } content: {
                Text(version == 0 ? L10n.text("全部完成") : L10n.text("完成一半"))
            }
            RecallAIComposer(text: $input, focus: $focused, placeholder: L10n.text("本地预览"), compact: true,
                             canSend: !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                             send: { question = input; input = "" }) {
                if attached {
                    RecallAIAttachment(title: L10n.text("进度.md"), symbol: "doc.text", preview: { preview = true }) {
                        attached = false
                    }.recallPopover(isPresented: $preview) {
                        Text(L10n.text("今日进度")).padding(ControlMetrics.popoverInset)
                    }
                }
            } tools: {
                IconButton("paperclip", L10n.text("添加示例资料")) { attached = true }.disabled(attached)
            }
        }
    }
}
#endif
