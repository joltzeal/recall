import SwiftUI
import RecallContracts

struct SitesView: View {
    @Bindable var desk: SiteDesk
    let metrics: Metrics
    @AppStorage("recall.sites.preferred") private var preference = SiteLine.local
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var requested = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let error = desk.monitorError {
                Text(error).foregroundStyle(Palette.gold).padding(ControlMetrics.inset)
            }
            if desk.loadFailed {
                EmptyState("exclamationmark.triangle", L10n.text("无法读取站点记录"), size: .page) {
                    RecallButton(L10n.text("重试")) { Task { await desk.reload() } }
                }
            } else if let snapshot = desk.snapshot {
                if let detail = desk.detail {
                    SiteDetail(desk: desk, report: detail, preference: preference, now: snapshot.date, launch: launch)
                        .id(detail.id)
                } else {
                    overview
                }
            } else {
                RecallLoading(L10n.text("正在读取站点")).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, metrics.inset)
        .task(id: phase) { await desk.observe() }
        .task(id: requested) {
            if requested {
                await desk.check()
                requested = false
            }
        }
        .recallSheet(item: $desk.editing) { site in SiteEditor(desk: desk, original: site) }
        .recallSheet(item: $desk.environmentDraft) { item in EnvironmentEditor(desk: desk, draft: item) }
        .recallSheet(isPresented: $desk.managing) { EnvironmentManager(desk: desk) }
        .recallAlert(L10n.text("站点面板"), message: $desk.failure)
    }

    private var header: some View {
        HStack(spacing: ControlMetrics.inset) {
            if desk.detail != nil {
                IconButton("chevron.left", L10n.text("返回站点列表")) { desk.selection = nil }
                Text(L10n.text("站点详情")).font(ContentFont.panelTitle)
            } else if desk.scope == .events {
                Text(L10n.text("事件记录")).font(ContentFont.panelTitle)
            } else {
                RecallSegmentedControl(title: L10n.text("视图"), selection: $desk.monitoring,
                                       options: [(false, L10n.text("站点导航")), (true, L10n.text("监控总览"))])
                    .frame(width: SiteTheme.modeWidth)
            }
            Spacer(minLength: 0).frame(height: ControlMetrics.toolbarHeight).background(WindowDragArea())
            if desk.checking {
                RecallLoading(L10n.text("正在检测")).frame(width: ControlMetrics.height, height: ControlMetrics.height)
            } else {
                IconButton("arrow.clockwise", desk.detail == nil ? L10n.text("立即检测全部站点") : L10n.text("立即检测此站点")) {
                    requested = true
                }
                .disabled(desk.detail.map { !$0.site.monitored } ?? !desk.reports.contains(where: \.site.monitored))
            }
            if let detail = desk.detail {
                RecallButton(L10n.text("编辑站点")) { desk.editing = detail.site }.buttonStyle(Pill()).fixedSize()
            } else {
                RecallButton(action: desk.add) { RecallLabel(L10n.text("添加站点"), symbol: "plus", size: 12) }
                    .buttonStyle(Pill()).fixedSize()
            }
        }
        .frame(height: ControlMetrics.titleBar)
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
            HStack(spacing: ControlMetrics.inset) {
                RecallSearchField(L10n.text("搜索站点、地址或环境"), text: $desk.query)
                    .frame(maxWidth: ControlMetrics.popoverWidth)
                Spacer(minLength: 0)
                if desk.scope == .events {
                    Text(L10n.text("近 24 小时")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                } else {
                    if desk.monitoring {
                        RecallSelect(title: L10n.text("历史范围"), selection: $desk.day, options: [(false, L10n.text("近 60 分钟")), (true, L10n.text("近 24 小时"))],
                                     compact: true)
                            .fixedSize()
                    }
                    RecallSelect(title: L10n.text("站点状态"), selection: $desk.status, options: statusOptions,
                                 symbol: "line.3.horizontal.decrease", compact: true)
                        .fixedSize()
                }
            }
            if desk.scope == .events {
                events
            } else if desk.filtered.isEmpty {
                if desk.status != nil || !desk.query.isEmpty {
                    EmptyState("Search", L10n.text("没有匹配的站点"), size: .page) {
                        RecallButton(L10n.text("清空筛选")) { desk.query = ""; desk.status = nil }
                    }
                } else if desk.scope == .starred {
                    EmptyState("star", L10n.text("还没有星标站点"), hint: L10n.text("点击站点卡片上的星标即可加入。"), size: .page)
                } else {
                    EmptyState("square.grid.2x2", L10n.text("还没有站点"), hint: L10n.text("添加内网或公网地址，即可从这里打开站点并查看响应情况。"), size: .page) {
                        RecallButton(L10n.text("添加站点"), action: desk.add).buttonStyle(PrimaryButton())
                    }
                }
            } else {
                ScrollView {
                    if desk.monitoring { monitor }
                    else { groups }
                }
            }
        }.padding(.vertical, metrics.inset)
    }

    private var statusOptions: [(SiteHealth?, String)] {
        let items = desk.scoped
        let statuses: [SiteHealth] = [.online, .slow, .failed, .pending, .paused]
        return [(nil, L10n.text("全部 %@", "\(items.count)"))] + statuses.map { health in
            (health, "\(health.title) \(items.filter { $0.overall.health == health }.count)")
        }
    }

    private var groups: some View {
        let items = Dictionary(grouping: desk.filtered, by: \.site.environment)
        let columns = [GridItem(.adaptive(minimum: SiteTheme.tileMinimum), spacing: ControlMetrics.boardGap)]
        return LazyVStack(alignment: .leading, spacing: ControlMetrics.readingGap) {
            ForEach(desk.choices, id: \.value) { choice in
                if let group = items[choice.value] {
                    let environment = desk.environment(choice.value)
                    VStack(alignment: .leading, spacing: ControlMetrics.boardGap) {
                        HStack(spacing: ControlMetrics.inset) {
                            RecallLabel(choice.title, symbol: environment?.icon ?? "tray").font(ContentFont.title)
                                .layoutPriority(1)
                            Text("\(group.count)").font(ContentFont.caption).foregroundStyle(Palette.muted)
                            Spacer(minLength: 0)
                            if let environment {
                                Text(verbatim: environment.note).lineLimit(1).font(ContentFont.caption).foregroundStyle(Palette.muted)
                                IconButton("pencil", L10n.text("编辑环境"), size: 13, box: .compact) { desk.environmentDraft = environment }
                            }
                        }
                        LazyVGrid(columns: columns, spacing: ControlMetrics.boardGap) {
                            ForEach(group) { report in tile(report) }
                        }
                    }
                }
            }
        }.padding(.bottom, ControlMetrics.readingBottom)
    }

    private func launch(_ address: String) {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else { desk.failure = L10n.text("无法打开此地址。"); return }
        openURL(url) { accepted in
            if !accepted { desk.failure = L10n.text("无法打开此地址，请检查默认浏览器。") }
        }
    }

    private func tile(_ report: SiteReport) -> some View {
        let site = report.site
        let address = site.address(site.preferred(preference))
        let history = report.reading(preference)
        return VStack(alignment: .leading, spacing: ControlMetrics.inset) {
            HStack {
                SiteMark(site: site)
                Spacer(minLength: 0)
                SiteStar(desk: desk, site: site)
                IconButton("arrow.up.right", L10n.text("打开 ") + site.name, size: 13, box: .inline) { launch(address) }
            }
            RecallButton { launch(address) } label: {
                VStack(alignment: .leading, spacing: ControlMetrics.noteItemGap) {
                    Text(verbatim: site.name).font(ContentFont.title)
                    Text(verbatim: SiteMark.domain(address)).font(ContentFont.caption).foregroundStyle(Palette.muted)
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(FlatButton(.quiet)).recallHelp(address)
            Divider()
            RecallButton { desk.selection = site.id } label: {
                HStack(spacing: ControlMetrics.labelSpacing) {
                    SiteMetric(history: history, dual: report.lines.count == 2).layoutPriority(1)
                    Spacer(minLength: 0)
                    if history.latency.contains(where: { $0 != nil }), site.monitored {
                        RecallTrend(series: [.init(values: history.latency, tint: history.health.tint)])
                            .frame(maxWidth: SiteTheme.spark.width).frame(height: SiteTheme.spark.height)
                    } else { Glyph("chevron.right", ControlMetrics.arrowSize).foregroundStyle(Palette.muted) }
                }
                .frame(height: ControlMetrics.compactHeight)
            }
            .buttonStyle(FlatButton(.fitted))
            .recallHelp(L10n.text("查看监控详情 · ") + (history.latest?.line.title ?? "") + history.health.title)
        }
        .padding(ControlMetrics.popoverInset)
        .background(SiteTheme.tile, in: RoundedRectangle(cornerRadius: ControlMetrics.boardRadius))
        .recallContextMenu {
            RecallButton(L10n.text("查看监控详情")) { desk.selection = site.id }
            RecallButton(L10n.text("编辑站点")) { desk.editing = site }
        }
    }

    private var monitor: some View {
        let sorted = desk.filtered.sorted { $0.overall.health.rawValue < $1.overall.health.rawValue }
        return LazyVStack(alignment: .leading, spacing: ControlMetrics.inset) {
            if let first = sorted.first, [.failed, .slow].contains(first.overall.health),
               let sample = first.overall.latest {
                RecallButton { desk.selection = first.id } label: {
                    HStack(spacing: ControlMetrics.fieldInset) {
                        Glyph("exclamationmark.triangle").foregroundStyle(first.overall.health.tint)
                        VStack(alignment: .leading, spacing: ControlMetrics.noteItemGap) {
                            Text(verbatim: first.site.name + " · " + sample.line.title + first.overall.health.title)
                                .font(ContentFont.heading).lineLimit(1)
                            Text(sample.response.summary + " · " + sample.duration)
                                .font(ContentFont.caption).foregroundStyle(Palette.secondary)
                        }
                        Spacer(minLength: 0)
                        RecallLabel(L10n.text("查看详情"), symbol: "chevron.right", size: 11).font(ContentFont.caption)
                    }.padding(ControlMetrics.popoverInset)
                }.buttonStyle(FlatButton(.fitted))
                    .background(first.overall.health.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: ControlMetrics.navRadius))
            }
            HStack(spacing: ControlMetrics.inset) {
                Text(L10n.text("站点")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.text("当前状态")).frame(width: SiteTheme.readingWidth, alignment: .leading)
                Text(L10n.text("检测历史")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.text("24h 可用率")).frame(width: SiteTheme.availabilityWidth, alignment: .trailing)
                Spacer().frame(width: ControlMetrics.height)
            }.font(ContentFont.caption).foregroundStyle(Palette.muted).frame(height: ControlMetrics.height)
            ForEach(sorted) { report in
                let reading = report.reading(preference)
                HStack(spacing: ControlMetrics.inset) {
                    RecallButton { desk.selection = report.id } label: {
                        HStack(spacing: ControlMetrics.inset) {
                            HStack(spacing: ControlMetrics.inset) {
                                if !metrics.narrow { SiteMark(site: report.site) }
                                VStack(alignment: .leading, spacing: ControlMetrics.noteItemGap) {
                                    Text(verbatim: report.site.name).font(ContentFont.heading)
                                    Text(verbatim: desk.environment(report.site.environment)?.name ?? L10n.text("未分组"))
                                        .font(ContentFont.caption).foregroundStyle(Palette.muted)
                                }.lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            SiteMetric(history: reading, dual: report.lines.count == 2)
                                .frame(width: SiteTheme.readingWidth, alignment: .leading)
                            RecallHistoryStrip(colors: (desk.day ? report.overall.day : report.overall.hour).map { $0?.tint })
                                .frame(maxWidth: .infinity)
                                .recallHelp(L10n.text("绿色正常，橙色缓慢，红色故障，灰色无数据"))
                            Text(report.overall.percentage).font(ContentFont.codeCaption)
                                .frame(width: SiteTheme.availabilityWidth, alignment: .trailing)
                        }.padding(.vertical, ControlMetrics.inset)
                    }.buttonStyle(FlatButton(.fitted))
                    IconButton("arrow.up.right", L10n.text("打开 ") + report.site.name, size: 13) {
                        launch(report.site.address(report.site.preferred(preference)))
                    }
                }
                Divider()
            }
        }
    }

    @ViewBuilder private var events: some View {
        let names = Dictionary(uniqueKeysWithValues: desk.scoped.map { ($0.id, $0.site.name) })
        let events = desk.snapshot?.events.filter { names[$0.site] != nil } ?? []
        if events.isEmpty {
            EmptyState("clock.arrow.circlepath", L10n.text("近 24 小时暂无匹配的事件"), size: .page)
        } else {
            ScrollView {
                LazyVStack(spacing: ControlMetrics.inset) {
                    ForEach(events) { event in
                        RecallButton { desk.selection = event.site } label: {
                            SiteCheckRow(check: event, name: names[event.site])
                        }.buttonStyle(FlatButton(.fitted))
                        Divider()
                    }
                }
            }
        }
    }
}

struct SiteMark: View {
    let site: SiteRecord

    static func domain(_ address: String) -> String {
        guard let url = URL(string: address), let host = url.host else { return address }
        return host + (url.port.map { ":" + String($0) } ?? "")
    }

    var body: some View {
        let colors = DashboardTheme.series
        let color = colors[Int(site.id.uuid.0) % colors.count]
        Text(verbatim: String(site.name.prefix(1)).uppercased()).font(ContentFont.panelTitle)
            .foregroundStyle(color).frame(width: SiteTheme.mark, height: SiteTheme.mark)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: ControlMetrics.navRadius))
            .accessibilityHidden(true)
    }
}

struct SiteStar: View {
    let desk: SiteDesk
    let site: SiteRecord

    var body: some View {
        IconButton(site.starred ? "star.fill" : "star", site.starred ? L10n.text("取消星标") : L10n.text("添加星标"),
                   size: 13, box: .compact, tint: site.starred ? Palette.gold : Palette.muted) { desk.star(site) }
    }
}

struct SiteMetric: View {
    let history: SiteHistory
    let dual: Bool

    private var text: String {
        guard dual, let check = history.latest, history.health == .failed || history.health == .slow else {
            return history.metric
        }
        if history.health == .failed, let code = check.response.code { return "\(check.line.title) \(code)" }
        return check.line.title + " " + history.metric
    }

    var body: some View {
        HStack(spacing: ControlMetrics.labelSpacing) {
            Circle().fill(history.health.tint).frame(width: SiteTheme.dot, height: SiteTheme.dot)
            Text(text).lineLimit(1).font(ContentFont.caption).monospacedDigit()
        }.foregroundStyle(history.health.tint)
            .accessibilityLabel(history.health.title + " " + text)
            .recallHelp(text)
    }
}
