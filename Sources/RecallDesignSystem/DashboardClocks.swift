import SwiftUI

struct WorldClock {
    let name: String
    let time: String
    let offset: String
    let dateLabel: String
    let daytime: Bool
    let hourAngle: Double
    let minuteAngle: Double
    let difference: String
    let zone: TimeZone

    static let names = [
        "Asia/Shanghai": L10n.text("北京"), "Asia/Tokyo": L10n.text("东京"), "Asia/Hong_Kong": L10n.text("香港"),
        "Asia/Singapore": L10n.text("新加坡"), "Asia/Seoul": L10n.text("首尔"), "Asia/Kolkata": L10n.text("新德里"),
        "Europe/London": L10n.text("伦敦"), "Europe/Paris": L10n.text("巴黎"), "Europe/Berlin": L10n.text("柏林"),
        "America/New_York": L10n.text("纽约"), "America/Los_Angeles": L10n.text("洛杉矶"), "America/Chicago": L10n.text("芝加哥"),
        "America/Toronto": L10n.text("多伦多"), "Australia/Sydney": L10n.text("悉尼"), "Asia/Dubai": L10n.text("迪拜")
    ]

    private static func cityFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.current.locale
        formatter.dateFormat = "VVV"
        return formatter
    }

    private static func name(for zone: TimeZone, formatter: DateFormatter) -> String {
        if let name = names[zone.identifier] { return name }
        formatter.timeZone = zone
        let city = formatter.string(from: .now)
        return city.contains(L10n.text("未知")) ? zone.identifier : city
    }

    static func choices(excluding cities: [String]) -> [(value: String, title: String)] {
        let excluded = Set(cities)
        let formatter = cityFormatter()
        return TimeZone.knownTimeZoneIdentifiers.compactMap { id -> (value: String, title: String)? in
            guard !excluded.contains(id), let zone = TimeZone(identifier: id) else { return nil }
            let english = id == "Asia/Shanghai" ? "Beijing" : id.split(separator: "/").last.map(String.init) ?? id
            let name = Self.name(for: zone, formatter: formatter)
            let alternate = english.replacingOccurrences(of: "_", with: " ")
            return (id, name == alternate ? name : name + " · " + alternate)
        }.sorted { left, right in
            if (names[left.value] != nil) != (names[right.value] != nil) { return names[left.value] != nil }
            return left.title.localizedStandardCompare(right.title) == .orderedAscending
        }
    }

    init(zone: TimeZone, now: Date, local: TimeZone = .current) {
        self.zone = zone
        name = Self.name(for: zone, formatter: Self.cityFormatter())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.hour, .minute, .month, .day], from: now)
        let hour = parts.hour ?? 0
        let minute = parts.minute ?? 0
        time = String(format: "%02d:%02d", hour, minute)
        hourAngle = Double(hour % 12) * 30 + Double(minute) / 2
        minuteAngle = Double(minute * 6)
        daytime = (6..<18).contains(hour)
        let seconds = zone.secondsFromGMT(for: now)
        let minutes = abs(seconds) / 60
        let fraction = minutes % 60 == 0 ? "" : String(format: ":%02d", minutes % 60)
        offset = "UTC" + (seconds < 0 ? "−" : "+") + String(minutes / 60) + fraction
        let differenceMinutes = (seconds - local.secondsFromGMT(for: now)) / 60
        if differenceMinutes == 0 {
            difference = L10n.text("与本地相同")
        } else {
            let hours = abs(differenceMinutes) / 60
            let rest = abs(differenceMinutes) % 60
            let duration = [hours == 0 ? nil : L10n.text("%@ 小时", "\(hours)"), rest == 0 ? nil : L10n.text("%@ 分", "\(rest)")]
                .compactMap { $0 }.joined(separator: " ")
            difference = (differenceMinutes > 0 ? L10n.text("快 ") : L10n.text("慢 ")) + duration
        }
        let cityDay = calendar.dateComponents([.year, .month, .day], from: now)
        calendar.timeZone = local
        let localDay = calendar.startOfDay(for: now)
        let delta = calendar.dateComponents([.day], from: localDay, to: calendar.date(from: cityDay) ?? localDay).day ?? 0
        switch delta {
        case -1: dateLabel = L10n.text("昨天")
        case 0: dateLabel = L10n.text("今天")
        case 1: dateLabel = L10n.text("明天")
        default: dateLabel = "\(parts.month ?? 0)/\(parts.day ?? 0)"
        }
    }
}

struct ClockLayout {
    let grid: Bool
    let columns: Int
    let rowHeight: CGFloat
    let diameter: CGFloat

    init(area: CGSize, count: Int) {
        let tall = area.height >= DashboardTheme.clockGridRow * 2
        let visible = min(4, max(1, count))
        let rows = tall && visible > 1 ? 2 : 1
        let across = (visible + rows - 1) / rows
        let columnWidth = area.width / CGFloat(across)
        grid = columnWidth >= (tall ? DashboardTheme.compactClockColumn : DashboardTheme.clockColumn)
        if grid {
            columns = across
            rowHeight = floor(area.height / CGFloat(rows))
            diameter = min(DashboardTheme.maxClockDiameter, columnWidth - DashboardTheme.inset,
                           max(0, rowHeight - DashboardTheme.clockCaptionHeight))
        } else {
            columns = 1
            rowHeight = max(DashboardTheme.clockRow, floor(area.height / CGFloat(visible)))
            diameter = min(rowHeight - ControlMetrics.popoverInset, DashboardTheme.listClockDiameter)
        }
    }
}

struct DashboardClocks: View {
    let tools: DashboardTools
    @State private var adding = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            let now = context.date
            VStack(spacing: ControlMetrics.inset) {
                HStack(spacing: ControlMetrics.labelSpacing) {
                    DashboardHeading(symbol: "globe", title: L10n.text("世界时钟"))
                        .fixedSize()
                    Spacer(minLength: 0)
                    let localTime = WorldClock(zone: .current, now: now).time
                    ViewThatFits(in: .horizontal) {
                        Text(L10n.text("本地 ") + localTime)
                        Text(localTime)
                    }
                    .font(ContentFont.caption).monospacedDigit().foregroundStyle(Palette.secondary)
                    .accessibilityLabel(L10n.text("本地时间 ") + localTime)
                    IconButton("Plus", L10n.text("添加城市"), size: 14) { adding = true }
                        .recallPopover(isPresented: $adding) {
                            RecallPopover(symbol: "globe", title: L10n.text("添加城市")) {
                                IconButton("X", L10n.text("关闭"), size: 13, box: .compact) { adding = false }
                            } content: {
                                RecallSearchOptions(title: L10n.text("城市"), current: "",
                                                    options: WorldClock.choices(excluding: tools.cities)) { id in
                                    tools.addCity(id)
                                    adding = false
                                }
                            }
                        }
                }
                if tools.cities.isEmpty {
                    AddAction(title: L10n.text("添加城市")) { adding = true }
                        .frame(maxHeight: .infinity, alignment: .top)
                } else {
                    GeometryReader { proxy in
                        clocks(at: now, area: proxy.size)
                    }
                }
            }
            .padding(DashboardTheme.inset)
        }
    }

    private func clocks(at now: Date, area: CGSize) -> some View {
        let cities = tools.cities
        let layout = ClockLayout(area: area, count: cities.count)
        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: layout.columns),
                      spacing: 0) {
                ForEach(cities, id: \.self) { id in
                    if let zone = TimeZone(identifier: id) {
                        cityClock(WorldClock(zone: zone, now: now), layout: layout)
                    }
                }
            }
        }
        .dashboardScrollEdge()
    }

    private func cityClock(_ city: WorldClock, layout: ClockLayout) -> some View {
        HoverActions(alignment: layout.grid ? .topTrailing : .trailing) { _ in
            if layout.grid {
                VStack(spacing: ControlMetrics.fieldVertical) {
                    dial(city, diameter: layout.diameter)
                    cityName(city)
                    Text(city.time).font(DashboardTheme.number)
                    detail(city)
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: ControlMetrics.inset) {
                    dial(city, diameter: layout.diameter)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(city.name).font(ContentFont.heading).lineLimit(1)
                        detail(city)
                    }
                    Spacer(minLength: 0)
                    Text(city.time).font(DashboardTheme.clock).fixedSize()
                }
                .padding(.trailing, ControlMetrics.compactHeight)
            }
        } actions: {
            IconButton("minus.circle", L10n.text("移除%@", city.name), size: 13, box: .compact) {
                tools.removeCity(city.zone.identifier)
            }
        }
        .frame(height: layout.rowHeight)
        .recallHelp(city.name + " · " + city.offset + " · " + city.difference)
    }

    private func cityName(_ city: WorldClock) -> some View {
        HStack(spacing: ControlMetrics.labelSpacing) {
            Glyph.mark(city.daytime ? "sun.max" : "moon.stars", 12)
            Text(city.name).font(ContentFont.heading).lineLimit(1)
        }
    }

    private func detail(_ city: WorldClock) -> some View {
        Text(city.dateLabel + " · " + city.difference)
            .font(ContentFont.small).foregroundStyle(Palette.muted).lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private func dial(_ city: WorldClock, diameter: CGFloat) -> some View {
        let ink = city.daytime ? Palette.glassSelectedInk : Palette.primary
        return Canvas { context, size in
            let radius = size.width / 2
            context.translateBy(x: radius, y: radius)
            let face = Path(ellipseIn: CGRect(x: -radius, y: -radius, width: size.width, height: size.height))
            context.fill(face, with: .style(city.daytime ? Palette.primary : Palette.input))
            context.stroke(face, with: .style(Palette.outline), lineWidth: 1)
            func stroke(_ degrees: Double, from: CGFloat, to: CGFloat, weight: CGFloat, color: ThemeColor) {
                let radians = degrees * .pi / 180
                let x = sin(radians) * radius
                let y = -cos(radians) * radius
                var line = Path()
                line.move(to: CGPoint(x: x * from, y: y * from))
                line.addLine(to: CGPoint(x: x * to, y: y * to))
                context.stroke(line, with: .style(color), style: StrokeStyle(lineWidth: weight, lineCap: .round))
            }
            let small = diameter < DashboardTheme.clockRow
            for minute in stride(from: 0, to: 60, by: small ? 5 : 1) {
                let major = minute.isMultiple(of: 5)
                stroke(Double(minute * 6), from: major ? 0.78 : 0.87, to: 0.91,
                       weight: major && !small ? 1.6 : 1, color: ink.opacity(major ? 0.8 : 0.35))
            }
            stroke(city.hourAngle, from: 0, to: 0.5, weight: small ? 2 : 3.6, color: ink)
            stroke(city.minuteAngle, from: 0, to: 0.73, weight: small ? 1.5 : 2.4, color: ink)
            let pin = radius * 0.08
            let center = CGRect(x: -pin, y: -pin, width: pin * 2, height: pin * 2)
            context.fill(Path(ellipseIn: center), with: .style(DashboardTheme.orange))
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}
