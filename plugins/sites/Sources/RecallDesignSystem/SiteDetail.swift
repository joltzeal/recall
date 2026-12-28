import SwiftUI
import RecallContracts

extension SiteCheck {
    var duration: String {
        let minutes = Int(max(0, date.timeIntervalSince(since))) / 60
        if minutes < 1 { return L10n.text("刚刚检测到") }
        return minutes < 60 ? L10n.text("持续 %@ 分钟", "\(minutes)") : L10n.text("持续 %@ 小时 %@ 分钟", "\(minutes / 60)", "\(minutes % 60)")
    }

    var result: String {
        let time = "\(response.milliseconds) ms"
        if let code = response.code { return "HTTP \(code) · " + time }
        return response.summary + " · " + time
    }
}

struct SiteCheckRow: View {
    let check: SiteCheck
    var name: String?

    var body: some View {
        let status = check.response.health
        HStack(spacing: ControlMetrics.fieldInset) {
            Text(check.date, format: .dateTime.month().day().hour().minute().second())
                .monospacedDigit().foregroundStyle(Palette.muted)
            if let name { Text(verbatim: name).font(ContentFont.heading).lineLimit(1) }
            Text(L10n.text("%@%@", check.line.title, name != nil && status == .online ? L10n.text("恢复正常") : status.title))
                .foregroundStyle(status.tint).fixedSize()
            Spacer(minLength: 0)
            Text(check.result).monospacedDigit().foregroundStyle(Palette.secondary)
        }.font(ContentFont.caption).padding(.vertical, ControlMetrics.inset)
    }
}

struct SiteDetail: View {
    let desk: SiteDesk
    let report: SiteReport
    let preference: SiteLine
    let now: Date
    let launch: (String) -> Void
    @State private var showEvents = false
    private var site: SiteRecord { report.site }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ControlMetrics.readingGap) {
                identity
                VStack(alignment: .leading, spacing: ControlMetrics.boardGap) {
                    HStack {
                        Text(L10n.text("访问线路")).font(ContentFont.title)
                        Spacer()
                        if site.monitored, let last = report.overall.latest {
                            Text(L10n.text("本机检测 · ") + last.date.formatted(date: .omitted, time: .standard))
                                .font(ContentFont.caption).foregroundStyle(Palette.muted)
                        }
                    }
                    ForEach(SiteLine.allCases) { line in
                        if let history = report.lines[line] { endpoint(line, history) }
                    }
                }
                chart
                records
            }
            .padding(.vertical, ControlMetrics.readingGap)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var identity: some View {
        let line = site.preferred(preference)
        return HStack(spacing: ControlMetrics.boardGap) {
            SiteMark(site: site)
            VStack(alignment: .leading, spacing: ControlMetrics.noteItemGap) {
                HStack(spacing: ControlMetrics.labelSpacing) {
                    Text(verbatim: site.name).font(ContentFont.section).lineLimit(1)
                    SiteStar(desk: desk, site: site)
                }
                HStack(spacing: ControlMetrics.fieldInset) {
                    RecallSelect(title: L10n.text("更改部署环境"), selection: Binding(
                        get: { site.environment },
                        set: { desk.move(site, to: $0) }
                    ), options: desk.choices, symbol: desk.environment(site.environment)?.icon ?? "tray", compact: true)
                    Text(site.monitored ? L10n.text("每 60 秒检测") : L10n.text("已暂停监控")).fixedSize()
                }.font(ContentFont.caption).foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 0)
            RecallButton { launch(site.address(line)) } label: {
                RecallLabel(L10n.text("打开%@", line.title), symbol: "arrow.up.right", size: 12)
            }.buttonStyle(PrimaryButton())
        }
    }

    private func endpoint(_ line: SiteLine, _ history: SiteHistory) -> some View {
        let address = site.address(line)
        return HStack(spacing: ControlMetrics.fieldInset) {
            Glyph(line == .local ? "network" : "globe").foregroundStyle(Palette.secondary)
            VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                Text(L10n.text("%@访问", line.title)).font(ContentFont.heading)
                Text(verbatim: address).lineLimit(1).truncationMode(.middle)
                    .font(ContentFont.caption).foregroundStyle(Palette.muted).recallHelp(address)
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                Text(history.health.title).foregroundStyle(history.health.tint)
                if let check = history.latest, history.health != .paused, history.health != .pending {
                    Text(check.result).monospacedDigit().foregroundStyle(Palette.secondary)
                    if history.health != .online {
                        Text(check.duration).foregroundStyle(Palette.muted)
                    }
                }
            }.font(ContentFont.caption).fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .trailing, spacing: ControlMetrics.labelSpacing) {
                Text(history.percentage).font(ContentFont.codeCaption)
                Text(L10n.text("24h 可用率")).font(ContentFont.small).foregroundStyle(Palette.muted)
            }.frame(width: SiteTheme.availabilityWidth, alignment: .trailing)
            IconButton("arrow.up.right", L10n.text("打开%@地址", line.title), size: 14) { launch(address) }
        }
        .padding(ControlMetrics.popoverInset)
        .background(SiteTheme.tile, in: RoundedRectangle(cornerRadius: ControlMetrics.boardRadius))
    }

    private var chart: some View {
        let lines = SiteLine.allCases.filter { report.lines[$0] != nil }
        let series = lines.map { line in
            RecallTrend.Series(values: report.lines[line]?.latency ?? [],
                               tint: line == .local ? DashboardTheme.mint : DashboardTheme.sky)
        }
        return VStack(spacing: ControlMetrics.inset) {
            HStack(spacing: ControlMetrics.boardGap) {
                Text(L10n.text("响应时间")).font(ContentFont.title)
                Text("ms").font(ContentFont.caption).foregroundStyle(Palette.muted)
                Spacer()
                ForEach(lines) { line in
                    RecallLabel(line.title, symbol: "minus", size: 14)
                        .foregroundStyle(line == .local ? DashboardTheme.mint : DashboardTheme.sky)
                }
                Text(L10n.text("近 60 分钟")).foregroundStyle(Palette.muted)
            }.font(ContentFont.caption)
            if series.contains(where: { $0.values.contains(where: { $0 != nil }) }) {
                RecallTrend(series: series, showScale: true)
                    .frame(height: SiteTheme.chartHeight)
                    .accessibilityLabel(L10n.text("近 60 分钟的 HTTP 响应时间，空白表示缺少响应"))
                HStack {
                    Text(now.addingTimeInterval(-3600), style: .time)
                    Spacer()
                    Text(now.addingTimeInterval(-1800), style: .time)
                    Spacer()
                    Text(now, style: .time)
                }.font(ContentFont.small).foregroundStyle(Palette.muted)
            } else {
                Text(L10n.text("近一小时暂无 HTTP 响应")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    .frame(height: ControlMetrics.titleBar)
            }
        }
    }

    private var records: some View {
        let checks = showEvents ? desk.snapshot?.events.filter { $0.site == site.id } ?? [] : report.recent
        return LazyVStack(alignment: .leading, spacing: ControlMetrics.inset) {
            HStack {
                RecallTab(title: L10n.text("检测记录"), selected: !showEvents) { showEvents = false }
                RecallTab(title: L10n.text("状态变化"), selected: showEvents) { showEvents = true }
                Spacer()
                Text(showEvents ? L10n.text("近 24 小时") : L10n.text("最近 %@ 条", "\(checks.count)")).font(ContentFont.caption).foregroundStyle(Palette.muted)
            }
            if checks.isEmpty {
                Text(showEvents ? L10n.text("暂无状态变化") : L10n.text("暂无检测记录")).foregroundStyle(Palette.muted)
            }
            ForEach(checks) { check in
                SiteCheckRow(check: check)
                Divider()
            }
        }
    }
}
