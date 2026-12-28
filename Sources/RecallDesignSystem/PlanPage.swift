import SwiftUI
import RecallContracts

enum PlanFilter: Hashable {
    case all, week, overdue, unscheduled, day(String)

    static let shortcuts: [Self] = [.all, .week, .overdue, .unscheduled]

    var title: String {
        switch self {
        case .all: L10n.text("全部")
        case .week: L10n.text("未来 7 天")
        case .overdue: L10n.text("已逾期")
        case .unscheduled: L10n.text("未安排")
        case .day(let key): key
        }
    }

    var draftDay: String? {
        self == .unscheduled ? "" : selectedDay
    }

    var selectedDay: String? {
        if case .day(let key) = self { return key }
        return nil
    }
}

struct PlanAgenda {
    let today: String
    let tomorrow: String
    let byDay: [String: [WorkspaceRecord]]
    private let week: Range<String>

    init(tasks: [WorkspaceRecord], now: Date = .now) {
        let calendar = Calendar(identifier: .gregorian)
        today = LocalDay.key(now)
        tomorrow = LocalDay.key(calendar.date(byAdding: .day, value: 1, to: now) ?? now)
        week = today..<LocalDay.key(calendar.date(byAdding: .day, value: 7, to: now) ?? now)
        byDay = Dictionary(grouping: tasks, by: \.day)
    }

    func includes(_ day: String, in filter: PlanFilter) -> Bool {
        switch filter {
        case .all: true
        case .week: week.contains(day)
        case .overdue: !day.isEmpty && day < today
        case .unscheduled: day.isEmpty
        case .day(let key): day == key
        }
    }

    func count(_ filter: PlanFilter) -> Int {
        byDay.reduce(0) { $0 + (includes($1.key, in: filter) ? $1.value.count : 0) }
    }
}

extension PageContent {
    var planPage: some View {
        let agenda = PlanAgenda(tasks: rows)
        let filter = model.route.planFilter
        let days = preferences.planDays(agenda.byDay.keys).filter { agenda.includes($0, in: filter) }
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                if !metrics.splitPlan { planToolbar(agenda) }
                if days.isEmpty {
                    if model.error == nil { emptyPlan(filter) } else { Spacer() }
                } else {
                    recordScroll {
                        LazyVStack(spacing: ControlMetrics.sectionGap) {
                            ForEach(days, id: \.self) { day in
                                planSection(day, agenda: agenda)
                            }
                        }
                        .padding(.top, ControlMetrics.contentTop)
                        .padding(.bottom, ControlMetrics.sectionGap)
                    }
                    .id(filter)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if metrics.splitPlan {
                Palette.divider.frame(width: 1)
                ScrollView {
                    VStack(spacing: ControlMetrics.sectionGap) {
                        planCalendar(agenda)
                        Palette.divider.frame(height: 1)
                        VStack(spacing: 4) {
                            ForEach(PlanFilter.shortcuts, id: \.self) { item in
                                let count = agenda.count(item)
                                RecallButton { selectPlan(item) } label: {
                                    HStack {
                                        Text(item == .all ? L10n.text("全部待办") : item.title)
                                        Spacer()
                                        Text("\(count)").monospacedDigit()
                                            .foregroundStyle(item == .overdue && count > 0 ? Palette.warning : Palette.muted)
                                    }
                                    .padding(.horizontal, ControlMetrics.fieldInset)
                                    .frame(height: metrics.navRow)
                                }.buttonStyle(FlatButton(.fitted, selected: filter == item))
                            }
                        }
                    }
                    .padding(.horizontal, ControlMetrics.popoverInset)
                    .padding(.vertical, ControlMetrics.sectionGap)
                }
                .frame(width: metrics.planCalendarWidth)
            }
        }
    }

    private func planToolbar(_ agenda: PlanAgenda) -> some View {
        HStack(spacing: 4) {
            ForEach(PlanFilter.shortcuts, id: \.self) { item in
                RecallTab(title: item.title, selected: item == model.route.planFilter) { selectPlan(item) }
            }
            Spacer(minLength: 0)
            RecallDateButton(title: L10n.text("按日期查看计划"), value: model.route.planFilter.selectedDay ?? L10n.text("选日期"),
                             presented: $showPlanCalendar)
                .recallDropdown(isPresented: $showPlanCalendar) {
                    planCalendar(agenda).padding(ControlMetrics.popoverInset).frame(width: ControlMetrics.popoverWidth)
                }
        }
        .padding(.leading, metrics.inset - ControlMetrics.tabInset)
        .padding(.trailing, metrics.inset)
        .frame(height: ControlMetrics.tabBar)
    }

    private func planCalendar(_ agenda: PlanAgenda) -> some View {
        let key = model.route.planFilter.selectedDay ?? agenda.today
        let selection = LocalDay.date(key) ?? DateInput.calendar.startOfDay(for: .now)
        return RecallCalendar(title: L10n.text("按日期查看计划"), selection: Binding(
            get: { selection },
            set: { selectPlan(.day(LocalDay.key($0))) }
        ), annotation: { date in
            let key = LocalDay.key(date)
            let count = agenda.byDay[key]?.count ?? 0
            return (count > 0, L10n.text("%@ · %@ 项待办", "\(key)", "\(count)"))
        })
    }

    private func selectPlan(_ filter: PlanFilter) {
        showPlanCalendar = false
        model.route.scroll = nil
        model.route.planFilter = filter
    }

    private func planSection(_ key: String, agenda: PlanAgenda) -> some View {
        let items = agenda.byDay[key] ?? []
        let overdue = agenda.includes(key, in: .overdue)
        let today = key == agenda.today
        let tomorrow = key == agenda.tomorrow
        return VStack(spacing: 0) {
            HStack(spacing: ControlMetrics.inset) {
                if let date = LocalDay.date(key) {
                    if today || tomorrow {
                        Text(today ? L10n.text("今天") : L10n.text("明天")).foregroundStyle(today ? Palette.focus : Palette.ink)
                    }
                    if key.prefix(4) != agenda.today.prefix(4) {
                        Text(date, format: .dateTime.year().month().day())
                    } else {
                        Text(date, format: .dateTime.month().day())
                    }
                    Text(date, format: .dateTime.weekday(.wide)).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    if overdue {
                        Text(L10n.text("逾期")).font(ContentFont.caption).foregroundStyle(Palette.warning)
                    }
                } else {
                    RecallLabel(L10n.text("未安排"), symbol: "calendar.badge.clock")
                }
                Text(L10n.text("%@ 项", "\(items.count)")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                Spacer(minLength: 0)
                IconButton("Plus", L10n.text("添加待办 · ") + dayLabel(key), size: 15) { model.create(.tasks, day: key) }
            }
            .font(ContentFont.title).monospacedDigit().lineLimit(1)
            .frame(height: ControlMetrics.sectionHeight)
            .padding(.horizontal, metrics.inset)
            agendaList(items)
        }
    }

    @ViewBuilder private func emptyPlan(_ filter: PlanFilter) -> some View {
        if filter == .all {
            empty
        } else {
            let title = switch filter {
            case .overdue: L10n.text("没有逾期的待办")
            case .unscheduled: L10n.text("没有未安排的待办")
            default: filter.title + L10n.text(" 暂无待办")
            }
            EmptyState("CalendarDays", title, size: .page) {
                HStack(spacing: ControlMetrics.inset) {
                    RecallButton(L10n.text("查看全部")) { selectPlan(.all) }.buttonStyle(Pill())
                    if filter != .overdue {
                        RecallButton(L10n.text("添加待办")) { model.create(.tasks, day: filter.draftDay) }
                    }
                }
            }
        }
    }
}
