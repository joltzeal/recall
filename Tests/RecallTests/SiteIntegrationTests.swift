import AppKit
import GRDB
import SwiftUI
import Testing
import RecallContracts
import RecallComposition
@testable import RecallDesignSystem

@Test func sitesUpgradeExistingWorkspace() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "legacy.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let note = try await workspace.save(workspace.capture("保留原来的文字", kind: .notes))
    let db = try DatabaseQueue(path: file.path)
    try await db.write { db in
        try db.execute(sql: """
            DROP TABLE sites_checks;
            DROP TABLE sites_entries;
            DROP TABLE sites_environments;
            DELETE FROM recall_schema WHERE name = 'sites.001';
            """)
    }
    let upgraded = try Composition.assemble(Composition.builtins, file: file)
    #expect(try await upgraded.search("原来的文字").map(\.id) == [note.id])
    let sites = try #require(upgraded.makeSites?())
    #expect(try await sites.snapshot().environments.isEmpty)
    var site = SiteRecord()
    site.name = "播客"
    site.local = "http://podcast.local"
    let saved = try await sites.save(site)
    let restarted = try Composition.assemble(Composition.builtins, file: file)
    let report = try #require(try await restarted.makeSites?().snapshot().reports.first)
    #expect(report.site == saved)
    #expect(report.recent.isEmpty)
}

@MainActor @Test func sitesNativeNavigationAndLayout() async throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let workspace = try Composition.assemble(Composition.builtins, file: folder.appending(path: "sites.sqlite"))
    let host = try #require(workspace.externalPlugins)
    _ = try await host.install(host.inspect(hostPluginFile(.sites)), replacing: nil)
    let model = Workbench(workspace)
    await model.refreshPlugins()
    model.openSites()
    let desk = try #require(model.sitePage)
    #expect(model.activePluginID == SiteDesk.pluginID)
    var group = SiteEnvironment()
    group.name = "自定义部署环境"
    group = try await desk.service.save(group)
    await desk.reload()
    desk.show(.environment(group.id))
    desk.add()
    var item = try #require(desk.editing)
    desk.editing = nil
    #expect(item.environment == group.id)
    item.name = "档案馆"
    item.local = "http://archive.local"
    item.remote = "https://archive.example.org"
    item.starred = true
    item = try await desk.service.save(item)
    var unassigned = SiteRecord()
    unassigned.name = "未分组站点"
    unassigned.local = "http://fixture.local"
    unassigned.monitored = false
    unassigned = try await desk.service.save(unassigned)
    model.openSites(scope: .environment(group.id), selecting: item.id, day: true)
    let monitor = try #require(model.sitePage)
    await monitor.reload()
    #expect(monitor.monitoring && monitor.scoped.map(\.id) == [item.id])
    #expect(monitor.day && monitor.detail?.id == item.id)
    #expect(monitor.monitorGroups.map(\.value) == [nil, group.id])
    #expect(monitor.monitorGroups.flatMap { $0.reports.map(\.id) } == [unassigned.id, item.id])
    #expect(monitor.monitorGroups.first?.reports.first?.overall.health == .paused)
    let report = try #require(monitor.detail)
    #expect(report.overall.health == .pending && report.overall.availability == nil)
    for width: CGFloat in [214, 340, 720] {
        let row = DashboardSiteRow(report: report, preference: .local, day: true, now: .now) {}
        let view = NSHostingView(rootView: row.frame(width: width).recallAppearance())
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width == width && view.fittingSize.height > SiteTheme.historyHeight)
    }
    monitor.selection = nil
    #expect(monitor.monitoring && monitor.day && monitor.scope == .environment(group.id))
    await desk.reload()
    desk.show(.starred)
    desk.query = "档案"
    #expect(desk.filtered.map(\.id) == [item.id])
    desk.status = .failed
    #expect(desk.filtered.isEmpty)
    for size in [CGSize(width: 760, height: 540), CGSize(width: 1015, height: 800), CGSize(width: 1280, height: 800)] {
        desk.show(.all)
        desk.monitoring = false
        let metrics = Metrics(size: size)
        let root = HStack(spacing: 0) {
            SiteMenu(desk: desk, metrics: metrics, back: model.closeSites)
            SitesView(desk: desk, metrics: metrics)
        }.frame(width: size.width - metrics.rail, height: size.height).recallAppearance()
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        for page in 0...3 {
            if page == 1 { desk.monitoring = true }
            if page == 2 { desk.selection = item.id }
            if page == 3 { desk.show(.events) }
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width <= size.width)
            #expect(host.fittingSize.height <= size.height)
        }
    }
    let form = NSHostingView(rootView: SiteEditor(desk: desk, original: item).recallAppearance())
    #expect(form.fittingSize.width <= 520 && form.fittingSize.height <= 500)
    let editor = NSHostingView(rootView: EnvironmentEditor(desk: desk, draft: group).recallAppearance())
    #expect(editor.fittingSize.width <= 520 && editor.fittingSize.height <= 500)
    model.select(try #require(workspace.feature(.notes)), grouped: false)
    #expect(model.sitePage == nil && model.inNoteLibrary)
    model.openSites()
    model.closeSites()
    #expect(model.activePluginID == nil)
}

@MainActor @Test func sitesHistoryControlsPreserveMissingValues() {
    let line = RecallTrend.Series(values: [5, 10, nil, 0, nil], tint: DashboardTheme.mint)
    let segments = line.segments(in: CGSize(width: 100, height: 50), ceiling: 10)
    #expect(segments == [[CGPoint(x: 0, y: 25), CGPoint(x: 25, y: 0)], [CGPoint(x: 75, y: 50)]])
    #expect(RecallHistoryStrip.index(at: 0, width: 180, count: 60) == 0)
    #expect(RecallHistoryStrip.index(at: 179.9, width: 180, count: 60) == 59)
    #expect(RecallHistoryStrip.index(at: 180, width: 180, count: 60) == nil)
    #expect(RecallHistoryStrip.index(at: 10, width: 0, count: 60) == nil)
    #expect(RecallHistoryStrip.index(at: 10, width: 180, count: 0) == nil)
    let strip = RecallHistoryStrip(colors: [nil, Palette.gold, DashboardTheme.mint, nil])
    #expect(NSHostingView(rootView: strip.frame(width: 100)).fittingSize.height == SiteTheme.historyHeight)
}
