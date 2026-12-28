import SwiftUI
import RecallContracts

struct DailyAgenda {
    let date: Date
    let overdue, pending, completed: [WorkspaceRecord]

    init(tasks: [WorkspaceRecord], date: Date = .now) {
        self.date = date
        let key = LocalDay.key(date)
        let groups = Dictionary(grouping: tasks) { $0.dayGroup(on: key) }
        overdue = groups[.overdue] ?? []
        let scheduled = groups[.today] ?? []
        pending = scheduled.filter { $0.stage != .completed }
        completed = scheduled.filter { $0.stage == .completed }
    }

    var total: Int { pending.count + completed.count }
}

extension PageContent {
    var todayPage: some View {
        let agenda = DailyAgenda(tasks: tasks)
        let projects = preferences.showProjects ? rows.filter {
            $0.active && model.workspace[$0.id.feature]?.layout == .projects
        } : []
        return VStack(spacing: 0) {
            dailySummary(agenda)
            quickEntry
            if agenda.total == 0 && agenda.overdue.isEmpty && projects.isEmpty {
                if model.error == nil { empty } else { Spacer() }
            } else {
                recordScroll {
                    VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
                        if !agenda.overdue.isEmpty {
                            VStack(spacing: 0) {
                                heading(L10n.text("已逾期"), count: "\(agenda.overdue.count)") { EmptyView() }
                                    .foregroundStyle(Palette.warning)
                                agendaList(agenda.overdue, overdue: true)
                            }
                        }
                        todayTasks(agenda)
                        if !projects.isEmpty {
                            VStack(spacing: 0) {
                                heading(L10n.text("进行中项目"), count: "\(projects.count)") {
                                    IconButton("Plus", L10n.text("添加项目"), size: 15) { model.create(.projects) }
                                }
                                LazyVStack(spacing: 0) {
                                    ForEach(projects) { project in dailyProject(project) }
                                }
                            }
                        }
                    }
                    .padding(.vertical, ControlMetrics.sectionGap)
                }
            }
        }
    }

    private func dailySummary(_ agenda: DailyAgenda) -> some View {
        HStack(alignment: .center, spacing: ControlMetrics.fieldInset) {
            Text(agenda.date, format: .dateTime.month().day())
                .font(ContentFont.display).accessibilityAddTraits(.isHeader)
            Text(agenda.date, format: .dateTime.weekday(.wide))
                .font(ContentFont.body).foregroundStyle(Palette.muted)
            Spacer(minLength: 0)
            if agenda.total > 0 {
                Text(L10n.text("今日完成 %@ / %@", "\(agenda.completed.count)", "\(agenda.total)"))
                    .font(ContentFont.caption).monospacedDigit().foregroundStyle(Palette.secondary)
                RecallProgress(value: Double(agenda.completed.count), total: Double(agenda.total))
                    .frame(width: metrics.dailyProgressWidth)
                    .accessibilityLabel(L10n.text("今日完成进度"))
            }
        }
        .lineLimit(1)
        .padding(.horizontal, metrics.inset)
        .padding(.vertical, metrics.short ? ControlMetrics.contentTop : metrics.inset)
    }

    private func todayTasks(_ agenda: DailyAgenda) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(L10n.text("今日待办"), count: agenda.pending.isEmpty ? nil : L10n.text("%@ 项待处理", "\(agenda.pending.count)")) {
                if !agenda.completed.isEmpty {
                    RecallButton(preferences.showCompleted ? L10n.text("隐藏已完成") : L10n.text("显示已完成")) {
                        preferences.showCompleted.toggle()
                    }.buttonStyle(FlatButton(.compact))
                }
            }
            if agenda.total == 0 {
                AddAction(title: L10n.text("添加今日待办")) { model.create(.tasks) }
                    .padding(.leading, metrics.rowMargin).frame(height: metrics.row)
            } else if agenda.pending.isEmpty && !preferences.showCompleted {
                RecallLabel(L10n.text("今天安排的待办已全部完成"), symbol: "CircleCheck")
                    .foregroundStyle(Palette.muted).padding(.horizontal, metrics.inset).frame(height: metrics.row)
            } else {
                agendaList(preferences.showCompleted ? agenda.pending + agenda.completed : agenda.pending)
            }
        }
    }

    private func dailyProject(_ project: WorkspaceRecord) -> some View {
        let next = project.value("next")
        let last = project.value("last")
        let summary = next.isEmpty ? (last.isEmpty ? L10n.text("补充下一步") : L10n.text("上次进度 · ") + last) : L10n.text("下一步 · ") + next
        return RecordLine(model: model, row: project, inset: ControlMetrics.inset, height: metrics.noteRow) { actions in
            HStack(spacing: 0) {
                RecallButton { openRecord(project) } label: {
                    HStack(spacing: ControlMetrics.fieldInset) {
                        Glyph.mark(project.glyph, 16)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: ControlMetrics.labelSpacing) {
                                Text(project.title).font(ContentFont.heading)
                                if project.pinned { Glyph("pin.fill", 11).foregroundStyle(Palette.gold) }
                            }
                            Text(summary).font(ContentFont.caption).foregroundStyle(Palette.muted)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        timestamp(project)
                    }
                    .lineLimit(1).frame(height: metrics.noteRow)
                    .padding(.horizontal, ControlMetrics.inset)
                }.buttonStyle(FlatButton(.row)).recallHelp(project.title + "\n" + summary)
                IconButton("square.and.pencil", L10n.text("记录进度"), size: 14, box: .inline) {
                    model.sheet = .progress(project)
                }
            }
            .padding(.trailing, ControlMetrics.inset + actions)
        }
        .padding(.horizontal, metrics.rowMargin)
        .id(project.id)
    }
}
