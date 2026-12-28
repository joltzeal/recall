import SwiftUI
import RecallContracts

struct DashboardSites: View {
    let model: Workbench
    @State private var desk: SiteDesk

    init(model: Workbench, service: any SiteServing) {
        self.model = model
        _desk = State(initialValue: SiteDesk(service: service))
    }

    @AppStorage("recall.sites.preferred") private var preference = SiteLine.local

    var body: some View {
        VStack(spacing: ControlMetrics.inset) {
            HStack(spacing: ControlMetrics.labelSpacing) {
                DashboardHeading(symbol: "waveform.path.ecg", title: L10n.text("站点面板"))
                Spacer(minLength: 0)
                RecallSelectTrigger(title: L10n.text("历史范围"),
                                    current: desk.day ? L10n.text("近 24 小时") : L10n.text("近 60 分钟"),
                                    selection: $desk.day,
                                    options: [(false, L10n.text("近 60 分钟")), (true, L10n.text("近 24 小时"))],
                                    compact: true) {
                    Text(verbatim: desk.day ? "24h" : "1h").font(ContentFont.caption)
                }.fixedSize()
                IconButton("arrow.up.right", L10n.text("监控总览"), size: 13, box: .compact) {
                    model.openSites(day: desk.day, monitoring: true)
                }
            }
            Palette.divider.frame(height: ControlMetrics.hairline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                    if desk.loadFailed {
                        Text(L10n.text("无法读取站点记录")).foregroundStyle(Palette.warning)
                        RecallButton(L10n.text("重试")) { Task { await desk.reload() } }
                    } else if let snapshot = desk.snapshot {
                        if let issue = desk.monitorError { Text(issue).foregroundStyle(Palette.warning) }
                        if snapshot.reports.isEmpty {
                            Text(L10n.text("没有匹配的站点")).foregroundStyle(Palette.muted)
                        }
                        ForEach(desk.monitorGroups, id: \.value) { group in
                            RecallButton { model.openSites(scope: .environment(group.value), day: desk.day) } label: {
                                HStack(spacing: ControlMetrics.labelSpacing) {
                                    Text(verbatim: group.title).lineLimit(1)
                                    Text(group.reports.count, format: .number).monospacedDigit()
                                    Spacer(minLength: 0)
                                    Glyph("ChevronRight", 12)
                                }.font(ContentFont.caption).foregroundStyle(Palette.secondary)
                                    .padding(.horizontal, ControlMetrics.inset)
                                    .padding(.vertical, ControlMetrics.fieldVertical)
                            }.buttonStyle(FlatButton(.row)).recallHelp(group.title)
                            ForEach(group.reports) { report in
                                DashboardSiteRow(report: report, preference: preference, day: desk.day, now: snapshot.date) {
                                    model.openSites(scope: .environment(group.value), selecting: report.id, day: desk.day)
                                }
                            }
                        }
                    } else {
                        RecallLoading(L10n.text("正在读取站点"))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.dashboardScrollEdge()
        }.task { await desk.observe() }
    }
}

struct DashboardSiteRow: View {
    let report: SiteReport
    let preference: SiteLine
    let day: Bool
    let now: Date
    let open: () -> Void
    @State private var inspected: Int?

    var body: some View {
        let history = report.overall
        let buckets = day ? history.day : history.hour
        RecallButton(action: open) {
            VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                HStack(spacing: ControlMetrics.inset) {
                    Text(verbatim: report.site.name).font(ContentFont.heading).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    SiteMetric(history: report.reading(preference), dual: report.lines.count == 2)
                        .layoutPriority(1)
                }
                RecallHistoryStrip(colors: buckets.map { $0?.tint }, inspected: $inspected)
                    .accessibilityLabel(day ? L10n.text("近 24 小时") : L10n.text("近 60 分钟"))
                HStack(spacing: ControlMetrics.labelSpacing) {
                    if let inspected, buckets.indices.contains(inspected) {
                        let duration = SiteHistory.bucketDuration(day: day)
                        let end = now.addingTimeInterval(-duration * Double(buckets.count - 1 - inspected))
                        Text(end.addingTimeInterval(-duration), style: .time)
                        Text("–")
                        Text(end, style: .time)
                        Spacer(minLength: 0)
                        Text(buckets[inspected]?.title ?? L10n.text("无数据"))
                            .foregroundStyle(buckets[inspected]?.tint ?? Palette.muted)
                    } else {
                        Text(L10n.text("24h 可用率"))
                        Spacer(minLength: 0)
                        Text(history.percentage)
                    }
                }.font(ContentFont.caption).monospacedDigit().foregroundStyle(Palette.muted).lineLimit(1)
            }.padding(ControlMetrics.inset)
        }
        .buttonStyle(FlatButton(.row))
        .recallHelp(L10n.text("查看监控详情 · ") + report.site.name)
        .accessibilityHint(L10n.text("绿色正常，橙色缓慢，红色故障，灰色无数据"))
    }
}

struct DashboardVaults: View {
    let model: Workbench
    let plugin: InstalledPlugin
    let host: any PluginHosting
    @State private var overview: PluginPanel.Location?
    @State private var message: String?
    @State private var attempt = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                if let overview {
                    let resources = (overview.recent ?? overview.page).actions.filter { $0.action == "detail" }
                    HStack {
                        Text(L10n.text("最近添加")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                        Spacer()
                        IconButton("arrow.clockwise", L10n.text("刷新"), size: 12, box: .compact) { attempt += 1 }
                    }
                    if let error = overview.recentError {
                        Text(error).foregroundStyle(Palette.warning)
                    } else {
                        section(Array(resources.prefix(3)), symbol: "doc")
                    }
                    Text(L10n.text("资源库")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    section(overview.page.folders.filter { $0.action == "spaces" }, symbol: "Folder")
                } else if let message {
                    Text(message).foregroundStyle(Palette.muted)
                    RecallButton(L10n.text("重试")) { attempt += 1 }
                } else {
                    RecallLoading(L10n.text("正在加载资源库"))
                }
            }
        }.dashboardScrollEdge().task(id: attempt) { await load() }
    }

    private func section(_ items: [PluginAction], symbol: String) -> some View {
        VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
            if items.isEmpty { Text(L10n.text("暂无匹配的资源")).foregroundStyle(Palette.muted) }
            ForEach(items, id: \.parameters) { item in
                RecallButton { model.openPlugin(plugin, action: item) } label: {
                    HStack {
                        Glyph(symbol, 13).foregroundStyle(Palette.muted)
                        Text(verbatim: item.title).lineLimit(1)
                        Spacer(minLength: 0)
                        if let subtitle = item.subtitle, item.action == "spaces" {
                            Text(verbatim: subtitle).font(ContentFont.caption).foregroundStyle(Palette.muted).lineLimit(1)
                        }
                        Glyph("ChevronRight", 12).foregroundStyle(Palette.muted)
                    }
                }.buttonStyle(FlatButton(.compact)).recallHelp(item.title)
            }
        }
    }

    private func load() async {
        message = nil
        overview = nil
        do {
            let result = try await Self.fetch(plugin, from: host)
            try Task.checkCancellation()
            model.pluginPages.clear()
            model.pluginPages.store(result, revision: plugin.revision)
            overview = result
        } catch {
            if !Task.isCancelled {
                model.pluginPages.clear()
                message = (error as? WorkspaceError)?.localizedDescription ?? L10n.text("最近添加的资源加载失败")
            }
        }
    }

    static func fetch(_ plugin: InstalledPlugin, from host: any PluginHosting) async throws -> PluginPanel.Location {
        let home = try await host.invoke(plugin, action: PluginAction("home"), input: [:], bookmark: nil)
        try Task.checkCancellation()
        guard let command = home.actions.first(where: { $0.action == "overview" }) else {
            throw WorkspaceError.invalid(home.submit?.action == "login" ?
                L10n.text("登录 %@", plugin.manifest.displayName) : L10n.text("请更新插件以查看资源库。"))
        }
        let page = try await host.invoke(plugin, action: command, input: [:], bookmark: nil)
        var result = PluginPanel.Location(page: page, action: command, dashboardMenu: home.actions)
        do {
            while let next = result.nextRecent, result.recentError == nil {
                try Task.checkCancellation()
                let recent = try await host.invoke(plugin, action: next, input: [:], bookmark: nil)
                result.appendRecent(recent, for: next)
            }
        } catch {
            try Task.checkCancellation()
            result.recentError = L10n.text("最近添加的资源加载失败")
        }
        return result
    }
}
