import SwiftUI
import RecallContracts

extension PageContent {
    func agendaList(_ items: [WorkspaceRecord], overdue: Bool = false) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { task in
                AgendaTask(model: model, task: task, metrics: metrics, overdue: overdue)
                    .id(task.id)
            }
        }
        .padding(.horizontal, metrics.rowMargin)
    }
}

struct AgendaTask: View {
    let model: Workbench
    let task: WorkspaceRecord
    let metrics: Metrics
    let overdue: Bool
    var inProject = false
    @State private var scheduling: WorkspaceRecord?

    var body: some View {
        let done = task.stage == .completed
        let inset = ControlMetrics.inset
        RecordLine(model: model, row: task, inset: inset, height: metrics.row) { actions in
            ZStack(alignment: .leading) {
                RecallButton {
                    model.route.scroll = task.id
                    model.open(task)
                } label: {
                    HStack(spacing: ControlMetrics.fieldInset) {
                        Color.clear.frame(width: 16)
                        Text(task.title).strikethrough(done).foregroundStyle(done ? Palette.muted : Palette.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if task.stage == .active || task.stage == .review {
                            Text(task.stage.localizedLabel + (task.taskProgress.map { " \($0)%" } ?? ""))
                                .foregroundStyle(task.stage == .active ? Palette.gold : Palette.focus)
                                .font(ContentFont.small).monospacedDigit().fixedSize()
                        }
                        if !inProject, let project = model.projects.first(where: { $0.id.key == task.projectID }) {
                            HStack(spacing: ControlMetrics.labelSpacing) {
                                Glyph.mark(project.glyph, 13)
                                Text(project.title).font(ContentFont.caption).foregroundStyle(Palette.muted)
                            }.frame(maxWidth: metrics.agendaProjectWidth, alignment: .trailing)
                                .recallHelp(project.title)
                        }
                        if (inProject || overdue) && !task.day.isEmpty {
                            let start = task.taskStartDay
                            let range = inProject && start != task.day
                            let end = dayLabel(task.day, compact: true)
                            Text(range ? dayLabel(start, compact: true) + " – " + end : end)
                                .font(ContentFont.caption).monospacedDigit()
                                .foregroundStyle(overdue ? Palette.warning : Palette.muted).fixedSize()
                                .recallHelp(range ? start + " – " + task.day : task.day)
                        }
                    }
                    .lineLimit(1).frame(height: metrics.row)
                    .padding(.leading, inset)
                    .padding(.trailing, inset + actions + (done ? 0 : ControlMetrics.height))
                }
                .buttonStyle(FlatButton(.row)).recallHelp(task.title)
                TaskStageButton(model: model, task: task).padding(.leading, inset - 6)
            }
            .overlay(alignment: .trailing) {
                if !done {
                    IconButton("CalendarDays", task.day.isEmpty ? L10n.text("安排日期") : L10n.text("调整计划日期"), size: 14, box: .inline) {
                        scheduling = task
                    }
                    .disabled(model.busy)
                    .recallDropdown(item: $scheduling) { snapshot in schedule(snapshot) }
                    .padding(.trailing, inset + actions)
                }
            }
        }
    }

    private func schedule(_ snapshot: WorkspaceRecord) -> some View {
        let start = LocalDay.date(snapshot.value("startDay"))
        return VStack(spacing: ControlMetrics.fieldInset) {
            if let start {
                Text(L10n.text("开始于 ") + LocalDay.key(start)).font(ContentFont.caption).foregroundStyle(Palette.muted)
            }
            RecallCalendar(title: L10n.text("计划日期"), selection: Binding(
                get: { LocalDay.date(snapshot.day) ?? DateInput.calendar.startOfDay(for: .now) },
                set: { move(snapshot, to: LocalDay.key($0)) }
            ), bounds: start.map(RecallCalendar.Bounds.from) ?? .all)
            HStack {
                if !snapshot.day.isEmpty {
                    RecallButton(L10n.text("清除日期")) { move(snapshot, to: "") }
                }
                Spacer()
                RecallButton(L10n.text("今天")) { move(snapshot, to: LocalDay.key()) }
                    .disabled(snapshot.value("startDay") > LocalDay.key())
            }
        }
        .padding(ControlMetrics.popoverInset).frame(width: ControlMetrics.popoverWidth)
    }

    private func move(_ snapshot: WorkspaceRecord, to day: String) {
        scheduling = nil
        guard day != snapshot.day else { return }
        model.commit(snapshot.rescheduled(to: day))
    }
}

extension WorkspaceRecord {
    func rescheduled(to day: String) -> Draft {
        var draft = Draft(editing: self)
        draft.values["day"] = day
        if day.isEmpty { draft.values["startDay"] = nil }
        return draft
    }
}
