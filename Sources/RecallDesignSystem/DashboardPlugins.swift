import SwiftUI
import RecallContracts

struct DashboardSites: View {
    let model: Workbench
    @State private var desk: SiteDesk

    init(model: Workbench, service: any SiteServing) {
        self.model = model
        _desk = State(initialValue: SiteDesk(service: service))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ControlMetrics.inset) {
                if desk.loadFailed {
                    Text(L10n.text("无法读取站点记录")).foregroundStyle(Palette.warning)
                    RecallButton(L10n.text("重试")) { Task { await desk.reload() } }
                } else if desk.snapshot == nil {
                    RecallLoading(L10n.text("正在读取站点"))
                } else if desk.reports.isEmpty {
                    Text(L10n.text("没有匹配的站点")).foregroundStyle(Palette.muted)
                } else {
                    if let issue = desk.monitorError { Text(issue).foregroundStyle(Palette.warning) }
                    let grouped = Dictionary(grouping: desk.reports, by: \.site.environment)
                    ForEach(desk.choices, id: \.value) { group in
                        if let reports = grouped[group.value] {
                            RecallButton { model.openSites(scope: .environment(group.value)) } label: {
                                VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                                    HStack {
                                        Text(verbatim: group.title).font(ContentFont.heading).lineLimit(1)
                                        Spacer()
                                        Text(reports.count, format: .number).foregroundStyle(Palette.muted)
                                        Glyph("ChevronRight", 12).foregroundStyle(Palette.muted)
                                    }
                                    let counts = Dictionary(grouping: reports, by: \.overall.health)
                                    let summary = SiteHealth.allCases.compactMap { health in
                                        counts[health].map { "\(health.title) \($0.count)" }
                                    }
                                    Text(summary.joined(separator: " · ")).font(ContentFont.caption)
                                        .foregroundStyle((reports.map(\.overall.health).min(by: { $0.rawValue < $1.rawValue }) ?? .pending).tint)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }.buttonStyle(FlatButton())
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.dashboardScrollEdge().task { await desk.observe() }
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
