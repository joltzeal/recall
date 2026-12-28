import SwiftUI
import RecallContracts

struct DashboardSchedule: View {
    let model: Workbench
    let data: DashboardData
    let width: CGFloat

    enum Filter: String, CaseIterable {
        case all = "全部", open = "未完成", done = "已完成"

        func includes(_ task: WorkspaceRecord) -> Bool {
            self == .all || (task.stage == .completed) == (self == .done)
        }
    }

    @State private var filter = Filter.all

    var body: some View {
        let selection = model.route.dashboardDay ?? .now
        if width >= DashboardGrid.splitScheduleWidth {
            HStack(spacing: 0) {
                calendarPane(selection).frame(width: min(360, width * 0.43))
                Palette.outline.frame(width: 1)
                agenda(selection)
            }
        } else {
            VStack(spacing: 0) {
                calendarPane(selection).frame(height: 292)
                Palette.outline.frame(height: 1)
                agenda(selection)
            }
        }
    }

    private func calendarPane(_ date: Date) -> some View {
        RecallCalendar(title: L10n.text("日程"), selection: Binding(
            get: { date },
            set: { day in
                model.route.dashboardDay = LocalDay.key(day) == data.today ? nil : day
                filter = .all
            }
        ), showsLunarDates: true, onMonthChange: { model.route.dashboardDay = $0 }) { day in
            let key = LocalDay.key(day)
            let count = data.byDay[key]?.count ?? 0
            return (count > 0, L10n.text("%@ · %@ 项日程", "\(key)", "\(count)"))
        }
        .padding(.horizontal, width < DashboardTheme.scheduleCompactWidth ? ControlMetrics.inset : ControlMetrics.popoverInset)
        .padding(.vertical, ControlMetrics.popoverInset)
    }

    private func agenda(_ date: Date) -> some View {
        let key = LocalDay.key(date)
        let tasks = data.byDay[key] ?? []
        let matches = tasks.filter(filter.includes)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Glyph.mark("CalendarDays")
                VStack(alignment: .leading, spacing: 3) {
                    Text(date, format: .dateTime.month().day().weekday()).font(ContentFont.heading).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(L10n.text("%@ 项日程", "\(tasks.count)")).font(ContentFont.small).foregroundStyle(Palette.muted)
                        if key != data.today {
                            RecallButton(L10n.text("今天")) {
                                model.route.dashboardDay = nil
                                filter = .all
                            }.buttonStyle(FlatButton(.fitted)).font(ContentFont.small).foregroundStyle(Palette.focus)
                        }
                    }
                }
                Spacer(minLength: 0)
                RecallSelect(title: L10n.text("日程状态"), selection: $filter,
                             options: Filter.allCases.map { ($0, $0.localizedLabel) }, compact: true).fixedSize()
                RecallButton {
                    filter = .all
                    model.create(.tasks, day: key)
                } label: {
                    if width < DashboardTheme.scheduleCompactWidth {
                        Glyph("Plus", 13)
                    } else {
                        RecallLabel(L10n.text("新增"), symbol: "Plus", size: 13)
                    }
                }.buttonStyle(PrimaryButton()).fixedSize()
                    .accessibilityLabel(L10n.text("新增待办")).recallHelp(L10n.text("添加 %@ 的待办", "\(key)"))
            }
            if matches.isEmpty {
                EmptyState("CalendarDays", tasks.isEmpty ? L10n.text("当天暂无日程") : L10n.text("没有符合筛选的日程")) {
                    if !tasks.isEmpty {
                        RecallButton(L10n.text("查看全部")) { filter = .all }.buttonStyle(FlatButton(.compact))
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(matches) { task in event(task) }
                    }
                }
                .dashboardScrollEdge().id(key + filter.rawValue)
            }
        }.padding(DashboardTheme.inset).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func event(_ task: WorkspaceRecord) -> some View {
        let tone = task.stage.dashboardColor
        return RecallButton { model.open(task) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(task.title).font(ContentFont.heading).strikethrough(task.stage == .completed)
                HStack(spacing: 7) {
                    Text(task.stage.localizedLabel).font(ContentFont.badge).foregroundStyle(tone)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(tone.opacity(0.13), in: RoundedRectangle(cornerRadius: 4)).fixedSize()
                    if let id = task.projectID, let title = data.projectNames[id] {
                        Glyph("Box", 11)
                        Text(title)
                    } else {
                        Text(L10n.text("未归类"))
                    }
                }.font(ContentFont.small).foregroundStyle(Palette.muted)
            }.lineLimit(1)
                .multilineTextAlignment(.leading)
                .padding(.leading, ControlMetrics.height + ControlMetrics.inset)
                .padding(.trailing, ControlMetrics.inset)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        }
        .buttonStyle(FlatButton(.row))
        .recallHelp(task.title)
        .overlay(alignment: .leading) {
            TaskStageButton(model: model, task: task).padding(.leading, ControlMetrics.labelSpacing)
        }
        .overlay {
            RoundedRectangle(cornerRadius: ControlMetrics.rowRadius, style: .continuous)
                .strokeBorder(Palette.outline).allowsHitTesting(false)
        }
    }
}
