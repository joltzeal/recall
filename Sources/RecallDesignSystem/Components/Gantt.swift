import SwiftUI

struct GanttItem: Identifiable {
    let id: UUID
    let title: String
    let status: String
    let tint: ThemeColor
    let dates: ClosedRange<Date>?
    let percent: Int?
    var overdue = false
    let open: () -> Void

    func schedule(full: Bool) -> String {
        guard let dates else { return L10n.text("未安排") }
        let calendar = DateInput.calendar
        let acrossYears = !calendar.isDate(dates.lowerBound, equalTo: dates.upperBound, toGranularity: .year)
        func label(_ date: Date) -> String {
            let value = DateInput.label(date, components: .date)
            return full || acrossYears ? value : String(value.suffix(5))
        }
        let first = label(dates.lowerBound)
        return dates.lowerBound == dates.upperBound ? first : first + " – " + label(dates.upperBound)
    }
}

/// The number of grid lines depends on the viewport, even for multi-year schedules.
struct GanttScale {
    let start: Date
    let days: Int
    let ticks: [Int]
    let today: Int?
    let daily: Bool

    init(ranges: [ClosedRange<Date>], width: CGFloat, now: Date) {
        let calendar = DateInput.calendar
        let first = calendar.startOfDay(for: ranges.map(\.lowerBound).min() ?? now)
        let last = calendar.startOfDay(for: ranges.map(\.upperBound).max() ?? now)
        let span = (calendar.dateComponents([.day], from: first, to: last).day ?? 0) + 1
        days = max(7, span)
        start = calendar.date(byAdding: .day, value: -(days - span) / 2, to: first) ?? first
        let offset = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: now)).day ?? 0
        today = (0..<days).contains(offset) ? offset : nil
        daily = width >= CGFloat(days) * ControlMetrics.ganttDayWidth
        let count = daily ? days : max(1, Int(width / ControlMetrics.ganttTickWidth))
        let step = (days + count - 1) / count
        ticks = Array(stride(from: 0, through: days - step, by: step))
    }

    func date(at offset: Int) -> Date {
        DateInput.calendar.date(byAdding: .day, value: offset, to: start) ?? start
    }

    var caption: String {
        let first = DateInput.label(start, components: .date)
        let last = DateInput.label(date(at: days - 1), components: .date)
        if first.prefix(7) == last.prefix(7) { return String(first.prefix(7)) }
        return first + " – " + last
    }

    func bar(for range: ClosedRange<Date>, width: CGFloat) -> CGRect {
        let calendar = DateInput.calendar
        let first = calendar.dateComponents([.day], from: start, to: range.lowerBound).day ?? 0
        let last = calendar.dateComponents([.day], from: start, to: range.upperBound).day ?? first
        let unit = width / CGFloat(days)
        let length = min(width, max(ControlMetrics.ganttMinimumBar, CGFloat(last - first + 1) * unit))
        let center = CGFloat(first + last + 1) * unit / 2
        let x = min(width - length, max(0, center - length / 2))
        return CGRect(x: x, y: 0, width: length, height: ControlMetrics.ganttBarHeight)
    }
}

struct RecallGantt: View {
    let items: [GanttItem]
    let now: Date

    var body: some View {
        GeometryReader { geometry in
            let labelWidth = min(ControlMetrics.ganttLabelWidth, geometry.size.width * 0.42)
            let width = max(0, geometry.size.width - labelWidth)
            let scale = GanttScale(ranges: items.compactMap(\.dates), width: width, now: now)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text("任务与进度")).font(ContentFont.heading)
                        Text(scale.caption).font(ContentFont.small).foregroundStyle(Palette.muted)
                            .lineLimit(1).monospacedDigit()
                    }
                    .padding(.leading, ControlMetrics.inset)
                    .frame(width: labelWidth, alignment: .leading)
                    axis(scale, width: width)
                }
                .frame(height: ControlMetrics.tabBar)
                .background(Palette.section)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            row(item, scale: scale, labelWidth: labelWidth, width: width)
                        }
                    }
                }
            }
            .background(Palette.canvas)
            .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
        }
    }

    private func axis(_ scale: GanttScale, width: CGFloat) -> some View {
        let unit = width / CGFloat(scale.days)
        return ZStack(alignment: .leading) {
            ForEach(scale.ticks, id: \.self) { tick in
                let date = scale.date(at: tick)
                let label = DateInput.label(date, components: .date)
                let weekday = [L10n.text("周日"), L10n.text("周一"), L10n.text("周二"), L10n.text("周三"), L10n.text("周四"), L10n.text("周五"), L10n.text("周六")]
                let heading = scale.daily ? weekday[DateInput.calendar.component(.weekday, from: date) - 1] : String(label.prefix(4))
                VStack(spacing: 2) {
                    Text(tick == scale.today ? L10n.text("今天") : heading).font(ContentFont.small)
                    Text(String(label.suffix(scale.daily ? 2 : 5))).font(ContentFont.caption)
                }
                .foregroundStyle(tick == scale.today ? Palette.focus : Palette.secondary)
                .monospacedDigit()
                .frame(width: scale.daily ? unit : ControlMetrics.ganttTickWidth)
                .offset(x: CGFloat(tick) * unit)
            }
        }.frame(width: width, alignment: .leading)
    }

    private func row(_ item: GanttItem, scale: GanttScale, labelWidth: CGFloat, width: CGFloat) -> some View {
        let percent = item.percent.map { "\($0)%" } ?? ""
        let detail = [item.title, item.status, percent, item.schedule(full: true), item.overdue ? L10n.text("已逾期") : ""]
            .filter { !$0.isEmpty }.joined(separator: "，")
        return RecallButton(action: item.open) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: ControlMetrics.dropdownGap) {
                    HStack(spacing: ControlMetrics.labelSpacing) {
                        Text(verbatim: item.title).font(ContentFont.heading)
                        Spacer(minLength: 0)
                        Text(percent).monospacedDigit().foregroundStyle(item.tint).fixedSize()
                    }
                    HStack(spacing: ControlMetrics.labelSpacing) {
                        Text(item.status).foregroundStyle(item.tint).fixedSize()
                        if item.overdue { Text(L10n.text("逾期")).foregroundStyle(Palette.warning).fixedSize() }
                        Text(item.schedule(full: false)).foregroundStyle(Palette.muted)
                    }.font(ContentFont.small)
                }
                .lineLimit(1).padding(.horizontal, ControlMetrics.inset)
                .frame(width: labelWidth, alignment: .leading)
                track(item, scale: scale, width: width)
            }
            .frame(height: ControlMetrics.ganttRowHeight)
            .overlay(alignment: .top) { Palette.divider.frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(FlatButton(.fitted))
        .accessibilityLabel(detail).recallHelp(detail)
    }

    private func track(_ item: GanttItem, scale: GanttScale, width: CGFloat) -> some View {
        let unit = width / CGFloat(scale.days)
        return ZStack(alignment: .leading) {
            ForEach(scale.ticks, id: \.self) { tick in
                Palette.divider.frame(width: 1).offset(x: CGFloat(tick) * unit)
            }
            if let today = scale.today {
                Palette.focus.opacity(0.1).frame(width: unit).offset(x: CGFloat(today) * unit)
                Palette.focus.opacity(0.6).frame(width: 1).offset(x: (CGFloat(today) + 0.5) * unit)
            }
            if let dates = item.dates {
                let bar = scale.bar(for: dates, width: width)
                let shape = RoundedRectangle(cornerRadius: ControlMetrics.radius, style: .continuous)
                item.tint.opacity(0.2)
                    .frame(width: bar.width, height: bar.height)
                    .overlay(alignment: .leading) {
                        if let percent = item.percent {
                            item.tint.frame(width: bar.width * CGFloat(percent) / 100)
                        }
                    }
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(item.tint.opacity(0.8)))
                    .offset(x: bar.minX)
            } else {
                Text(L10n.text("点击安排日期")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    .padding(.leading, ControlMetrics.contentTop)
            }
        }.frame(width: width, height: ControlMetrics.ganttRowHeight, alignment: .leading)
    }
}
