import SwiftUI

struct ScheduleMonth {
    private let calendar = Calendar(identifier: .gregorian)
    let selection: Date
    let year, month: Int
    let days: [Date]

    init(_ selection: Date) {
        self.selection = selection
        let calendar = self.calendar
        year = calendar.component(.year, from: selection)
        month = calendar.component(.month, from: selection)
        let first = calendar.dateInterval(of: .month, for: selection)?.start ?? selection
        let offset = calendar.component(.weekday, from: first) - 1
        let count = calendar.range(of: .day, in: .month, for: first)?.count ?? 31
        let weeks = (offset + count + 6) / 7
        days = (0..<(weeks * 7)).compactMap { calendar.date(byAdding: .day, value: $0 - offset, to: first) }
    }

    func shifted(months: Int) -> Date? {
        guard let date = calendar.date(byAdding: .month, value: months, to: selection),
              calendar.component(.era, from: date) == 1,
              (1...9999).contains(calendar.component(.year, from: date)) else { return nil }
        return date
    }
}

enum DateInput {
    static let calendar = Calendar(identifier: .gregorian)

    static func day(_ date: Date, keepingTimeOf original: Date) -> Date {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: original)
        let result = calendar.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0,
                                   second: parts.second ?? 0, of: date, matchingPolicy: .nextTimePreservingSmallerComponents)
        guard let result, calendar.isDate(result, inSameDayAs: date) else { return calendar.startOfDay(for: date) }
        return result
    }

    static func time(_ date: Date, hour: Int, minute: Int) -> Date? {
        guard let result = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date,
                                         matchingPolicy: .strict),
              calendar.isDate(result, inSameDayAs: date) else { return nil }
        return result
    }

    static func label(_ date: Date, components: DatePickerComponents) -> String {
        var parts: [String] = []
        if components.contains(.date) {
            parts.append(String(format: "%04d-%02d-%02d", calendar.component(.year, from: date),
                                calendar.component(.month, from: date), calendar.component(.day, from: date)))
        }
        if components.contains(.hourAndMinute) {
            parts.append(String(format: "%02d:%02d", calendar.component(.hour, from: date),
                                calendar.component(.minute, from: date)))
        }
        return parts.joined(separator: "  ")
    }
}

struct RecallDateButton: View {
    let title: String
    let value: String
    @Binding var presented: Bool
    var hasDay = true
    var compact = false

    var body: some View {
        DropdownTrigger(presented: $presented, compact: compact) {
            ViewThatFits(in: .horizontal) {
                RecallLabel(value, symbol: hasDay ? "CalendarDays" : "clock").fixedSize()
                Text(verbatim: value).lineLimit(1)
            }
        }
        .monospacedDigit()
        .accessibilityLabel(title).accessibilityValue(value)
    }
}

struct RecallDatePicker: View {
    let title: String
    @Binding var selection: Date
    var displayedComponents: DatePickerComponents = [.date, .hourAndMinute]
    var showsLabel = true
    @State private var presented = false

    var body: some View {
        let hasDay = displayedComponents.contains(.date)
        let hasTime = displayedComponents.contains(.hourAndMinute)
        let value = DateInput.label(selection, components: displayedComponents)
        HStack(spacing: 8) {
            if showsLabel {
                Text(verbatim: title).foregroundStyle(Palette.secondary)
                Spacer(minLength: 0)
            }
            RecallDateButton(title: title, value: value, presented: $presented, hasDay: hasDay)
                .fixedSize()
                .recallDropdown(isPresented: $presented) {
                    DateOptions(title: title, selection: $selection, presented: $presented,
                                hasDay: hasDay, hasTime: hasTime)
                }
        }
    }
}

private struct DateOptions: View {
    let title: String
    @Binding var selection: Date
    @Binding var presented: Bool
    let hasDay: Bool
    let hasTime: Bool

    var body: some View {
        VStack(spacing: 10) {
            if hasDay {
                RecallCalendar(title: title, selection: Binding(
                    get: { selection },
                    set: {
                        selection = $0
                        if !hasTime { presented = false }
                    }
                ))
            }
            if hasTime {
                if hasDay { Divider() }
                TimeColumns(selection: $selection)
            }
            Divider()
            HStack {
                RecallButton(hasDay ? L10n.text("今天") : L10n.text("现在")) {
                    if hasDay {
                        selection = DateInput.day(.now, keepingTimeOf: selection)
                    } else {
                        selection = DateInput.day(selection, keepingTimeOf: .now)
                    }
                    if !hasDay || !hasTime { presented = false }
                }
                Spacer()
                RecallButton(L10n.text("完成")) { presented = false }.buttonStyle(Pill())
            }
        }
        .padding(ControlMetrics.popoverInset)
        .frame(width: hasDay ? ControlMetrics.popoverWidth : 200)
    }
}

private struct TimeColumns: View {
    @Binding var selection: Date
    private let calendar = DateInput.calendar

    var body: some View {
        HStack(spacing: 8) {
            column(.hour, title: L10n.text("时"), count: 24)
            Text(":").font(ContentFont.heading).foregroundStyle(Palette.muted)
            column(.minute, title: L10n.text("分"), count: 60)
        }
    }

    private func candidate(_ component: Calendar.Component, value: Int) -> Date? {
        DateInput.time(selection, hour: component == .hour ? value : calendar.component(.hour, from: selection),
                       minute: component == .minute ? value : calendar.component(.minute, from: selection))
    }

    private func column(_ component: Calendar.Component, title: String, count: Int) -> some View {
        let current = calendar.component(component, from: selection)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(0..<count, id: \.self) { value in
                        let next = candidate(component, value: value)
                        RecallButton {
                            if let next { selection = next }
                        } label: {
                            Text(String(format: "%02d", value) + " " + title)
                                .monospacedDigit().frame(maxWidth: .infinity, minHeight: ControlMetrics.compactHeight)
                                .foregroundStyle(current == value ? Palette.focus : Palette.secondary)
                        }
                        .buttonStyle(FlatButton(.fitted, selected: current == value))
                        .disabled(next == nil)
                    }
                }
            }
            .frame(height: ControlMetrics.compactHeight * 3 + 4)
            .onChange(of: current, initial: true) { proxy.scrollTo(current, anchor: .center) }
            .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                let value = current + (key.key == .upArrow ? -1 : 1)
                if (0..<count).contains(value), let next = candidate(component, value: value) { selection = next }
                return .handled
            }
        }
    }
}

struct LunarDate {
    private static let calendar = Calendar(identifier: .chinese)
    private static let months = [
        L10n.text("正月"), L10n.text("二月"), L10n.text("三月"), L10n.text("四月"), L10n.text("五月"), L10n.text("六月"), L10n.text("七月"), L10n.text("八月"), L10n.text("九月"), L10n.text("十月"), L10n.text("冬月"), L10n.text("腊月")
    ]
    private static let days = [
        L10n.text("初一"), L10n.text("初二"), L10n.text("初三"), L10n.text("初四"), L10n.text("初五"), L10n.text("初六"), L10n.text("初七"), L10n.text("初八"), L10n.text("初九"), L10n.text("初十"),
        L10n.text("十一"), L10n.text("十二"), L10n.text("十三"), L10n.text("十四"), L10n.text("十五"), L10n.text("十六"), L10n.text("十七"), L10n.text("十八"), L10n.text("十九"), L10n.text("二十"),
        L10n.text("廿一"), L10n.text("廿二"), L10n.text("廿三"), L10n.text("廿四"), L10n.text("廿五"), L10n.text("廿六"), L10n.text("廿七"), L10n.text("廿八"), L10n.text("廿九"), L10n.text("三十")
    ]

    let caption: String
    let label: String

    init?(_ date: Date) {
        let parts = Self.calendar.dateComponents([.month, .day], from: date)
        guard let month = parts.month, (1...Self.months.count).contains(month),
              let day = parts.day, (1...Self.days.count).contains(day) else { return nil }
        let monthName = (parts.isLeapMonth == true ? L10n.text("闰") : "") + Self.months[month - 1]
        let dayName = Self.days[day - 1]
        caption = day == 1 ? monthName : dayName
        label = L10n.text("农历") + monthName + (AppLanguage.current == .english ? ", " : "") + dayName
    }
}

struct RecallCalendar: View {
    enum Bounds {
        case all, through(Date), from(Date)

        func allows(_ day: Date) -> Bool {
            switch self {
            case .all: true
            case .through(let end): DateInput.calendar.compare(day, to: end, toGranularity: .day) != .orderedDescending
            case .from(let start): DateInput.calendar.compare(day, to: start, toGranularity: .day) != .orderedAscending
            }
        }
    }

    let title: String
    @Binding var selection: Date
    var bounds: Bounds = .all
    var showsLunarDates = false
    var onMonthChange: ((Date) -> Void)?
    var annotation: ((Date) -> (marked: Bool, label: String))?
    @State private var browsing: Date?
    private let calendar = DateInput.calendar

    var body: some View {
        let month = ScheduleMonth(browsing ?? selection)
        VStack(spacing: 6) {
            HStack(spacing: 2) {
                if onMonthChange == nil {
                    navigation(month, by: -12, symbol: "chevron.left.2", name: L10n.text("上一年"))
                }
                navigation(month, by: -1, symbol: "chevron.left", name: L10n.text("上个月"))
                if onMonthChange != nil {
                    Spacer(minLength: 0)
                    let years = max(1, month.year - 10)...min(9999, month.year + 10)
                    RecallSelect(title: L10n.text("年份"), selection: Binding(
                        get: { month.year },
                        set: { navigate(month.shifted(months: ($0 - month.year) * 12)) }
                    ), options: years.map { ($0, L10n.text("%@年", "\($0)")) }, compact: true).fixedSize()
                    RecallSelect(title: L10n.text("月份"), selection: Binding(
                        get: { month.month },
                        set: { navigate(month.shifted(months: $0 - month.month)) }
                    ), options: (1...12).map { ($0, L10n.text("%@月", "\($0)")) }, compact: true).fixedSize()
                    Spacer(minLength: 0)
                } else {
                    Text(verbatim: L10n.text("%@ 年 %@ 月", "\(month.year)", "\(month.month)"))
                        .font(ContentFont.heading).monospacedDigit().frame(maxWidth: .infinity)
                }
                navigation(month, by: 1, symbol: "chevron.right", name: L10n.text("下个月"))
                if onMonthChange == nil {
                    navigation(month, by: 12, symbol: "chevron.right.2", name: L10n.text("下一年"))
                }
            }
            Grid(horizontalSpacing: 3, verticalSpacing: 3) {
                GridRow {
                    ForEach([L10n.text("日"), L10n.text("一"), L10n.text("二"), L10n.text("三"), L10n.text("四"), L10n.text("五"), L10n.text("六")], id: \.self) { name in
                        Text(name).font(ContentFont.small).foregroundStyle(Palette.muted)
                            .frame(maxWidth: .infinity, minHeight: 20)
                    }
                }
                ForEach(0..<(month.days.count / 7), id: \.self) { week in
                    GridRow {
                        ForEach(0..<7, id: \.self) { index in
                            dayButton(month.days[week * 7 + index], month: month)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
        .onChange(of: selection) {
            if let browsing, !calendar.isDate(selection, equalTo: browsing, toGranularity: .month) {
                self.browsing = nil
            }
        }
    }

    private func navigate(_ date: Date?) {
        guard let date else { return }
        if let onMonthChange { onMonthChange(date) }
        else { browsing = date }
    }

    private func navigation(_ month: ScheduleMonth, by delta: Int, symbol: String, name: String) -> some View {
        let destination = month.shifted(months: delta)
        return IconButton(symbol, name, size: 12, box: .compact) { navigate(destination) }
            .disabled(destination == nil)
    }

    private func dayButton(_ day: Date, month: ScheduleMonth) -> some View {
        let selected = calendar.isDate(day, inSameDayAs: selection)
        let today = calendar.isDateInToday(day)
        let note = annotation?(day)
        let lunar = showsLunarDates ? LunarDate(day) : nil
        let dateLabel = note?.label ?? day.formatted(date: .complete, time: .omitted)
        let label = lunar.map { dateLabel + " · " + $0.label } ?? dateLabel
        let inMonth = calendar.component(.month, from: day) == month.month
        return RecallButton {
            browsing = nil
            selection = DateInput.day(day, keepingTimeOf: selection)
        } label: {
            VStack(spacing: 0) {
                Text(verbatim: String(calendar.component(.day, from: day)))
                    .monospacedDigit()
                    .foregroundStyle(selected ? Palette.focus : inMonth ? Palette.ink : Palette.dim)
                if let lunar {
                    Text(verbatim: lunar.caption)
                        .font(ContentFont.badge).lineLimit(1).minimumScaleFactor(0.75)
                        .foregroundStyle(selected ? Palette.focus : Palette.muted)
                        .opacity(inMonth || selected ? 1 : 0.65)
                }
            }
            .frame(maxWidth: .infinity, minHeight: ControlMetrics.height,
                   maxHeight: onMonthChange == nil ? nil : .infinity)
            .overlay(alignment: showsLunarDates ? .topTrailing : .bottom) {
                if note?.marked ?? today {
                    Circle().fill(Palette.focus).frame(width: 4, height: 4)
                        .padding(showsLunarDates ? [.top, .trailing] : .bottom, showsLunarDates ? 3 : 1)
                }
            }
            .overlay {
                if today && note != nil {
                    RoundedRectangle(cornerRadius: ControlMetrics.radius).strokeBorder(Palette.focus)
                }
            }
        }
        .buttonStyle(FlatButton(.fitted, selected: selected))
        .disabled(!bounds.allows(day) || calendar.component(.era, from: day) != 1 || calendar.component(.year, from: day) > 9999)
        .accessibilityLabel(label).recallHelp(label)
    }
}
