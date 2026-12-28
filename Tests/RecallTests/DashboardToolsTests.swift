import Foundation
import Testing
import RecallContracts
@testable import RecallDesignSystem

@Suite @MainActor
struct DashboardToolsTests {
    private func withDefaults(_ test: (UserDefaults) throws -> Void) throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try test(defaults)
    }

    @Test func dashboardCountdownUsesCalendarDaysAndRestoresEdits() throws {
        try withDefaults { defaults in
            let tools = DashboardTools(defaults: defaults)
            let today = "2024-02-28"
            for item in tools.countdowns(on: today) { tools.removeCountdown(item.id) }
            let launch = Countdown(title: " 开学 ", day: "2024-03-01")
            let past = Countdown(title: "报名", day: "2023-12-31")
            let due = Countdown(title: "复查", day: today)
            for item in [launch, past, due, Countdown(title: "无效", day: "2024-02-30")] { tools.save(item) }
            let loaded = DashboardTools(defaults: defaults)
            #expect(loaded.countdowns(on: today).map(\.title) == ["复查", "开学", "报名"])
            #expect(launch.distance(from: today) == 2)
            #expect(due.distance(from: today) == 0)
            #expect(past.distance(from: "2024-01-01") == -1)
            loaded.save(Countdown(id: launch.id, title: "春季开学", day: "2024-02-29"))
            loaded.removeCountdown(past.id)
            #expect(DashboardTools(defaults: defaults).countdowns(on: today).map(\.title) == ["复查", "春季开学"])
        }
    }

    @Test func dashboardTimerRestoresPauseAndSettlesOnceAfterRestart() throws {
        try withDefaults { defaults in
            let tools = DashboardTools(defaults: defaults)
            let start = Date(timeIntervalSince1970: 100)
            tools.updateTimer(.configure(0))
            tools.updateTimer(.configure(86400))
            #expect(tools.timer.duration == 300)
            tools.updateTimer(.configure(75))
            tools.updateTimer(.start, at: start)
            tools.updateTimer(.configure(12), at: start)
            tools.updateTimer(.pause, at: start.addingTimeInterval(12.5))
            let reopened = DashboardTools(defaults: defaults)
            #expect(reopened.timer.remaining(at: .now) == 62.5)
            reopened.updateTimer(.start, at: start.addingTimeInterval(200))
            let end = start.addingTimeInterval(262.5)
            let running = DashboardTools(defaults: defaults)
            #expect(running.timer.deadline == end)
            #expect(running.updateTimer(.checkDeadline, at: end))
            #expect(!running.updateTimer(.checkDeadline, at: end))
            #expect(running.timer.status == .finished)
            running.updateTimer(.start, at: end)
            #expect(running.timer.deadline == end.addingTimeInterval(75))
            running.updateTimer(.reset, at: end)
            #expect(running.timer.status == .ready)
            reopened.updateTimer(.reset, at: start)
            #expect(reopened.failure != nil)
            #expect(DashboardTools(defaults: defaults).timer == running.timer)
        }
    }

    @Test func dashboardHabitsBackfillUndoAndRenameKeepHistory() throws {
        try withDefaults { defaults in
            let tools = DashboardTools(defaults: defaults)
            let first = UUID()
            let other = UUID()
            tools.saveHabit(id: first, title: "晨读")
            tools.saveHabit(id: other, title: "晨读")
            let days = Habit.recentDays(ending: "2026-01-01", count: 7)
            #expect(days.first == "2025-12-26")
            for day in days { tools.check(first, on: day, done: true) }
            tools.check(first, on: "2026-01-01", done: true)
            tools.saveHabit(id: first, title: "每天阅读")
            let loaded = DashboardTools(defaults: defaults)
            let habit = try #require(loaded.habits.first)
            #expect(habit.title == "每天阅读")
            #expect(habit.days.count == 7)
            #expect(habit.streak(on: "2026-01-01") == 7)
            #expect(habit.streak(on: "2026-01-02") == 7)
            #expect(habit.streak(on: "2026-01-03") == 0)
            loaded.check(first, on: "2025-12-31", done: false)
            #expect(loaded.habits.first?.streak(on: "2026-01-01") == 1)
            loaded.removeHabit(first)
            #expect(DashboardTools(defaults: defaults).habits == [Habit(id: other, title: "晨读")])
        }
    }

    @Test func dashboardStickyNotesAreIndependentAndKeepUnsavedInput() throws {
        try withDefaults { defaults in
            let tools = DashboardTools(defaults: defaults)
            let first = try #require(tools.notes.first?.id)
            let text = "中文草稿🌱\n\n  继续记录\n"
            tools.writeNote(first, text: text)
            tools.addNote()
            let second = try #require(tools.notes.first?.id)
            tools.writeNote(second, text: "新一张")
            tools.selectNote(first)
            let loaded = DashboardTools(defaults: defaults)
            #expect(loaded.selectedNote == first)
            #expect(loaded.notes.map(\.text) == ["新一张", text])
            loaded.removeNote(second)
            loaded.writeNote(second, text: "迟到写入")
            #expect(loaded.notes.map(\.text) == [text])
            tools.writeNote(first, text: "旧窗口的输入")
            #expect(tools.failure != nil)
            #expect(tools.noteText(first) == "旧窗口的输入")
            #expect(DashboardTools(defaults: defaults).notes == loaded.notes)
            loaded.removeNote(first)
            #expect(loaded.notes.count == 1)
            #expect(loaded.notes.first?.text == "")
        }
    }

    @Test func dashboardCorruptedPreferencesNeverReplaceExistingData() throws {
        try withDefaults { defaults in
            let original = Data([0xff])
            defaults.set(original, forKey: DashboardTools.key)
            let tools = DashboardTools(defaults: defaults)
            tools.addNote()
            tools.saveHabit(id: UUID(), title: "散步")
            #expect(tools.failure != nil)
            #expect(defaults.data(forKey: DashboardTools.key) == original)
        }
    }

    @Test func dashboardWorldClockSupportsChineseSearchAndRestoresCities() throws {
        try withDefaults { defaults in
            let tools = DashboardTools(defaults: defaults)
            tools.removeCity("Asia/Shanghai")
            let choices = WorldClock.choices(excluding: tools.cities)
            #expect(choices.contains { $0.value == "Asia/Shanghai" && $0.title.contains(L10n.text("北京")) })
            #expect(!choices.contains { $0.value == "Europe/London" })
            tools.addCity("Asia/Kathmandu")
            tools.addCity("Asia/Kathmandu")
            tools.addCity("Unknown/Zone")
            #expect(DashboardTools(defaults: defaults).cities == [
                "Asia/Tokyo", "Europe/London", "America/New_York", "Asia/Kathmandu"
            ])
        }
    }

    @Test func dashboardTimeZonesHandleDayBoundariesDaylightSavingAndFractionalOffsets() throws {
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let paris = try #require(TimeZone(identifier: "Europe/Paris"))
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let nepal = try #require(TimeZone(identifier: "Asia/Kathmandu"))
        let start = try #require(ISO8601DateFormatter().date(from: "2025-03-09T04:30:00Z"))
        let morning = WorldClock(zone: newYork, now: start, local: utc)
        #expect(morning.time == "23:30")
        #expect(morning.dateLabel == L10n.text("昨天"))
        #expect(morning.offset == "UTC−5")
        #expect(WorldClock(zone: nepal, now: start, local: utc).offset == "UTC+5:45")
        let later = start.addingTimeInterval(12 * 3600)
        #expect(WorldClock(zone: tokyo, now: later, local: utc).dateLabel == L10n.text("明天"))
        #expect(WorldClock(zone: newYork, now: later, local: utc).offset == "UTC−4")
        #expect(morning.hourAngle == 345)
        #expect(morning.minuteAngle == 180)
        #expect(!morning.daytime)
        #expect(morning.difference == (AppLanguage.current == .english ? "Behind 5 h" : "慢 5 小时"))
        let afternoon = WorldClock(zone: paris, now: later, local: newYork)
        #expect(afternoon.daytime)
        #expect(afternoon.difference == (AppLanguage.current == .english ? "Ahead 5 h" : "快 5 小时"))
        #expect(WorldClock(zone: nepal, now: later, local: utc).difference == (AppLanguage.current == .english ? "Ahead 5 h 45 min" : "快 5 小时 45 分"))
        #expect(WorldClock(zone: tokyo, now: later, local: tokyo).difference == L10n.text("与本地相同"))
    }

    @Test func dashboardOlderLayoutsGainNewToolsAndKeepUserChoices() throws {
        let old: [DashboardWidget] = [.dueCount, .noteCount, .schedule, .notes]
        var layout = DashboardLayout()
        layout.move(.notes, to: .dueCount, in: old)
        layout.hidden.insert(.noteCount)
        layout.resize(.schedule, to: 9)
        let restored = DashboardLayout.restore(try JSONEncoder().encode(layout))
        let visible = restored.visible(in: DashboardWidget.builtins)
        let settings = SettingsPage(id: .module(.board), title: "看板", glyph: "LayoutDashboard", keywords: "")
        #expect(visible.prefix(3) == [.notes, .dueCount, .schedule])
        #expect(!visible.contains(.noteCount))
        #expect(restored.span(.schedule, width: 960) == 9)
        for widget in [DashboardWidget.countdown, .timer, .sticky, .habits, .worldClock] {
            #expect(visible.count { $0 == widget } == 1)
            let title = widget.title(plugins: [])
            #expect(settings.matches(title))
            #expect(settings.destination(for: title) == .widgets)
        }
    }
}
