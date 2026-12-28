import SwiftUI
import RecallContracts

@MainActor @Observable
final class SiteDesk {
    enum Scope: Hashable {
        case all, starred, events, environment(UUID?)
    }

    static let pluginID = HostPlugin.sites.rawValue
    let service: any SiteServing
    private(set) var snapshot: SiteSnapshot?
    private(set) var scope = Scope.all
    private(set) var checking = false
    var query = ""
    var monitoring = false
    var day = false
    var status: SiteHealth?
    var selection: UUID?
    var editing: SiteRecord?
    var environmentDraft: SiteEnvironment?
    var managing = false
    var failure: String?
    var monitorError: String?
    private(set) var loadFailed = false

    init(service: any SiteServing) { self.service = service }

    var reports: [SiteReport] { snapshot?.reports ?? [] }
    var environments: [SiteEnvironment] { snapshot?.environments ?? [] }
    var detail: SiteReport? { reports.first { $0.id == selection } }
    var choices: [(value: UUID?, title: String)] {
        [(nil, L10n.text("未分组"))] + environments.map { (Optional($0.id), $0.name) }
    }

    func environment(_ id: UUID?) -> SiteEnvironment? { environments.first { $0.id == id } }

    var monitorGroups: [(value: UUID?, title: String, reports: [SiteReport])] {
        let grouped = Dictionary(grouping: reports, by: \.site.environment)
        return choices.compactMap { choice in
            guard let sites = grouped[choice.value] else { return nil }
            return (choice.value, choice.title, sites)
        }
    }

    var scoped: [SiteReport] {
        reports.filter { report in
            let site = report.site
            switch scope {
            case .environment(let id) where site.environment != id: return false
            case .starred where !site.starred: return false
            default: return site.matches(query, environmentName: environment(site.environment)?.name ?? L10n.text("未分组"))
            }
        }
    }

    var filtered: [SiteReport] {
        scoped.filter { status == nil || $0.overall.health == status }
    }

    func show(_ next: Scope) {
        selection = nil
        query = ""
        scope = next
        status = nil
    }

    func add() {
        var draft = SiteRecord()
        if case .environment(let id) = scope { draft.environment = id }
        draft.starred = scope == .starred
        editing = draft
    }

    func observe() async {
        for await error in await service.changes() {
            if Task.isCancelled { return }
            monitorError = error
            await reload()
        }
    }

    func reload() async {
        do {
            let value = try await service.snapshot()
            guard !Task.isCancelled else { return }
            loadFailed = false
            snapshot = value
            if selection != nil, detail == nil { selection = nil }
            if case .environment(let id?) = scope, environment(id) == nil { show(.environment(nil)) }
        } catch {
            if !Task.isCancelled { loadFailed = true }
        }
    }

    static func message(_ error: Error) -> String {
        (error as? WorkspaceError)?.localizedDescription ?? L10n.text("操作失败，请重试。")
    }

    func star(_ site: SiteRecord) {
        var draft = site
        draft.starred.toggle()
        update(draft)
    }

    func move(_ site: SiteRecord, to environment: UUID?) {
        guard site.environment != environment else { return }
        var draft = site
        draft.environment = environment
        update(draft)
    }

    private func update(_ draft: SiteRecord) {
        Task {
            do { _ = try await service.save(draft) }
            catch { failure = Self.message(error) }
        }
    }

    func check() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do { try await service.check(selection) }
        catch { if !Task.isCancelled { failure = L10n.text("检测失败，请重试。") } }
    }
}

extension SiteHealth {
    var tint: ThemeColor {
        switch self {
        case .online: DashboardTheme.mint
        case .slow: DashboardTheme.orange
        case .failed: DashboardTheme.rose
        case .pending, .paused: Palette.muted
        }
    }
}

extension SiteReport {
    func reading(_ preference: SiteLine) -> SiteHistory {
        if overall.health == .online, let preferred = lines[site.preferred(preference)] { return preferred }
        return overall
    }
}

extension SiteHistory {
    var metric: String {
        if health == .pending || health == .paused { return health.title }
        return latest?.response.summary ?? health.title
    }

    var percentage: String {
        guard let availability else { return "—" }
        return availability.formatted(.percent.precision(.fractionLength(0...2)))
    }
}

struct SiteMenu: View {
    let desk: SiteDesk
    let metrics: Metrics
    let back: () -> Void
    @Namespace private var selection

    var body: some View {
        VStack(spacing: metrics.navSpacing) {
            HStack {
                IconButton("chevron.left", L10n.text("返回工作台"), size: 13, tint: Palette.glassInk, action: back)
                Text(L10n.text("站点面板")).font(ContentFont.title)
                Spacer(minLength: 0)
            }.frame(height: metrics.navHeading).background(WindowDragArea())
            ScrollView {
                LazyVStack(spacing: metrics.navSpacing) {
                    row(L10n.text("全部站点"), "square.grid.2x2", .all, desk.reports.count)
                    row(L10n.text("星标站点"), "star", .starred, desk.reports.filter(\.site.starred).count)
                    row(L10n.text("事件记录"), "clock.arrow.circlepath", .events, desk.snapshot?.events.count ?? 0)
                    HStack(spacing: 0) {
                        Text(L10n.text("部署环境")).font(ContentFont.caption).foregroundStyle(Palette.glassLabel)
                        Spacer(minLength: 0)
                        IconButton("slider.horizontal.3", L10n.text("管理部署环境"), size: 14, tint: Palette.glassLabel) {
                            desk.managing = true
                        }
                        IconButton("plus", L10n.text("新建环境"), size: 14, tint: Palette.glassLabel) {
                            desk.environmentDraft = SiteEnvironment()
                        }
                    }.padding(.leading, ControlMetrics.navPadding).padding(.top, ControlMetrics.sectionGap)
                    ForEach(desk.environments) { item in
                        row(item.name, item.icon, .environment(item.id), count(item.id))
                            .recallContextMenu {
                                RecallButton(L10n.text("编辑环境")) { desk.environmentDraft = item }
                            }
                    }
                    row(L10n.text("未分组"), "tray", .environment(nil), count(nil))
                }
            }
        }.padding(.horizontal, metrics.navInset).frame(width: metrics.menu)
    }

    private func count(_ id: UUID?) -> Int { desk.reports.filter { $0.site.environment == id }.count }

    private func row(_ name: String, _ symbol: String, _ target: SiteDesk.Scope, _ count: Int) -> some View {
        RecallButton { desk.show(target) } label: {
            HStack(spacing: ControlMetrics.navGap) {
                Glyph(symbol, ControlMetrics.navIcon)
                Text(verbatim: name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text("\(count)").font(ContentFont.caption).monospacedDigit()
            }.padding(.horizontal, ControlMetrics.navPadding).frame(height: metrics.navRow)
        }
        .buttonStyle(FlatButton(.quiet, radius: ControlMetrics.navRadius))
        .modifier(SidebarSurface(active: desk.scope == target, selection: selection))
        .recallHelp(name)
    }
}
