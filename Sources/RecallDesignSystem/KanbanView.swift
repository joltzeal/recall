import SwiftUI
import UniformTypeIdentifiers
import RecallContracts

struct ProjectStageMark: View {
    let stage: ProjectStage

    var body: some View {
        Group {
            switch stage {
            case .planned: StageMark(stage: .waiting)
            case .active: StageMark(stage: .active)
            case .paused: Glyph("Pause", 14).foregroundStyle(Palette.muted)
            case .completed: StageMark(stage: .completed)
            }
        }.accessibilityLabel(stage.localizedLabel)
    }
}

struct BoardColumn: Identifiable {
    let id: String
    let cards: [WorkspaceRecord]
    var title: String { Stage(rawValue: id)?.localizedLabel ?? L10n.text(id) }

    init(_ label: String, cards: [WorkspaceRecord]) {
        id = label
        self.cards = cards.sorted { $0.boardOrder < $1.boardOrder }
    }

    func move(_ row: WorkspaceRecord, before anchor: RecordID?, isProject: Bool) throws -> Draft? {
        let others = cards.filter { $0.id != row.id }
        let offset = anchor.flatMap { id in others.firstIndex { $0.id == id } } ?? others.count
        if anchor == row.id || cards.firstIndex(where: { $0.id == row.id }) == offset { return nil }
        var draft: Draft
        if isProject, let stage = ProjectStage(rawValue: id) {
            draft = row.changingProjectStage(to: stage)
        } else if !isProject, let stage = Stage(rawValue: id) {
            draft = row.changingStage(to: stage)
        } else { throw WorkspaceError.unavailable }
        let left = offset > 0 ? others[offset - 1] : nil
        let right = offset < others.count ? others[offset] : nil
        draft.values["boardOrder"] = try BoardOrder.between(left, right)
        return draft
    }
}

private struct CardDrag: Codable, Transferable {
    let board: UUID
    let id: RecordID
    let revision: Int

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "local.recall.kanban-card"))
            .visibility(.ownProcess)
    }
}

struct KanbanView: View {
    let model: Workbench
    let project: WorkspaceRecord?
    let tasks: [WorkspaceRecord]
    let metrics: Metrics
    @State private var boardID = UUID()
    @State private var target: String?

    private var projects: Bool { project == nil }

    private var visible: [WorkspaceRecord] {
        if projects { return model.projects }
        if !model.route.todayOnly { return tasks }
        let today = LocalDay.key()
        return tasks.filter { $0.scheduled(on: today) }
    }

    var columns: [BoardColumn] {
        let rows = visible
        return projects
            ? ProjectStage.allCases.map { state in
                BoardColumn(state.rawValue, cards: rows.filter { $0.projectStage == state })
            }
            : Stage.allCases.map { state in
                BoardColumn(state.rawValue, cards: rows.filter { $0.stage == state })
            }
    }

    var body: some View {
        let columns = self.columns
        let rows = columns.flatMap(\.cards)
        VStack(alignment: .leading, spacing: 12) {
            if let project {
                let completed = rows.count { $0.stage == .completed }
                let today = LocalDay.key()
                let overdue = rows.count { $0.dayGroup(on: today) == .overdue }
                HStack(spacing: ControlMetrics.fieldInset) {
                    Text(L10n.text("已完成 %@ / %@", "\(completed)", "\(rows.count)")).font(ContentFont.heading)
                        .monospacedDigit().fixedSize()
                    if !rows.isEmpty {
                        RecallProgress(value: Double(completed), total: Double(rows.count))
                            .tint(Palette.focus).controlSize(.small)
                            .frame(maxWidth: metrics.dailyProgressWidth)
                            .accessibilityLabel(L10n.text("任务完成进度"))
                    }
                    if overdue > 0 {
                        Text(L10n.text("%@ 项逾期", "\(overdue)")).font(ContentFont.caption)
                            .foregroundStyle(Palette.warning).fixedSize()
                    }
                    Spacer(minLength: 0)
                    RecallSegmentedControl(title: L10n.text("任务视图"), selection: Binding(
                        get: { model.route.showsGantt }, set: { model.route.showsGantt = $0 }
                    ), options: [(false, L10n.text("看板")), (true, L10n.text("甘特图"))]).fixedSize()
                    RecallSegmentedControl(title: L10n.text("日期范围"), selection: Binding(
                        get: { model.route.todayOnly }, set: { model.route.todayOnly = $0 }
                    ), options: [(false, L10n.text("全部")), (true, L10n.text("今天"))]).fixedSize()
                }
                if let label = project.projectReportLabel, let time = Double(project.value("reportedAt")) {
                    RecallButton {
                        model.route.scroll = nil
                        model.route.tab = .activity
                    } label: {
                        RecallLabel(label + " · " + Date(timeIntervalSince1970: time).formatted(date: .abbreviated, time: .shortened),
                                    symbol: "History").lineLimit(1)
                    }.buttonStyle(FlatButton(.compact)).font(ContentFont.caption).recallHelp(L10n.text("查看项目动态"))
                }
            }
            if project != nil && model.route.showsGantt {
                if rows.isEmpty {
                    EmptyState("chart.bar.xaxis", model.route.todayOnly ? L10n.text("今天没有安排任务") : L10n.text("还没有任务")) {
                        AddAction(title: L10n.text("添加任务")) { model.create(.tasks) }
                    }
                } else {
                    let now = Date()
                    RecallGantt(items: ganttItems(rows, today: LocalDay.key(now)), now: now)
                }
            } else {
                board(columns, rows: rows)
            }
            if let project { ProjectCapture(model: model, project: project) }
        }.padding(.horizontal, metrics.inset).padding(.vertical, ControlMetrics.contentTop)
    }

    func ganttItems(_ rows: [WorkspaceRecord], today: String) -> [GanttItem] {
        rows.sorted { left, right in
            if left.day.isEmpty != right.day.isEmpty { return !left.day.isEmpty }
            if left.taskStartDay != right.taskStartDay { return left.taskStartDay < right.taskStartDay }
            return left.day < right.day
        }.map { row in
            let tint = switch row.stage {
            case .waiting: Palette.muted
            case .active: Palette.gold
            case .review: Palette.focus
            case .completed: Palette.tones[2]
            }
            let dates = LocalDay.date(row.day).map { end in
                (LocalDay.date(row.taskStartDay) ?? end)...end
            }
            return GanttItem(id: row.id.key, title: row.title, status: row.stage.localizedLabel, tint: tint,
                             dates: dates, percent: row.taskProgress, overdue: row.dayGroup(on: today) == .overdue) {
                model.edit(row)
            }
        }
    }

    private func board(_ columns: [BoardColumn], rows: [WorkspaceRecord]) -> some View {
        let grouped = Dictionary(grouping: tasks, by: \.projectID)
        return GeometryReader { geometry in
            let spacing = metrics.boardGap
            let width = metrics.boardColumnWidth(available: geometry.size.width, columns: columns.count)
            ScrollView([.horizontal, .vertical]) {
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(columns) { column in
                        VStack(alignment: .leading, spacing: 8) {
                            header(column)
                            ForEach(column.cards) { row in
                                card(row, tasks: grouped[row.id.key] ?? [], columns: columns)
                                    .draggable(CardDrag(board: boardID, id: row.id, revision: row.revision))
                                    .overlay(alignment: .top) {
                                        if target == row.id.key.uuidString {
                                            Palette.focus.frame(height: 2).offset(y: -4)
                                        }
                                    }
                                    .dropDestination(for: CardDrag.self) { items, _ in
                                        drop(items, rows: rows, column: column, before: row.id)
                                    } isTargeted: { updateTarget(row.id.key.uuidString, $0) }
                            }
                            ZStack(alignment: .top) {
                                if column.cards.isEmpty {
                                    Text(L10n.text("拖到这里")).foregroundStyle(Palette.muted).font(ContentFont.caption)
                                        .frame(maxWidth: .infinity).frame(height: 56)
                                        .overlay(RoundedRectangle(cornerRadius: 8)
                                            .strokeBorder(Palette.outline, style: StrokeStyle(dash: [4, 4])))
                                }
                                if target == column.id { Palette.focus.frame(height: 2) }
                            }
                            .frame(maxWidth: .infinity, minHeight: 56, maxHeight: .infinity, alignment: .top)
                            .contentShape(Rectangle())
                        }
                        .padding(ControlMetrics.chipInset)
                        .frame(width: width, alignment: .top)
                        .frame(minHeight: geometry.size.height, alignment: .top)
                        .contentShape(Rectangle())
                        .dropDestination(for: CardDrag.self) { items, _ in
                            drop(items, rows: rows, column: column, before: nil)
                        } isTargeted: { updateTarget(column.id, $0) }
                        .background(Palette.section, in: RoundedRectangle(cornerRadius: ControlMetrics.boardRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: ControlMetrics.boardRadius)
                                .strokeBorder(target == column.id ? Palette.focus : .clear)
                                .allowsHitTesting(false)
                                .recallAnimation(Motion.hover, value: target == column.id)
                        }
                    }
                }
            }
        }
    }

    private func updateTarget(_ key: String, _ active: Bool) {
        if active { target = key }
        else if target == key { target = nil }
    }

    private func drop(_ items: [CardDrag], rows: [WorkspaceRecord], column: BoardColumn, before: RecordID?) -> Bool {
        target = nil
        guard !model.busy, let item = items.first, item.board == boardID,
              let row = rows.first(where: { $0.id == item.id }) else { return false }
        do {
            guard item.revision == row.revision else { throw WorkspaceError.conflict }
            if let draft = try column.move(row, before: before, isProject: projects) {
                model.commit(draft, previousStage: row.stage)
            }
            return true
        } catch {
            model.error = error.localizedDescription
            return false
        }
    }

    private func header(_ column: BoardColumn) -> some View {
        HStack(spacing: 6) {
            if projects, let state = ProjectStage(rawValue: column.id) { ProjectStageMark(stage: state) }
            else if let stage = Stage(rawValue: column.id) { StageMark(stage: stage) }
            Text(column.title).font(ContentFont.heading).accessibilityAddTraits(.isHeader)
            Text("\(column.cards.count)").font(ContentFont.caption).monospacedDigit().foregroundStyle(Palette.muted)
            Spacer(minLength: 0)
            if column.id != Stage.completed.rawValue {
                IconButton("Plus", L10n.text("添加到%@", column.title), size: 14, box: .compact) {
                    guard let feature = model.workspace.feature(projects ? .projects : .tasks) else { return }
                    var draft = feature.draft(project: project?.id.key)
                    if projects {
                        draft.values["projectStage"] = column.id
                        draft.values["active"] = column.id == ProjectStage.active.rawValue ? "1" : "0"
                    } else { draft.values["stage"] = column.id }
                    model.sheet = .edit(draft)
                }
            }
        }.frame(height: ControlMetrics.toolbarHeight).padding(.horizontal, ControlMetrics.chipInset)
    }

    private func card(_ row: WorkspaceRecord, tasks: [WorkspaceRecord], columns: [BoardColumn]) -> some View {
        let done = tasks.filter { $0.stage == .completed }.count
        let manual = row.value("next")
        let needsNext = manual.isEmpty || tasks.contains { $0.title == manual && $0.stage == .completed }
        let next = needsNext ? tasks.first(where: { $0.stage != .completed })?.title : manual
        return VStack(alignment: .leading, spacing: 6) {
            RecallButton {
                if projects { model.showProject(row, tab: .kanban) }
                else { model.open(row) }
            } label: {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .top, spacing: 6) {
                        if projects { Glyph.mark(row.glyph) }
                        Text(row.title).font(ContentFont.body.weight(.medium))
                            .foregroundStyle(!projects && row.stage == .completed ? Palette.muted : Palette.ink)
                            .strikethrough(!projects && row.stage == .completed)
                            .multilineTextAlignment(.leading).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                    if projects {
                        if let next, row.projectStage != .completed {
                            Text(L10n.text("下一步　") + next).foregroundStyle(Palette.secondary)
                                .multilineTextAlignment(.leading).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        }
                        if let last = row.values["last"], !last.isEmpty {
                            Text(verbatim: last).lineLimit(2).foregroundStyle(Palette.secondary)
                                .multilineTextAlignment(.leading)
                        }
                        if !tasks.isEmpty {
                            RecallProgress(value: Double(done), total: Double(tasks.count)).tint(Palette.focus).controlSize(.small)
                        }
                    } else if row.stage == .active || row.stage == .review, let percent = row.taskProgress {
                        HStack(spacing: ControlMetrics.labelSpacing) {
                            RecallProgress(value: Double(percent), total: 100)
                                .controlSize(.small).tint(row.stage == .active ? Palette.gold : Palette.focus)
                                .accessibilityLabel(L10n.text("任务进度"))
                            Text("\(percent)%").font(ContentFont.caption).monospacedDigit()
                                .foregroundStyle(Palette.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(FlatButton(.fitted)).recallHelp(row.title)
            HStack(spacing: 4) {
                if projects { Text(L10n.text("待办 %@ / %@", "\(done)", "\(tasks.count)")).monospacedDigit() }
                else if let actor = row.values["completedBy"] { Text(actor + L10n.text(" 完成")) }
                else if let actor = row.values["reportedBy"], row.values["reportedRevision"] == String(row.revision) {
                    Text(verbatim: actor + L10n.text(" 更新"))
                }
                else {
                    let overdue = row.dayGroup(on: LocalDay.key()) == .overdue
                    let date = dayLabel(row.day, compact: true)
                    Glyph(overdue ? "exclamationmark.circle" : "CalendarDays", 13)
                        .foregroundStyle(overdue ? Palette.warning : Palette.nav)
                    Text(overdue ? L10n.text("逾期 ") + date : date).monospacedDigit()
                        .foregroundStyle(overdue ? Palette.warning : Palette.nav)
                        .recallHelp(row.day.isEmpty ? date : row.day)
                }
                Spacer(minLength: 0)
                if projects, let label = row.projectReportLabel { Text(verbatim: label).lineLimit(1).recallHelp(label) }
                RecallIconMenu(title: L10n.text("卡片操作")) {
                    ForEach(columns) { column in
                        RecallButton(L10n.text("移到%@", column.title)) {
                            do {
                                if let edit = try column.move(row, before: nil, isProject: projects) {
                                    model.commit(edit, previousStage: row.stage)
                                }
                            } catch { model.error = error.localizedDescription }
                        }.disabled(column.cards.contains { $0.id == row.id })
                    }
                    Divider()
                    RecallButton(L10n.text("编辑")) { model.edit(row) }
                    if !projects { TaskHandoffButton(model: model, row: row, inMenu: true) }
                    MoveToTrashButton(model: model, row: row)
                }
            }.foregroundStyle(Palette.nav).lineLimit(1)
        }
        .font(ContentFont.caption).padding(ControlMetrics.boardCardInset)
        .background(Palette.input, in: RoundedRectangle(cornerRadius: ControlMetrics.boardCardRadius))
        .overlay(RoundedRectangle(cornerRadius: ControlMetrics.boardCardRadius)
            .strokeBorder(Palette.divider).allowsHitTesting(false))
        .contentShape(Rectangle())
    }
}
