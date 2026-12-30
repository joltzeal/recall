import SwiftUI
import RecallContracts

struct PageContent: View {
    @Environment(\.conversationCenter) var conversations
    @Environment(\.recallShortcuts) private var shortcuts
    @Environment(\.credentialDesk) var credentialDesk
    let model: Workbench
    let feature: Feature
    let metrics: Metrics
    var shortcutAvailable = false

    @FocusState private var capturing: Bool
    @State private var captureError: String?
    @State private var duplicate: WorkspaceRecord?
    var preferences = ListPreferences()

    @State var showCredentials = false
    @State var showDocumentSource = false
    @State var resourcesExpanded = true
    @State var showPlanCalendar = false

    var tab: PageTab { model.route.tab }
    var rows: [WorkspaceRecord] { model.rows }
    var tasks: [WorkspaceRecord] { records(.tasks) }
    var resources: [WorkspaceRecord] {
        var items = rows.filter { model.isResource($0) }
        if model.project != nil {
            var seen = Set(items.map(\.id))
            items += model.linked.filter { model.isResource($0) && seen.insert($0.id).inserted }
        }
        return items.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
    }

    private func records(_ layout: FeatureLayout) -> [WorkspaceRecord] {
        rows.filter { model.workspace[$0.id.feature]?.layout == layout }
    }

    var body: some View {
        let visible = model.route.filtered(rows)
        let quick = feature.layout == .board
        let showsCredentials = tab == .resources && model.project != nil && credentialDesk != nil
        if tab == .kanban && (model.project != nil || feature.layout == .board) {
            KanbanView(model: model, project: model.project, tasks: tasks, metrics: metrics)
        } else if tab == .activity, let project = model.project {
            ProjectActivity(model: model, project: project, resources: resources, metrics: metrics)
        } else if feature.layout == .board && tab == .all {
            DashboardView(model: model, metrics: metrics, quickEntry: quickEntry)
        } else if feature.layout == .bookmarks && model.route.detail == nil {
            CollectionLibrary(model: model, metrics: metrics)
        } else if feature.layout == .bookmarks, let row = model.current {
            CollectionReaderPage(model: model, row: row, showMedia: row.collectionKind.inlineMedia,
                                 resume: model.collectionResume) {
                recordExtras(row)
            }.id(row.id)
        } else if feature.layout == .today {
            todayPage
        } else if feature.layout == .plan {
            planPage
        } else if feature.layout == .inbox {
            inboxPage
        } else if (model.emptyPage && !showsCredentials) || (model.route.hasFilters && visible.isEmpty && model.current == nil) {
            VStack(spacing: 0) {
                if quick { quickEntry.padding(.top, ControlMetrics.contentTop) }
                if model.error == nil { empty }
                else { Spacer() }
            }
        } else {
            recordScroll {
                if let item = model.current {
                    detail(item)
                } else {
                    VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
                        if quick { quickEntry }
                        sections(visible)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, ControlMetrics.contentTop).padding(.bottom, ControlMetrics.readingBottom)
                }
            }
        }
    }

    func recordScroll<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
        ScrollViewReader { proxy in
            ScrollView(content: content)
                .onAppear {
                    if let target = model.route.scroll { proxy.scrollTo(target, anchor: .center) }
                }
        }
    }

    var quickEntry: some View {
        VStack(alignment: .leading, spacing: 6) {
            quickField
            if let duplicate, feature.layout != .board || rows.contains(where: { $0.id == duplicate.id }) {
                RecallButton(L10n.text("已收藏，打开「%@」", "\(duplicate.title)")) { model.open(duplicate) }
                    .buttonStyle(FlatButton()).foregroundStyle(Palette.tones[1])
                    .lineLimit(1).truncationMode(.middle).recallHelp(duplicate.title)
                    .padding(.horizontal, metrics.rowMargin)
            }
            if let captureError {
                Text(captureError).font(ContentFont.caption).foregroundStyle(Palette.warning)
                    .padding(.horizontal, metrics.inset)
            }
        }
    }

    @ViewBuilder private func sections(_ visible: [WorkspaceRecord]) -> some View {
        switch feature.layout {
        case .board:
            groups(records(.projects).filter(\.active))
        case .projects:
            projectGroups(visible)
        case .tasks:
            let completed = rows.filter { $0.stage == .completed }.count
            VStack(spacing: 0) {
                heading(L10n.text("待办"), count: "\(completed) / \(rows.count)") { EmptyView() }
                list(visible)
            }
        case .tools:
            if let conversations {
                HStack {
                    RecallTab(title: L10n.text("会话"), selected: conversations.showsSessions) { conversations.showsSessions = true }
                    RecallTab(title: L10n.text("项目工具"), selected: !conversations.showsSessions) { conversations.showsSessions = false }
                }.padding(.horizontal, metrics.rowMargin)
                if conversations.showsSessions {
                    ConversationPage(center: conversations).padding(.horizontal, metrics.inset)
                } else {
                    VStack(spacing: 0) { agentGroups }
                }
            } else {
                VStack(spacing: 0) { agentGroups }
            }
        case .notes:
            list(visible)
        default:
            VStack(spacing: 0) {
                heading(L10n.text("最近更新"), count: "\(rows.count)") { EmptyView() }
                list(rows)
            }
        }
    }

    private func groups(_ active: [WorkspaceRecord]) -> some View {
        let all = tasks + resources
        let keys = Set(active.map(\.id.key))
        var byProject = [UUID: [WorkspaceRecord]]()
        var other = [WorkspaceRecord]()
        for item in all {
            let owners = item.resourceProjects.intersection(keys)
            if owners.isEmpty { other.append(item) }
            for owner in owners { byProject[owner, default: []].append(item) }
        }
        return VStack(spacing: ControlMetrics.sectionGap) {
            ForEach(active) { project in
                VStack(spacing: 0) {
                    heading(project.title) {
                        addTask(project.id.key)
                        resourceButtons(project.id.key)
                    }
                    line(project)
                    list(byProject[project.id.key] ?? [], compact: true)
                }
            }
            if !other.isEmpty {
                VStack(spacing: 0) {
                    heading(L10n.text("其他记录")) {
                        addTask()
                        resourceButtons()
                    }
                    list(other, compact: true)
                }
            }
        }
    }

    func heading<Actions: View>(_ title: String, count: String? = nil, inline: Bool = false,
                                @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 8) {
            Text(title).font(inline ? ContentFont.panelTitle : ContentFont.heading)
                .lineLimit(1).recallHelp(title).accessibilityAddTraits(.isHeader)
            if let count {
                Text(count).monospacedDigit().font(ContentFont.caption).foregroundStyle(Palette.muted).fixedSize()
            }
            Spacer(minLength: 0)
            HStack(spacing: 4, content: actions).font(ContentFont.caption).foregroundStyle(Palette.secondary)
                .lineLimit(1)
        }
        .frame(height: ControlMetrics.sectionHeight)
        .padding(.horizontal, inline ? 0 : metrics.inset)
    }

    private func addTask(_ project: UUID? = nil) -> some View {
        IconButton("Plus", L10n.text("添加待办"), size: 15) { model.create(.tasks, projectID: project) }
    }

    func resourceButtons(_ project: UUID? = nil) -> some View {
        HStack(spacing: 4) {
            IconButton("FilePlus2", L10n.text("写笔记"), size: 15) { model.create(.notes, projectID: project) }
            IconButton("bookmark", L10n.text("添加收藏"), size: 15) { model.create(.bookmarks, projectID: project) }
        }
    }

    func list(_ data: [WorkspaceRecord], compact: Bool = false) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(data) { row in line(row, compact: compact) }
        }
    }

    private func line(_ row: WorkspaceRecord, compact: Bool = false) -> some View {
        let layout = model.workspace[row.id.feature]?.layout
        let task = layout == .tasks
        let done = task && row.stage == .completed
        let height = metrics.row
        let inset = ControlMetrics.inset
        return RecordLine(model: model, row: row, inset: inset, height: height) { actionWidth in
            ZStack(alignment: .leading) {
                RecallButton { openRecord(row) } label: {
                    HStack(spacing: 12) {
                        if layout == .projects {
                            projectLine(row)
                        } else {
                            if task {
                                Color.clear.frame(width: 14, height: 14)
                            } else {
                                Glyph(layout == .bookmarks ? row.collectionKind.symbol : model.workspace[row.id.feature]?.glyph ?? "FileText")
                                    .foregroundStyle(Palette.muted)
                            }
                            Text(row.title).strikethrough(done).foregroundStyle(done ? Palette.muted : Palette.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !compact, feature.layout != .tasks || preferences.showTaskProject,
                               let project = model.projects.first(where: { $0.id.key == row.projectID }) {
                                HStack(spacing: 6) {
                                    Glyph.mark(project.glyph, 14)
                                    Text(project.title).font(ContentFont.caption).foregroundStyle(Palette.muted)
                                }.frame(maxWidth: metrics.agendaProjectWidth, alignment: .trailing)
                                    .recallHelp(project.title)
                            }
                            if task {
                                let today = LocalDay.key()
                                if !row.day.isEmpty || feature.layout == .tasks {
                                    Text(dayLabel(row.day, compact: true))
                                        .font(ContentFont.caption).monospacedDigit()
                                        .foregroundStyle(row.dayGroup(on: today) == .overdue ? Palette.warning : Palette.muted)
                                        .fixedSize().frame(minWidth: ControlMetrics.taskDateWidth, alignment: .trailing)
                                        .recallHelp(row.day.isEmpty ? L10n.text("未安排") : row.day)
                                }
                            }
                            if !compact && !task { timestamp(row) }
                        }
                    }.font(ContentFont.record).lineLimit(1).frame(height: height)
                        .padding(.leading, inset)
                        .padding(.trailing, inset + actionWidth)
                }.buttonStyle(FlatButton(.row)).recallHelp(row.title)
                    .recallContextMenu {
                        if layout == .notes {
                            RecallButton(L10n.text("转为待办…")) { model.proposeTask(row.title, project: row.projectID) }
                        }
                    }
                if task {
                    TaskStageButton(model: model, task: row)
                        .padding(.leading, inset - 6)
                }
            }
        }
        .padding(.horizontal, metrics.rowMargin)
        .id(row.id)
    }

    @ViewBuilder private func projectLine(_ row: WorkspaceRecord) -> some View {
        Glyph.mark(row.glyph, 16)
        HStack(spacing: 5) {
            Text(row.title)
            if row.pinned { Glyph("pin.fill", 11).foregroundStyle(Palette.gold) }
        }.frame(width: metrics.titleWidth, alignment: .leading)
        let fields = ["next", "last", "summary"]
        let progress = fields.map(row.value).first { !$0.isEmpty }
        let path = row.value("path")
        Text(progress ?? (path.isEmpty ? L10n.text("补充下一步") : path))
            .font(progress == nil && !path.isEmpty ? ContentFont.codeCaption : ContentFont.caption)
            .truncationMode(progress == nil ? .middle : .tail)
            .recallHelp(progress ?? (path.isEmpty ? L10n.text("补充下一步") : path))
            .foregroundStyle(Palette.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        if !metrics.narrow {
            HStack(spacing: 6) {
                Text(row.value("projectKind"))
            }.font(ContentFont.caption).foregroundStyle(Palette.muted)
                .frame(width: metrics.compact ? 68 : 90, alignment: .leading).recallHelp(row.value("projectKind"))
        }
        ProjectStageMark(stage: row.projectStage)
        timestamp(row)
    }

    func openRecord(_ row: WorkspaceRecord) {
        model.route.scroll = row.id
        model.open(row)
    }

    @ViewBuilder func timestamp(_ row: WorkspaceRecord) -> some View {
        if let updated = row.updated, !metrics.narrow {
            Text(updated, format: .relative(presentation: .named))
                .font(ContentFont.caption).monospacedDigit().foregroundStyle(Palette.muted)
                .frame(width: metrics.compact ? 63 : 72, alignment: .trailing)
                .recallHelp(updated.formatted(date: .long, time: .shortened))
        }
    }

    @ViewBuilder var empty: some View {
        if model.route.hasFilters {
            EmptyState("line.3.horizontal.decrease.circle", L10n.text("没有符合条件的%@", "\(feature.label)"),
                       hint: L10n.text("清除筛选后可以查看全部%@。", "\(feature.label)"), size: .page) {
                RecallButton(L10n.text("清除筛选")) { model.route.clearFilters() }
            }
        } else if model.project != nil && tab == .tasks {
            EmptyState("CircleCheck", L10n.text("还没有项目待办"), hint: L10n.text("添加一条待办，记录这个项目的下一步。"), size: .page) {
                createButton(L10n.text("添加待办"), .tasks)
            }
        } else if model.project != nil && tab == .resources {
            EmptyState("FileText", L10n.text("还没有项目资料"), hint: L10n.text("在这里集中查看项目的笔记和收藏。"), size: .page) {
                if let project = model.project { resourceCreation(project) }
            }
        } else {
            let copy = emptyCopy
            EmptyState(feature.glyph, copy.title, hint: copy.hint, size: .page) {
                if let button = copy.button {
                    createButton(button, copy.layout)
                } else if feature.agents != nil {
                    createButton(L10n.text("新建项目"), .projects)
                }
            }
        }
    }

    @ViewBuilder func createButton(_ title: String, _ layout: FeatureLayout) -> some View {
        if model.workspace.feature(layout)?.writer != nil {
            RecallButton { model.create(layout) } label: {
                RecallLabel(title, symbol: "Plus")
            }
        }
    }

    private var emptyCopy: (title: String, hint: String?, button: String?, layout: FeatureLayout) {
        switch feature.layout {
        case .board: (L10n.text("还没有记录"), L10n.text("项目进度、今日待办和最近收集的资料会显示在这里。"), L10n.text("写笔记"), .notes)
        case .projects: (L10n.text("还没有项目"), L10n.text("拖入一个文件夹，或点击「添加项目」填写名称。"), L10n.text("添加项目"), .projects)
        case .inbox: (L10n.text("收集箱已清空"), L10n.text("未关联项目的待办、笔记和收藏会出现在这里。"), nil, .tasks)
        case .tasks: (L10n.text("还没有待办"), L10n.text("写下接下来要做的一件事。"), L10n.text("添加待办"), .tasks)
        case .today: (L10n.text("今天还没有安排"), L10n.text("写下今天要做的第一件事。"), L10n.text("添加待办"), .tasks)
        case .plan: (L10n.text("还没有计划"), L10n.text("选择日期，安排接下来的待办。"), L10n.text("安排待办"), .tasks)
        case .notes: (L10n.text("还没有笔记"), L10n.text("记下第一个想法，之后再关联项目。"), L10n.text("写笔记"), .notes)
        case .bookmarks: (L10n.text("还没有收藏"), L10n.text("拖入文件、图片，或粘贴文字和链接。"), L10n.text("添加收藏"), .bookmarks)
        case .tools: (L10n.text("还没有可打开的项目"), L10n.text("从本地文件夹创建项目。"), nil, .tools)
        case .list: (L10n.text("暂无记录"), nil, L10n.text("添加"), .list)
        }
    }

    private var quickPrompt: String {
        switch (feature.layout, model.quickInput.kind) {
        case (.today, .tasks): L10n.text("添加今日待办，或粘贴链接…")
        case (.today, .notes), (.inbox, .notes): L10n.text("写下想法…")
        case (.today, .bookmarks), (.inbox, .bookmarks): L10n.text("粘贴链接或要收藏的文字…")
        default: L10n.text("记下待办、想法或粘贴链接…")
        }
    }

    private var quickField: some View {
        @Bindable var bound = model
        return HStack(spacing: 10) {
            CaptureMenu(model: model)
            RecallTextField(quickPrompt, text: $bound.quickInput.text, axis: .vertical, embedded: true)
                .lineLimit(1...3).padding(.vertical, ControlMetrics.fieldVertical)
                .focused($capturing).accessibilityLabel(L10n.text("快速记录"))
                .onSubmit { submit() }
                .onChange(of: model.quickInput.text) {
                    captureError = nil
                    duplicate = nil
                }
            if shortcutAvailable && model.quickInput.text.isEmpty {
                KeyHint(text: shortcuts[.capture].hint).recallHelp(L10n.text("全局快速记录"))
            }
            CaptureTypeSelect(workspace: model.workspace, input: $bound.quickInput)
            QuickNoteOptions(input: $bound.quickInput, workspace: model.workspace)
            IconButton("ArrowRight", L10n.text("添加记录")) { submit() }
                .disabled(model.quickInput.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.disabled(model.busy).padding(.horizontal, ControlMetrics.fieldInset).frame(minHeight: ControlMetrics.quickHeight)
            .recallInputGroup()
            .padding(.horizontal, metrics.inset)
    }

    private func submit() {
        guard !model.busy, !NoteEditSession.composing() else { return }
        captureError = nil
        let snapshot = model.quickInput
        let organize = snapshot.organizeNote && snapshot.longNote && model.workspace.ai != nil
        model.busy = true
        Task {
            defer {
                model.busy = false
                if captureError != nil { capturing = true }
            }
            do {
                let saved = try await snapshot.save(in: model.workspace)
                model.quickInput = QuickCaptureInput()
                if feature.layout == .inbox, let type = model.route.inboxType, type != saved.id.feature {
                    model.route.inboxType = nil
                    model.route.scroll = nil
                }
                model.refresh()
                if organize && saved.values["insight"] == nil {
                    model.notice = L10n.text("已保存，AI 整理失败")
                } else { model.notice = saved.values["fetchPending"] == nil ? L10n.text("已添加") : L10n.text("已收藏") }
            } catch let match as DuplicateBookmark {
                duplicate = match.existing
                capturing = true
            } catch {
                captureError = error.localizedDescription
            }
        }
    }
}

struct TaskStageButton: View {
    let model: Workbench
    let task: WorkspaceRecord

    var body: some View {
        let done = task.stage == .completed
        RecallButton {
            model.commit(task.changingStage(to: done ? .waiting : .completed), previousStage: task.stage)
        } label: {
            StageMark(stage: task.stage).frame(width: 26, height: 26)
        }.buttonStyle(FlatButton(.inline)).accessibilityLabel(done ? L10n.text("恢复待办") : L10n.text("完成待办"))
            .recallHelp(done ? L10n.text("恢复待办") : L10n.text("完成待办"))
            .recallContextMenu {
                ForEach(Stage.allCases, id: \.self) { stage in
                    RecallButton(stage.localizedLabel) { model.commit(task.changingStage(to: stage), previousStage: task.stage) }
                }
                Divider()
                MoveToTrashButton(model: model, row: task)
            }
    }
}

extension Route {
    func filtered(_ rows: [WorkspaceRecord]) -> [WorkspaceRecord] {
        guard detail == nil, hasFilters else { return rows }
        return rows.filter { row in
            if let noteKind, row.noteKind != noteKind { return false }
            if let noteProject, row.projectID != noteProject { return false }
            if let noteTag, !row.noteTags.contains(where: { $0.lowercased() == noteTag.lowercased() }) {
                return false
            }
            switch tab {
            case .active: return row.active
            case .paused: return row.projectStage == .paused
            case .planned: return row.projectStage == .planned
            case .finished: return row.projectStage == .completed
            case .pending: return row.stage != .completed
            case .completed: return row.stage == .completed
            case .pinned: return row.pinned
            default: return true
            }
        }
    }
}

func dayLabel(_ day: String, compact: Bool = false, now: Date = .now) -> String {
    if day.isEmpty { return L10n.text("未安排") }
    let today = LocalDay.key(now)
    if day == today { return L10n.text("今天") }
    if day > today, let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now),
       day == LocalDay.key(tomorrow) { return L10n.text("明天") }
    if compact, day.count == 10, day.prefix(5) == today.prefix(5) {
        return day.suffix(5).replacingOccurrences(of: "-", with: "/")
    }
    return day
}
