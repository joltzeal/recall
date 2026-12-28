import Foundation
import SwiftUI
import RecallContracts

struct Countdown: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var day: String

    init(id: UUID = UUID(), title: String, day: String) {
        self.id = id
        self.title = title
        self.day = day
    }

    func distance(from today: String) -> Int? {
        guard let start = LocalDay.date(today), let end = LocalDay.date(day) else { return nil }
        return Calendar(identifier: .gregorian).dateComponents([.day], from: start, to: end).day
    }
}

struct Habit: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var days: Set<String> = []

    init(id: UUID = UUID(), title: String) {
        self.id = id
        self.title = title
    }

    static func recentDays(ending today: String, count: Int) -> [String] {
        guard let end = LocalDay.date(today) else { return [] }
        let calendar = Calendar(identifier: .gregorian)
        return (0..<count).reversed().compactMap {
            calendar.date(byAdding: .day, value: -$0, to: end).map(LocalDay.key)
        }
    }

    func streak(on today: String) -> Int {
        guard var date = LocalDay.date(today) else { return 0 }
        let calendar = Calendar(identifier: .gregorian)
        var count = days.contains(today) ? 1 : 0
        while let previous = calendar.date(byAdding: .day, value: -1, to: date),
              days.contains(LocalDay.key(previous)) {
            count += 1
            date = previous
        }
        return count
    }
}

struct StickyNote: Codable, Identifiable, Equatable {
    var id = UUID()
    var text = ""
}

@MainActor @Observable
final class DashboardTools {
    private struct State: Codable {
        var timer: CountdownTimer?
        var countdowns: [Countdown] = {
            let nextYear = Calendar(identifier: .gregorian).component(.year, from: Date.now) + 1
            return [Countdown(title: L10n.text("元旦"), day: "\(nextYear)-01-01")]
        }()
        var habits = [Habit]()
        var notes = [StickyNote()]
        var selectedNote: UUID?
        var cities = ["Asia/Shanghai", "Asia/Tokyo", "Europe/London", "America/New_York"]
    }

    static let key = "recall.dashboard.tools.v1"
    private let defaults: UserDefaults
    private var state: State
    private var snapshot: Data?
    private var unsavedText = [UUID: String]()
    private(set) var failure: String?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key)
        snapshot = saved
        if let saved {
            do {
                state = try JSONDecoder().decode(State.self, from: saved)
            } catch {
                state = State()
                failure = L10n.text("读取小工具失败，已保留原数据。")
            }
        } else {
            state = State()
        }
    }

    var timer: CountdownTimer { state.timer ?? CountdownTimer() }

    @discardableResult
    func updateTimer(_ action: CountdownTimer.Action, at now: Date = .now) -> Bool {
        var next = timer
        let finished = next.apply(action, at: now)
        guard next != timer else { return false }
        update { $0.timer = next }
        return finished && failure == nil
    }

    var habits: [Habit] { state.habits }
    var notes: [StickyNote] { state.notes }
    var selectedNote: UUID? { state.selectedNote }
    var cities: [String] { state.cities }

    func countdowns(on today: String) -> [Countdown] {
        let ordered = state.countdowns.sorted { $0.day < $1.day }
        return ordered.filter { $0.day >= today } + ordered.filter { $0.day < today }.reversed()
    }

    private func update(_ change: (inout State) -> Void) {
        guard failure == nil else { return }
        guard defaults.data(forKey: Self.key) == snapshot else {
            failure = L10n.text("小工具已在其他窗口更新，请重启 Recall 后重试。")
            return
        }
        var next = state
        change(&next)
        do {
            let data = try JSONEncoder().encode(next)
            defaults.set(data, forKey: Self.key)
            snapshot = data
            state = next
        } catch {
            failure = L10n.text("小工具保存失败，请复制输入后重启 Recall。")
        }
    }

    func save(_ item: Countdown) {
        var entry = item
        entry.title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entry.title.isEmpty, LocalDay.date(entry.day) != nil else { return }
        update { state in
            if let i = state.countdowns.firstIndex(where: { $0.id == entry.id }) {
                state.countdowns[i] = entry
            } else {
                state.countdowns.append(entry)
            }
        }
    }

    func removeCountdown(_ id: UUID) {
        update { $0.countdowns.removeAll { $0.id == id } }
    }

    func saveHabit(id: UUID, title: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        update { state in
            if let i = state.habits.firstIndex(where: { $0.id == id }) {
                state.habits[i].title = name
            } else {
                state.habits.append(Habit(id: id, title: name))
            }
        }
    }

    func removeHabit(_ id: UUID) {
        update { $0.habits.removeAll { $0.id == id } }
    }

    func check(_ id: UUID, on day: String, done: Bool) {
        guard LocalDay.date(day) != nil else { return }
        update { state in
            guard let i = state.habits.firstIndex(where: { $0.id == id }) else { return }
            if done { state.habits[i].days.insert(day) }
            else { state.habits[i].days.remove(day) }
        }
    }

    func addNote() {
        update { state in
            let note = StickyNote()
            state.notes.insert(note, at: 0)
            state.selectedNote = note.id
        }
    }

    func selectNote(_ id: UUID) {
        guard notes.contains(where: { $0.id == id }) else { return }
        update { $0.selectedNote = id }
    }

    func noteText(_ id: UUID) -> String {
        unsavedText[id] ?? state.notes.first { $0.id == id }?.text ?? ""
    }

    func writeNote(_ id: UUID, text: String) {
        guard let i = state.notes.firstIndex(where: { $0.id == id }) else { return }
        update { state in
            state.notes[i].text = text
        }
        if failure != nil { unsavedText[id] = text }
    }

    func removeNote(_ id: UUID) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        update { state in
            state.notes.remove(at: index)
            if state.notes.isEmpty { state.notes.append(StickyNote()) }
            if state.selectedNote == id {
                state.selectedNote = state.notes[min(index, state.notes.count - 1)].id
            }
        }
    }

    func addCity(_ zone: String) {
        guard TimeZone(identifier: zone) != nil, !cities.contains(zone) else { return }
        update { $0.cities.append(zone) }
    }

    func removeCity(_ zone: String) {
        update { $0.cities.removeAll { $0 == zone } }
    }
}
