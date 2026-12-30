import Foundation
import SwiftUI
import RecallContracts

extension EnvironmentValues {
    @Entry package var conversationCenter: ConversationCenter?
}

@MainActor @Observable
package final class ConversationCenter {
    enum Destination: Equatable { case tasks, task(RecordID) }
    typealias Style = RecallActivitySignal.Style
    package typealias QuickAction = (action: ShortcutAction, item: MenuBarPanel.Item)
    package var quickActions: [QuickAction] = []

    struct Preferences: Codable, Equatable {
        var enabled = false
        var hover = true
        var approvals = true
        var completions = true
        var followMinutes = 5
        var style = Style.pixel.rawValue
        // Missing in older preferences. Explicitly empty slots must stay empty.
        var buttonIDs: [UInt32?]?
    }

    private struct Receipt: Codable, Equatable {
        var event: String
        var seen: Bool
        var muted: Bool
        var arrived: Date
        var reminded = false
    }

    private let defaults: UserDefaults
    private let workspace: Workspace
    private let reader: any ConversationReading
    private let directory: any AgentDirectory
    private let openClient: @MainActor (AgentConversation) async throws -> Void
    private static let preferenceKey = "recall.conversations.preferences"
    private static let receiptKey = "recall.conversations.receipts"
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var hoverDelay: Task<Void, Never>?
    @ObservationIgnored private var bannerDelay: Task<Void, Never>?
    @ObservationIgnored private var approvals = [UUID: (turn: UUID, since: Date)]()
    @ObservationIgnored private var lastProbe = Date.distantPast
    @ObservationIgnored private var sources = Set<ConversationApp>()
    @ObservationIgnored private var projects = [WorkspaceRecord]()
    @ObservationIgnored private var projectNames = [String: String]()
    private var savedTasks = [String: RecordID]()
    var showsSessions = true
    private var receipts: [String: Receipt]
    private var pageVisible = false
    private var opening = Set<String>()
    private var saving = Set<String>()
    private var unavailable = Set<ConversationApp>()
    var hasRunningSession: Bool {
        sessions.contains { $0.phase == .running && !unavailable.contains($0.app) }
    }
    private var firstSnapshot = true
    private(set) var sessions = [AgentConversation]()
    private(set) var issue: String?
    private(set) var feedback: String?
    private(set) var islandFeedback: String?
    private(set) var loading = false
    private(set) var flash = Set<String>()
    var followingUp: Bool { flash.contains { receipts[$0]?.reminded == true } }
    private(set) var pinned = false
    private(set) var expanded = false
    var hoveredSessionID: String?
    var destination: Destination?
    var style: Style { Style(rawValue: preferences.style) ?? .pixel }
    package var showWorkspace: (() -> Void)?
    package var didSave: (() -> Void)?
    package var panelChanged: ((Bool) -> Void)?
    package var icon: ((ConversationApp) -> NSImage?)?
    private var icons = [ConversationApp: NSImage]()

    func iconImage(for app: ConversationApp) -> NSImage? {
        app == .dsh ? Glyph.dshImage : icons[app]
    }

    var preferences: Preferences {
        didSet {
            if let data = try? JSONEncoder().encode(preferences) {
                defaults.set(data, forKey: Self.preferenceKey)
            }
            if preferences.enabled != oldValue.enabled {
                if !preferences.enabled { collapse() }
                panelChanged?(preferences.enabled)
                updateMonitor()
            } else if oldValue.hover && !preferences.hover && !pinned {
                collapse()
            }
            if preferences.approvals != oldValue.approvals || preferences.completions != oldValue.completions {
                flash = flash.filter { id in sessions.contains { $0.id == id && alertsEnabled(for: $0) } }
            }
        }
    }

    package init?(workspace: Workspace, defaults: UserDefaults = .standard,
                  open: @escaping @MainActor (AgentConversation) async throws -> Void) {
        guard let reader = workspace.conversations, let directory = workspace.feature(.tools)?.agents else { return nil }
        self.workspace = workspace
        self.reader = reader
        self.directory = directory
        self.openClient = open
        self.defaults = defaults
        let decoder = JSONDecoder()
        preferences = defaults.data(forKey: Self.preferenceKey).flatMap {
            try? decoder.decode(Preferences.self, from: $0)
        } ?? Preferences()
        receipts = defaults.data(forKey: Self.receiptKey).flatMap {
            try? decoder.decode([String: Receipt].self, from: $0)
        } ?? [:]
    }

    deinit {
        monitor?.cancel()
        timeout?.cancel()
        hoverDelay?.cancel()
        bannerDelay?.cancel()
    }

    package func start() {
        panelChanged?(preferences.enabled)
        updateMonitor()
    }

    func page(_ visible: Bool) {
        pageVisible = visible
        updateMonitor()
    }

    private func updateMonitor() {
        guard preferences.enabled || pageVisible else {
            monitor?.cancel()
            monitor = nil
            unavailable = Set(ConversationApp.allCases)
            loading = false
            return
        }
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                await self?.refresh()
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    func refresh(force: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let now = Date()
            if force || now.timeIntervalSince(lastProbe) >= 30 {
                let records = try await workspace.feature(.projects)?.reader.list(query: "") ?? []
                let found = try await directory.entries(projects: records)
                try Task.checkCancellation()
                sources = Set(found.compactMap { entry in
                    guard entry.sources.contains(where: { $0 != .manual }) else { return nil }
                    return ConversationApp(rawValue: entry.id)
                })
                for source in sources where source != .dsh && (force || icons[source] == nil) {
                    icons[source] = icon?(source)
                }
                projects = records
                projectNames.removeAll()
                if let tasks = try? await workspace.feature(.tasks)?.reader.list(query: "") {
                    try Task.checkCancellation()
                    var links = [String: RecordID]()
                    for task in tasks {
                        if let item = AgentConversation.linked(to: task) { links[item.id] = task.id }
                    }
                    if savedTasks != links { savedTasks = links }
                }
                lastProbe = now
            }
            let snapshot = try await reader.snapshot(sources: sources, since: now.addingTimeInterval(-7 * 86400))
            try Task.checkCancellation()
            var next = snapshot.items
            next += sessions.filter { snapshot.unavailable.contains($0.app) }
            let unavailable = snapshot.unavailable.map(\.label).joined(separator: "、")
            issue = unavailable.isEmpty ? nil : L10n.text("暂时无法读取 %@ 的会话。", unavailable)
            let paths = Set(next.compactMap(\.directory)).subtracting(projectNames.keys)
            if !paths.isEmpty {
                let names = await Self.resolve(paths, projects: projects)
                try Task.checkCancellation()
                projectNames.merge(names) { _, new in new }
            }
            for index in next.indices {
                next[index].projectName = next[index].directory.flatMap { projectNames[$0] }
            }
            receive(next, now: now, unavailable: Set(snapshot.unavailable))
        } catch {
            if !Task.isCancelled {
                issue = L10n.text("会话读取失败，请重新检测工具。")
                unavailable = Set(ConversationApp.allCases)
                dismissPreview()
            }
        }
    }

    nonisolated private static func resolve(_ paths: Set<String>, projects: [WorkspaceRecord]) async -> [String: String] {
        var names = [String: String]()
        for path in paths {
            if Task.isCancelled { break }
            names[path] = (try? ProjectLocation.match(path, in: projects))?.title
                ?? URL(fileURLWithPath: path).lastPathComponent
        }
        return names
    }

    func alertsEnabled(for row: AgentConversation) -> Bool {
        guard preferences.enabled, !isMuted(row) else { return false }
        return row.phase == .approval ? preferences.approvals : row.phase.ended && preferences.completions
    }

    package func requestedApproval(key: UUID, turn: UUID) {
        guard preferences.enabled || pageVisible else { return }
        let now = Date()
        if let previous = approvals[key], previous.turn == turn, now.timeIntervalSince(previous.since) < 1 { return }
        approvals[key] = (turn, now)
        if sessions.contains(where: { $0.app == .codex && $0.key == key && UUID(uuidString: $0.turn) == turn }) {
            receive(sessions, now: now, unavailable: unavailable)
        }
    }

    func receive(_ input: [AgentConversation], now: Date, unavailable: Set<ConversationApp> = []) {
        if self.unavailable != unavailable { self.unavailable = unavailable }
        let previous = receipts
        var rows = [String: AgentConversation]()
        var attention = Set<String>()
        approvals = approvals.filter { now.timeIntervalSince($0.value.since) < 86400 }
        for var row in input {
            if row.app == .codex, let pending = approvals[row.key], UUID(uuidString: row.turn) == pending.turn {
                if row.phase.ended || row.updated.timeIntervalSince(pending.since) > 2 {
                    approvals[row.key] = nil
                } else {
                    row.phase = .approval
                }
            }
            if !row.phase.ended && now.timeIntervalSince(row.updated) > 86400 { continue }
            if let current = rows[row.id], current.updated >= row.updated { continue }
            rows[row.id] = row
        }
        for row in rows.values {
            let old = receipts[row.id]
            let approval = row.app == .codex && row.phase == .approval ? approvals[row.key] : nil
            let newRequest = approval.map { $0.since > (old?.arrived ?? .distantPast) } ?? false
            let changed = old?.event != row.event || newRequest
            let initialHistory = old == nil && row.phase.ended && (firstSnapshot || now.timeIntervalSince(row.updated) > 60)
            if changed {
                receipts[row.id] = Receipt(event: row.event, seen: initialHistory, muted: old?.muted ?? false, arrived: now)
            }
            guard !unavailable.contains(row.app), let receipt = receipts[row.id],
                  !receipt.seen, alertsEnabled(for: row) else { continue }
            if changed {
                attention.insert(row.id)
            } else if preferences.followMinutes > 0, !receipt.reminded,
                      now.timeIntervalSince(receipt.arrived) >= Double(preferences.followMinutes) * 60 {
                receipts[row.id]?.reminded = true
                attention.insert(row.id)
            }
        }
        firstSnapshot = false
        let expired = receipts.filter { rows[$0.key] == nil && !$0.value.muted && now.timeIntervalSince($0.value.arrived) >= 7 * 86400 }
        for key in expired.keys { receipts[key] = nil }
        if previous != receipts { persist() }
        let sorted = rows.values.sorted {
            if $0.phase != $1.phase { return $0.phase.rawValue < $1.phase.rawValue }
            return $0.updated == $1.updated ? $0.id < $1.id : $0.updated > $1.updated
        }
        if sessions != sorted { sessions = sorted }
        // Automatic previews require a live session. A user-opened panel stays interactive while idle.
        guard preferences.enabled, hasRunningSession else {
            dismissPreview()
            return
        }
        if !flash.isEmpty {
            flash = flash.filter { id in
                guard let row = rows[id], !unavailable.contains(row.app) else { return false }
                return alertsEnabled(for: row) && !isSeen(row)
            }
        }
        if !attention.isEmpty && !expanded {
            flash.formUnion(attention)
            timeout?.cancel()
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                self?.flash.removeAll()
            }
        }
    }

    var active: [AgentConversation] {
        sessions.filter { !unavailable.contains($0.app) && (!$0.phase.ended || !isSeen($0)) }.sorted {
            func rank(_ row: AgentConversation) -> Int {
                switch row.phase {
                case .approval: 0
                case .completed, .interrupted: 1
                case .running: 2
                }
            }
            return rank($0) < rank($1)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(receipts) { defaults.set(data, forKey: Self.receiptKey) }
    }

    func isMuted(_ row: AgentConversation) -> Bool { receipts[row.id]?.muted == true }
    func isSeen(_ row: AgentConversation) -> Bool { receipts[row.id]?.seen == true }
    func isBusy(_ row: AgentConversation) -> Bool { saving.contains(row.id) || opening.contains(row.id) }
    func hasTask(_ row: AgentConversation) -> Bool { savedTasks[row.id] != nil }

    func mute(_ row: AgentConversation) {
        receipts[row.id]?.muted.toggle()
        flash.remove(row.id)
        persist()
    }

    func read(_ items: [AgentConversation]) {
        for row in items where row.phase.ended && receipts[row.id]?.event == row.event {
            receipts[row.id]?.seen = true
            flash.remove(row.id)
        }
        persist()
    }

    var buttonSlots: [ShortcutAction?] {
        get {
            let ids = preferences.buttonIDs ?? [ShortcutAction.temporaryNote.rawValue, ShortcutAction.screenshot.rawValue]
            var available = Set(quickActions.map(\.action))
            return (0..<3).map { index in
                guard ids.indices.contains(index), let raw = ids[index],
                      let action = ShortcutAction(rawValue: raw) else { return nil }
                return available.remove(action)
            }
        }
        set { preferences.buttonIDs = newValue.prefix(3).map { $0?.rawValue } }
    }

    var islandButtons: [QuickAction] {
        buttonSlots.compactMap { slot in quickActions.first { $0.action == slot } }
    }

    func perform(_ button: QuickAction) {
        guard expanded else { return }
        collapse()
        if button.action == .screenshot {
            // Interactive screen capture freezes the desktop when it starts.
            Task {
                do { try await Task.sleep(for: IslandTheme.captureDelay) } catch { return }
                button.item.perform()
            }
        } else {
            button.item.perform()
        }
    }

    func show(_ target: Destination? = nil) {
        collapse()
        destination = target
        showWorkspace?()
    }

    func open(_ item: AgentConversation) async {
        guard opening.insert(item.id).inserted else { return }
        defer { opening.remove(item.id) }
        let fromIsland = expanded || flash.contains(item.id)
        let live = sessions.first { $0.id == item.id } ?? item
        do {
            try await openClient(live)
            read([live])
            collapse()
        } catch {
            notify((error as? WorkspaceError)?.errorDescription ?? L10n.text("无法定位原对话，请在客户端中查看。"),
                   onIsland: fromIsland)
        }
    }

    func addTask(_ item: AgentConversation) async {
        guard saving.insert(item.id).inserted else { return }
        defer { saving.remove(item.id) }
        do {
            let result = try await workspace.conversationTask(item)
            savedTasks[item.id] = result.record.id
            if result.created {
                didSave?()
                notify(L10n.text("已添加到待办"))
            } else {
                show(.task(result.record.id))
            }
        } catch { notify(L10n.text("无法添加待办，请重试。")) }
    }

    private func notify(_ message: String, onIsland: Bool = false) {
        feedback = message
        islandFeedback = onIsland && preferences.enabled && hasRunningSession ? message : nil
        bannerDelay?.cancel()
        bannerDelay = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.feedback = nil
            self?.islandFeedback = nil
        }
    }

    package func clickIdleIsland() {
        guard !preferences.hover, !expanded, !hasRunningSession else { return }
        expand(pin: true)
    }

    package func hover(_ inside: Bool) {
        hoverDelay?.cancel()
        guard preferences.enabled, !pinned else { return }
        let preview = !flash.isEmpty
        if inside && (!preferences.hover || expanded) { return }
        if !inside && !expanded && !preview && islandFeedback == nil { return }
        let delay = inside ? IslandTheme.hoverIn : (preview ? IslandTheme.previewOut : IslandTheme.hoverOut)
        hoverDelay = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled, preferences.enabled, !pinned else { return }
            if inside { expand() } else { collapse() }
        }
    }

    private func dismissPreview() {
        timeout?.cancel()
        timeout = nil
        if !flash.isEmpty { flash.removeAll() }
        if islandFeedback != nil { islandFeedback = nil }
    }

    func expand(pin: Bool = false) {
        guard preferences.enabled else { return }
        hoverDelay?.cancel()
        dismissPreview()
        expanded = true
        pinned = pin
    }

    func collapse() {
        hoverDelay?.cancel()
        dismissPreview()
        expanded = false
        pinned = false
    }
}
