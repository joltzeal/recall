import Foundation
import SwiftUI
import Testing
import RecallContracts
import RecallComposition
@testable import RecallDesignSystem

@Test @MainActor func dashboardTracksEnabledPluginPagesAcrossUpdates() throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    let view = DashboardView(model: model, metrics: Metrics(size: CGSize(width: 1015, height: 800)),
                             quickEntry: EmptyView())
    let declaration = """
    {"id":"dev.example.reader","name":"阅读","version":"0.1.0","protocol":{"major":2,"minor":0},
    "runtime":{"kind":"executable","entry":"bin/reader","platform":"macos","arch":"arm64"},
    "permissions":["extension.page"],"contributes":{"pages":[{"id":"home","title":"阅读"}]}}
    """
    let manifest = try PluginManifest(data: Data(declaration.utf8))
    var plugin = InstalledPlugin(manifest: manifest, revision: UUID(), enabled: true, server: "", grants: [])
    model.updatePlugins([plugin])
    #expect(view.widgets.last == .plugin(plugin.id))
    #expect(view.widgets.last?.title(plugins: model.installedPlugins) == "阅读")
    plugin.enabled = false
    model.updatePlugins([plugin])
    #expect(view.widgets == DashboardWidget.builtins)
}

@Test func dashboardLayoutRestoresOrderVisibilityAndPluginWidths() throws {
    let plugin = DashboardWidget.plugin("dev.example.reader")
    let widgets: [DashboardWidget] = [.schedule, .notes, .bookmarks, plugin]
    var layout = DashboardLayout()
    layout.hidden.insert(.notes)
    layout.move(plugin, to: .schedule, in: widgets)
    layout.resize(plugin, to: 6)
    layout.resize(plugin, to: 13)
    layout.resize(.schedule, to: 4)
    layout.resize(.schedule, to: 3)
    var restored = DashboardLayout.restore(try JSONEncoder().encode(layout))
    #expect(restored.visible(in: widgets) == [plugin, .schedule, .bookmarks])
    #expect(restored.span(plugin, width: 960) == 6)
    #expect(restored.span(.schedule, width: 960) == 4)
    #expect(restored.span(.schedule, width: 761) == 12)
    #expect(restored.span(.schedule, width: 762) == 4)
    let offline: [DashboardWidget] = [.schedule, .notes, .bookmarks]
    #expect(restored.visible(in: offline) == [.schedule, .bookmarks])
    restored.move(.schedule, to: .bookmarks, in: offline)
    restored.hidden.remove(.notes)
    #expect(restored.visible(in: widgets) == [plugin, .notes, .bookmarks, .schedule])
    restored.hidden = Set(widgets)
    #expect(DashboardGrid.rows(widgets, layout: restored, width: 960).isEmpty)
    #expect(DashboardLayout.restore(Data([0xff])) == DashboardLayout())
}

@Test func dashboardReflowsWithoutExceedingTwelveColumns() {
    let widgets = DashboardWidget.builtins
    var layout = DashboardLayout()
    for width: CGFloat in [506, 612, 726, 800, 831, 936, 1352] {
        let rows = DashboardGrid.rows(widgets, layout: layout, width: width)
        #expect(rows.flatMap(\.cells).map(\.id) == widgets)
        for row in rows {
            #expect(row.cells.reduce(0) { $0 + $1.span } == 12)
            let gaps = CGFloat(row.cells.count - 1) * DashboardGrid.gap
            #expect(abs(row.cells.reduce(gaps) { $0 + $1.width } - width) < 0.01)
        }
    }
    layout.resize(.notes, to: 9)
    layout.resize(.projects, to: 8)
    layout.resize(.schedule, to: 9)
    #expect(layout.span(.schedule, width: 400) == 9)
    #expect(layout.span(.schedule, width: 936) == 9)
    layout.resize(.schedule, to: 6)
    #expect(layout.span(.schedule, width: 506) == 6)
    #expect(layout.span(.schedule, width: 726) == 6)
    for width in stride(from: CGFloat(350), through: 1800, by: 13) {
        let rows = DashboardGrid.rows(widgets, layout: layout, width: width)
        #expect(rows.flatMap(\.cells).map(\.id) == widgets)
        for row in rows {
            #expect(row.cells.reduce(0) { $0 + $1.span } <= 12)
            let gaps = CGFloat(row.cells.count - 1) * DashboardGrid.gap
            #expect(row.cells.reduce(gaps) { $0 + $1.width } <= width + 0.01)
        }
    }
}

@Test func dashboardResizeSnapsToIndividualColumnsAndRespectsMinimums() throws {
    let width: CGFloat = 948
    let rows = DashboardGrid.rows([.notes, .projects, .bookmarks], layout: DashboardLayout(), width: width)
    let cell = try #require(rows.first?.cells.first)
    #expect(DashboardGrid.resizedSpan(cell, translation: 39, width: width) == 4)
    #expect(DashboardGrid.resizedSpan(cell, translation: 41, width: width) == 5)
    #expect(DashboardGrid.resizedSpan(cell, translation: 900, width: width) == 12)
    #expect(DashboardGrid.resizedSpan(cell, translation: -900, width: width) == 4)
    var layout = DashboardLayout()
    layout.resize(.notes, to: 5)
    let restored = DashboardLayout.restore(try JSONEncoder().encode(layout))
    let resized = DashboardGrid.rows([.notes, .projects, .bookmarks], layout: restored, width: width)
    #expect(resized.map { $0.cells.map(\.span) } == [[5, 4], [4]])
    #expect(restored.span(.notes, width: 400) == 12)
    #expect(restored.span(.notes, width: width) == 5)
    let compact = DashboardGrid.rows([.schedule], layout: restored, width: 506)
    let schedule = try #require(compact.first?.cells.first)
    #expect(DashboardGrid.resizedSpan(schedule, translation: -900, width: 506) == 6)
    #expect(DashboardGrid.resizedSpan(schedule, translation: -900, width: 762) == 4)
}

@Test func dashboardDropUsesTheIndicatedSideAndGapsInBothDirections() throws {
    let widgets: [DashboardWidget] = [.notes, .projects, .bookmarks, .worldClock, .sticky]
    let rows = DashboardGrid.rows(widgets, layout: DashboardLayout(), width: 948)
    let grid = DashboardPlacement(rows, width: 948)
    let clock = grid.tiles[3].frame
    let sticky = grid.tiles[4].frame
    func moved(_ widget: DashboardWidget, _ x: CGFloat, _ y: CGFloat) -> [DashboardWidget] {
        var layout = DashboardLayout()
        if let drop = grid.insertion(at: CGPoint(x: x, y: y), moving: widget) {
            layout.move(widget, to: grid.tiles[drop.index].id, in: widgets)
        }
        return layout.visible(in: widgets)
    }
    #expect(moved(.sticky, 330, 20) == [.notes, .sticky, .projects, .bookmarks, .worldClock])
    #expect(moved(.sticky, 590, 20) == [.notes, .projects, .sticky, .bookmarks, .worldClock])
    #expect(moved(.notes, 634, 20) == [.projects, .notes, .bookmarks, .worldClock, .sticky])
    #expect(moved(.notes, 400, clock.minY - 5) == [.projects, .bookmarks, .notes, .worldClock, .sticky])
    #expect(moved(.notes, 25, clock.maxY - 10) == [.projects, .bookmarks, .worldClock, .notes, .sticky])
    #expect(moved(.notes, 100, grid.height + 2).last == .notes)
    #expect(moved(.notes, 750, sticky.midY).last == .notes)
    #expect(moved(.sticky, 300, -5).first == .sticky)
    #expect(moved(.notes, 10, 10) == widgets)
    #expect(moved(.notes, -50, 120) == widgets)
    #expect(DashboardPlacement([], width: 250).insertion(at: .zero, moving: .notes) == nil)
}

@Test func dashboardPlacementTracksLiveCardsAndJoinedMetrics() throws {
    for width: CGFloat in [400, 506, 608, 726, 948, 1280] {
        var layout = DashboardLayout()
        layout.resize(.worldClock, to: 6)
        let rows = DashboardGrid.rows(DashboardWidget.builtins, layout: layout, width: width)
        let grid = DashboardPlacement(rows, width: width)
        #expect(grid.tiles.map(\.id) == DashboardWidget.builtins)
        for tile in grid.tiles {
            #expect(tile.frame.maxX <= width + 0.01)
            #expect(tile.frame.maxY <= grid.height + 0.01)
            #expect(!grid.tiles.contains { $0.id != tile.id && $0.frame.intersects(tile.frame) })
        }
        let first = try #require(grid.tiles.first)
        let next = grid.tiles[1]
        #expect(first.joinedRight && next.joinedLeft)
        #expect(first.frame.maxX == next.frame.minX)
        let marker = grid.insertion(at: CGPoint(x: first.frame.maxX, y: first.frame.midY), moving: .sticky)
        #expect(marker?.marker.minX == first.frame.maxX)
    }
}

@Test @MainActor func dashboardDragCommitsOnlyOnReleaseAndCanCancel() throws {
    _ = NSApplication.shared
    let surface = RecallDragArea.Surface(frame: CGRect(x: 0, y: 0, width: 18, height: 88))
    let window = NSWindow(contentRect: surface.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = surface
    defer { window.contentView = nil }
    surface.mode = .resize
    var preview: CGFloat?
    var commits = [CGFloat]()
    surface.action = { event in
        switch event {
        case .changed(_, let delta): preview = delta.width
        case .ended(_, let delta): commits.append(delta.width)
        case .cancelled: preview = nil
        }
    }
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 40), modifierFlags: [],
                                        timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                        eventNumber: 1, clickCount: 1, pressure: 1))
    }
    surface.mouseDown(with: try mouse(.leftMouseDown, 8))
    surface.mouseDragged(with: try mouse(.leftMouseDragged, 10))
    #expect(preview == nil)
    surface.mouseDragged(with: try mouse(.leftMouseDragged, 88))
    #expect(preview == 80)
    #expect(commits.isEmpty)
    surface.cancelOperation(nil)
    surface.mouseUp(with: try mouse(.leftMouseUp, 88))
    #expect(preview == nil)
    #expect(commits.isEmpty)
    surface.mouseDown(with: try mouse(.leftMouseDown, 9))
    surface.mouseDragged(with: try mouse(.leftMouseDragged, 89))
    surface.mouseUp(with: try mouse(.leftMouseUp, 169))
    #expect(commits == [160])
}

@Test @MainActor func dashboardScheduleKeepsResizeHandleAcrossLayoutChange() throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var layout = DashboardLayout()
    layout.hidden = Set(DashboardWidget.builtins).subtracting([.schedule])
    defaults.set(try JSONEncoder().encode(layout), forKey: DashboardLayout.preference)
    let model = Workbench(try Composition.assemble(Composition.builtins, file: nil), defaults: defaults)
    let size = CGSize(width: 980, height: 650)
    let metrics = Metrics(size: size)
    let width = size.width - 2 * metrics.inset
    let dashboard = DashboardView(model: model, metrics: metrics, quickEntry: EmptyView())
        .frame(width: size.width, height: size.height).defaultAppStorage(defaults)
    let host = NSHostingView(rootView: dashboard)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    func handle(in view: NSView) -> RecallDragArea.Surface? {
        if let surface = view as? RecallDragArea.Surface, surface.mode == .resize { return surface }
        for child in view.subviews {
            if let surface = handle(in: child) { return surface }
        }
        return nil
    }
    host.layoutSubtreeIfNeeded()
    let edge = try #require(handle(in: host))
    let origin = edge.convert(CGPoint(x: 6, y: 90), to: nil)
    func mouse(_ type: NSEvent.EventType, offset: CGFloat) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: origin.x + offset, y: origin.y),
                                        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    edge.mouseDown(with: try mouse(.leftMouseDown, offset: 0))
    edge.mouseDragged(with: try mouse(.leftMouseDragged, offset: -160))
    host.layoutSubtreeIfNeeded()
    #expect(handle(in: host) === edge)
    let preview = try #require(defaults.data(forKey: DashboardLayout.preference))
    #expect(DashboardLayout.restore(preview) == layout)
    edge.mouseUp(with: try mouse(.leftMouseUp, offset: -320))
    let saved = try #require(defaults.data(forKey: DashboardLayout.preference))
    #expect(DashboardLayout.restore(saved).span(.schedule, width: width) == 4)
}

@Test func dashboardScheduleLunarCaptionsFollowLocalDaysAndLeapMonths() throws {
    let english = AppLanguage.current == .english
    for (day, caption, label, englishCaption, englishLabel) in [
        ("2024-02-09", "三十", "农历腊月三十", "30", "Lunar Month 12, 30"),
        ("2024-02-10", "正月", "农历正月初一", "Month 1", "Lunar Month 1, 1"),
        ("2024-02-24", "十五", "农历正月十五", "15", "Lunar Month 1, 15"),
        ("2025-07-25", "闰六月", "农历闰六月初一", "Leap Month 6", "Lunar Leap Month 6, 1"),
        ("2025-08-01", "初八", "农历闰六月初八", "8", "Lunar Leap Month 6, 8")
    ] {
        let date = try #require(LocalDay.date(day))
        let lunar = try #require(LunarDate(date))
        #expect(lunar.caption == (english ? englishCaption : caption))
        #expect(lunar.label == (english ? englishLabel : label))
    }
}

@Test func dashboardScheduleUsesWholeWeeksAndLocalCalendarBoundaries() throws {
    let june = ScheduleMonth(try #require(LocalDay.date("2026-06-10")))
    #expect(june.days.map(LocalDay.key).first == "2026-05-31")
    #expect(june.days.map(LocalDay.key).last == "2026-07-04")
    let leap = ScheduleMonth(try #require(LocalDay.date("2024-01-31")))
    #expect(leap.shifted(months: 1).map(LocalDay.key) == "2024-02-29")
    #expect(leap.shifted(months: -1).map(LocalDay.key) == "2023-12-31")
    let sixWeeks = ScheduleMonth(try #require(LocalDay.date("2026-08-01")))
    #expect(sixWeeks.days.count == 42)
}

@Test @MainActor func dashboardPomodoroFitsDefaultAndResizedCards() throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    var layout = DashboardLayout()
    let widgets = DashboardWidget.builtins
    #expect(widgets.count(where: { $0 == .pomodoro }) == 1)
    for size in [CGSize(width: 760, height: 540), CGSize(width: 1015, height: 800), CGSize(width: 1280, height: 800)] {
        let metrics = Metrics(size: size)
        let width = metrics.mainWidth - 2 * metrics.inset
        let rows = DashboardGrid.rows(widgets, layout: layout, width: width)
        let row = try #require(rows.first { $0.id == .pomodoro })
        let cell = try #require(row.cells.first)
        #expect(cell.span == 12)
        let widget = DashboardPomodoro(model: model, today: LocalDay.key(),
                                       size: CGSize(width: cell.width, height: row.height(for: cell)))
        let size = NSHostingView(rootView: widget.fixedSize().recallAppearance()).fittingSize
        #expect(size.width <= cell.width)
        #expect(size.height <= row.height(for: cell))
    }
    layout.resize(.pomodoro, to: 4)
    layout.move(.pomodoro, to: .notes, in: widgets)
    let restored = DashboardLayout.restore(try JSONEncoder().encode(layout))
    #expect(restored.visible(in: widgets) == layout.visible(in: widgets))
    let rows = DashboardGrid.rows(widgets, layout: restored, width: 762)
    let row = try #require(rows.first { $0.cells.contains { $0.id == .pomodoro } })
    let cell = try #require(row.cells.first { $0.id == .pomodoro })
    #expect(cell.width == 246)
    let widget = DashboardPomodoro(model: model, today: LocalDay.key(),
                                   size: CGSize(width: cell.width, height: row.height(for: cell)))
    let size = NSHostingView(rootView: widget.fixedSize().recallAppearance()).fittingSize
    #expect(size.width <= cell.width)
    #expect(size.height <= row.height(for: cell))
    layout.hidden.insert(.pomodoro)
    #expect(!DashboardLayout.restore(try JSONEncoder().encode(layout)).visible(in: widgets).contains(.pomodoro))
}

@Test @MainActor func dashboardTimerFitsBothLayoutsAndNotifiesOnceAfterReopening() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let tools = DashboardTools(defaults: defaults)
    tools.updateTimer(.configure(15))
    tools.updateTimer(.start, at: Date.now.addingTimeInterval(-30))
    let model = Workbench(try Composition.assemble(Composition.builtins, file: nil), defaults: defaults)
    await model.waitForTimer()
    #expect(model.notice == L10n.text("倒计时结束"))
    model.notice = nil
    await model.waitForTimer()
    #expect(model.notice == nil)
    for width: CGFloat in [246, DashboardGrid.inlineTimerWidth] {
        let inline = width >= DashboardGrid.inlineTimerWidth
        let card = DashboardTimer(model: model, inline: inline).fixedSize().recallAppearance()
        let size = NSHostingView(rootView: card).fittingSize
        #expect(size.width <= width)
        let height: CGFloat = inline ? DashboardTheme.inlineTimerHeight : 240
        #expect(size.height <= height)
    }
}

@Test @MainActor func dashboardTimersUseTheHeightOfTheirRow() throws {
    let model = Workbench(try Composition.assemble(Composition.builtins, file: nil))
    var layout = DashboardLayout()
    let width: CGFloat = 1100
    func timer(in widgets: [DashboardWidget]) throws -> DashboardPomodoro {
        let rows = DashboardGrid.rows(widgets, layout: layout, width: width)
        let tile = try #require(DashboardPlacement(rows, width: width).tiles.first)
        return DashboardPomodoro(model: model, today: LocalDay.key(), size: tile.frame.size)
    }
    #expect(try timer(in: [.pomodoro]).arrangement == .inline)
    layout.resize(.pomodoro, to: 8)
    layout.resize(.worldClock, to: 4)
    let wide = try timer(in: [.pomodoro, .worldClock])
    #expect(wide.size.width.rounded() == 729)
    #expect(wide.size.height == 268)
    #expect(wide.arrangement == .split)
    layout.resize(.pomodoro, to: 4)
    layout.resize(.schedule, to: 4)
    #expect(try timer(in: [.pomodoro, .worldClock]).arrangement == .compact)
    #expect(try timer(in: [.pomodoro, .worldClock, .schedule]).arrangement == .stacked)
}

@Test func dashboardWorldClockFitsFourCitiesAcrossCardSizes() {
    let small = ClockLayout(area: CGSize(width: 214, height: 200), count: 4)
    #expect(!small.grid)
    #expect(small.rowHeight * 4 <= 200)
    let tall = ClockLayout(area: CGSize(width: 214, height: 456), count: 4)
    #expect(tall.grid && tall.columns == 2)
    #expect(tall.rowHeight * 2 <= 456)
    #expect(tall.diameter > small.diameter && tall.diameter <= 107)
    let wide = ClockLayout(area: CGSize(width: 740, height: 158), count: 4)
    #expect(wide.grid && wide.columns == 4)
    #expect(wide.diameter + DashboardTheme.clockCaptionHeight <= wide.rowHeight)
    let pair = ClockLayout(area: CGSize(width: 304, height: 200), count: 2)
    #expect(pair.grid && pair.columns == 2)
}

@Test @MainActor func dashboardPomodoroSurvivesNavigationPauseAndRestart() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let start = Date.now.addingTimeInterval(-3600)
    let model = Workbench(workspace, defaults: defaults)
    model.updatePomodoro(.start, at: start)
    model.select(try #require(workspace.feature(.notes)), grouped: false)
    model.updatePomodoro(.select(.shortBreak), at: start)
    #expect(model.pomodoro.deadline == start.addingTimeInterval(1500))
    model.updatePomodoro(.pause, at: start.addingTimeInterval(60.25))
    let paused = Workbench(workspace, defaults: defaults)
    #expect(paused.pomodoro.remaining(at: start.addingTimeInterval(1800)) == 1439.75)
    paused.updatePomodoro(.start, at: start.addingTimeInterval(1800))
    let end = try #require(paused.pomodoro.deadline)
    #expect(end == start.addingTimeInterval(3239.75))
    var sounds = [RecallSound]()
    defaults.set(true, forKey: WorkspacePreferences.soundsKey)
    let reopened = Workbench(workspace, defaults: defaults, playSound: { sounds.append($0) })
    #expect(reopened.pomodoro.deadline == end)
    await reopened.waitForPomodoro()
    reopened.updatePomodoro(.checkDeadline, at: end)
    #expect(reopened.pomodoro.status == .ready)
    #expect(reopened.pomodoro.phase == .shortBreak)
    #expect(reopened.pomodoro.count(on: LocalDay.key(end)) == 1)
    #expect(sounds == [.completion])
    #expect(reopened.notice?.contains(L10n.text("短休")) == true)
    #expect(Workbench(workspace, defaults: defaults).pomodoro == reopened.pomodoro)
}

@Test @MainActor func dashboardPomodoroCountsOnlyFinishedFocusRounds() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace, defaults: defaults)
    var now = try #require(LocalDay.date("2026-06-10"))
    model.updatePomodoro(.start, at: now)
    model.updatePomodoro(.reset, at: now.addingTimeInterval(10))
    now.addTimeInterval(1500)
    model.updatePomodoro(.checkDeadline, at: now)
    #expect(model.pomodoro.remaining(at: now) == 1500)
    #expect(model.pomodoro.count(on: LocalDay.key(now)) == 0)
    for round in 1...4 {
        model.updatePomodoro(.start, at: now)
        now.addTimeInterval(1500)
        model.updatePomodoro(.pause, at: now)
        #expect(model.pomodoro.phase == (round == 4 ? .longBreak : .shortBreak))
        #expect(model.pomodoro.remaining(at: now) == (round == 4 ? 900 : 300))
        model.updatePomodoro(.start, at: now)
        now.addTimeInterval(round == 4 ? 900 : 300)
        model.updatePomodoro(.checkDeadline, at: now)
        #expect(model.pomodoro.phase == .focus)
        #expect(model.pomodoro.status == .ready)
        #expect(model.pomodoro.count(on: LocalDay.key(now)) == round)
    }
    #expect(model.pomodoro.count(on: "2026-06-11") == 0)
}

@Test @MainActor func dashboardScheduleSavesSelectedDayAndGroupsOriginalTasks() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let board = try #require(workspace.feature(.board))
    let tasks = try #require(workspace.feature(.tasks))
    let model = Workbench(workspace)
    model.select(board, grouped: false)
    await model.load(model.request)
    #expect(!model.emptyPage)
    let day = "2026-06-10"
    let date = try #require(LocalDay.date(day))
    model.create(.tasks, day: day)
    guard case .edit(var draft) = model.sheet else {
        Issue.record("日程未打开待办编辑器")
        return
    }
    #expect(draft.values["day"] == day)
    draft.values["title"] = "校对手册"
    let saved = try await workspace.save(draft)
    model.didSave(saved)
    #expect(model.route.detail == nil)
    #expect(model.route.dashboardDay.map(LocalDay.key) ?? LocalDay.key() == day)
    let old = try await workspace.save(tasks.draft(text: "确认封面", day: "2026-06-09"))
    let completed = try await workspace.save(tasks.draft(text: "选题", day: day))
    let done = try await workspace.save(completed.changingStage(to: .completed))
    _ = try await workspace.save(tasks.draft(text: "备选", day: ""))
    _ = try await workspace.save(tasks.draft(text: "校订", day: "2026-06-12"))
    await model.load(model.request)
    let data = DashboardData(model: model, now: date)
    #expect(data.overdue == [old])
    #expect(data.pending == [saved])
    #expect(data.stageCounts == [.waiting: 4, .completed: 1])
    let agenda = try #require(data.byDay[day])
    #expect(agenda.filter(DashboardSchedule.Filter.open.includes) == [saved])
    #expect(agenda.filter(DashboardSchedule.Filter.done.includes) == [done])
    #expect(agenda.filter(DashboardSchedule.Filter.all.includes) == [saved, done])
    model.open(saved)
    model.back()
    #expect(model.route.dashboardDay.map(LocalDay.key) ?? LocalDay.key() == day)
}
