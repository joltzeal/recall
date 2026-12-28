import SwiftUI
import RecallContracts

struct ProjectAgenda {
    enum Period: String, CaseIterable {
        case overdue = "已逾期"
        case today = "今天"
        case later = "接下来"
        case unscheduled = "未安排"
        case completed = "已完成"
    }

    let groups: [Period: [WorkspaceRecord]]
    let total: Int
    let scheduled: Int
    let review: Int
    let pending: [WorkspaceRecord]

    init(_ tasks: [WorkspaceRecord], today: String = LocalDay.key()) {
        total = tasks.count
        review = tasks.count { $0.stage == .review }
        scheduled = tasks.count { $0.scheduled(on: today) }
        var grouped = Dictionary(grouping: tasks) { task -> Period in
            if task.stage == .completed { return .completed }
            if task.day.isEmpty { return .unscheduled }
            if task.dayGroup(on: today) == .overdue { return .overdue }
            return task.scheduled(on: today) ? .today : .later
        }
        grouped[.overdue]?.sort { $0.day < $1.day }
        grouped[.today]?.sort { $0.day < $1.day }
        grouped[.later]?.sort { $0.taskStartDay < $1.taskStartDay }
        groups = grouped
        pending = Period.allCases.filter { $0 != .completed }.flatMap { grouped[$0] ?? [] }
    }

    var completed: Int { groups[.completed]?.count ?? 0 }
    var overdue: Int { groups[.overdue]?.count ?? 0 }
    var dueToday: Int { groups[.today]?.count ?? 0 }
}

extension PageContent {
    var projectColumns: [GridItem] {
        [GridItem(.adaptive(minimum: ControlMetrics.projectCardMinimum), spacing: ControlMetrics.boardGap)]
    }

    @ViewBuilder func projectGroups(_ rows: [WorkspaceRecord]) -> some View {
        let groups = Dictionary(grouping: rows, by: \.projectStage)
        ForEach([ProjectStage.active, .paused, .planned, .completed], id: \.self) { stage in
            if let items = groups[stage] {
                VStack(alignment: .leading, spacing: ControlMetrics.inset) {
                    HStack(spacing: ControlMetrics.inset) {
                        ProjectStageMark(stage: stage)
                        Text(stage.localizedLabel).font(ContentFont.title).accessibilityAddTraits(.isHeader)
                        Text("\(items.count)").font(ContentFont.caption).monospacedDigit().foregroundStyle(Palette.muted)
                    }.frame(height: ControlMetrics.height)
                    LazyVGrid(columns: projectColumns, spacing: ControlMetrics.boardGap) {
                        ForEach(items.sorted { $0.pinned && !$1.pinned }) { project in
                            projectCard(project).id(project.id)
                        }
                    }
                }.padding(.horizontal, metrics.inset)
            }
        }
    }

    private func projectCard(_ project: WorkspaceRecord) -> some View {
        let lastFirst = preferences.lastFirst || project.projectStage == .completed
        let fields = lastFirst ? ["last", "next", "goal", "summary", "path"] : ["next", "last", "goal", "summary", "path"]
        let field = fields.first { !project.value($0).isEmpty }
        let captions = ["last": L10n.text("上次进度"), "next": L10n.text("下一步"), "goal": L10n.text("目标"), "summary": L10n.text("摘要"), "path": L10n.text("目录")]
        return RecordLine(model: model, row: project, inset: ControlMetrics.inset,
                          height: ControlMetrics.projectCardHeight, actionsOnLastLine: true) { actions in
            RecallButton { openRecord(project) } label: {
                VStack(alignment: .leading, spacing: ControlMetrics.fieldInset) {
                    HStack(spacing: ControlMetrics.inset) {
                        Glyph.mark(project.glyph, 17)
                        Text(verbatim: project.title).lineLimit(1).font(ContentFont.title)
                        if project.pinned { Glyph("pin.fill", 12).foregroundStyle(Palette.gold) }
                    }
                    if let field, let caption = captions[field] {
                        Text(verbatim: caption + " · " + project.value(field))
                            .font(ContentFont.record).foregroundStyle(Palette.secondary)
                            .lineSpacing(3).lineLimit(2).truncationMode(field == "path" ? .middle : .tail)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: ControlMetrics.inset) {
                        if let date = project.updated {
                            Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                                .monospacedDigit().fixedSize()
                        }
                        if let kind = project.values["projectKind"] { Text(verbatim: kind).lineLimit(1) }
                    }
                    .font(ContentFont.caption).foregroundStyle(Palette.muted)
                    .padding(.trailing, actions)
                }
                .multilineTextAlignment(.leading)
                .padding(ControlMetrics.projectCardInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: ControlMetrics.projectCardHeight)
            }
            .buttonStyle(FlatButton(.chip))
            .recallHelp([project.title, field.map(project.value), project.values["projectKind"]]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
        }
    }

    func projectTasks() -> some View {
        let agenda = ProjectAgenda(tasks)
        return LazyVStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
            HStack(spacing: ControlMetrics.boardGap) {
                Text(agenda.pending.isEmpty ? L10n.text("待办已全部完成") : L10n.text("待处理 %@", "\(agenda.pending.count)")).font(ContentFont.panelTitle)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                taskCompletion(agenda)
                RecallButton {
                    model.route.todayOnly = false
                    model.route.scroll = nil
                    model.route.tab = .kanban
                } label: {
                    RecallLabel(L10n.text("任务看板"), symbol: "LayoutDashboard")
                }.buttonStyle(Pill())
            }
            .padding(.horizontal, metrics.inset)
            ForEach(ProjectAgenda.Period.allCases, id: \.self) { period in
                if let items = agenda.groups[period] {
                    VStack(spacing: 0) {
                        heading(period.localizedLabel, count: "\(items.count)") { EmptyView() }
                            .foregroundStyle(period == .overdue ? Palette.warning : Palette.secondary)
                        projectTaskRows(items)
                    }
                    .background(Palette.section, in: RoundedRectangle(cornerRadius: ControlMetrics.boardRadius))
                    .padding(.horizontal, metrics.inset)
                }
            }
        }
    }

    func projectTaskRows(_ items: [WorkspaceRecord], inline: Bool = false) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { task in
                AgendaTask(model: model, task: task, metrics: metrics,
                           overdue: task.dayGroup(on: LocalDay.key()) == .overdue, inProject: true)
                    .id(task.id)
            }
        }
        .padding(.horizontal, inline ? -ControlMetrics.inset : metrics.rowMargin)
    }

    private func taskCompletion(_ agenda: ProjectAgenda) -> some View {
        HStack(spacing: ControlMetrics.inset) {
            Text(L10n.text("已完成 %@ / %@", "\(agenda.completed)", "\(agenda.total)")).monospacedDigit()
                .font(ContentFont.caption).foregroundStyle(Palette.secondary)
            RecallProgress(value: Double(agenda.completed), total: Double(agenda.total))
                .frame(width: metrics.dailyProgressWidth).controlSize(.small)
                .accessibilityLabel(L10n.text("待办完成进度"))
        }
    }
}
