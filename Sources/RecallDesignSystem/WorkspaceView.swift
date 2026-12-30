import SwiftUI
import RecallContracts

enum Sheet: Identifiable {
    case edit(Draft)
    case progress(WorkspaceRecord)
    case documentHistory(WorkspaceRecord, any ProjectDocumentReading)
    case updateDocument(WorkspaceRecord)
    case versions(WorkspaceRecord, any NoteArchive)
    case links(WorkspaceRecord, any NoteArchive)
    case knowledge
    case preferences(SettingsPage.ID, anchor: SettingsPage.Anchor? = nil)
    case organize, trash

    static var settings: Sheet { .preferences(.general) }

    var id: String {
        switch self {
        case .edit(let draft): draft.id.key.uuidString
        case .progress(let row): "progress-" + row.id.key.uuidString
        case .documentHistory(let row, _): "document-history-" + row.id.key.uuidString
        case .updateDocument(let row): "update-document-" + row.id.key.uuidString
        case .versions(let row, _): "versions-" + row.id.key.uuidString
        case .links(let row, _): "links-" + row.id.key.uuidString
        case .knowledge: "knowledge"
        case .organize: "organize"
        case .preferences: "settings"
        case .trash: "trash"
        }
    }
}

enum PageTab: String, Hashable {
    case all, grouped, tasks, resources, document, active, paused, pending, completed, pinned
    case kanban, activity, planned, finished
}

struct Route {
    var feature: FeatureID
    var detail: RecordID?
    var tab: PageTab = .all
    var scroll: RecordID?
    var todayOnly = false
    var showsGantt = false
    var resourceFilter = ProjectResourceFilter()
    var activityLimit = 40
    var dashboardDay: Date?
    var planFilter: PlanFilter = .all
    var inboxType: FeatureID?
    var noteTag: String?
    var noteProject: UUID?
    var noteKind: NoteKind?
    var collectionQuery = ""
    var collectionFilters = CollectionFilters()
    var smartFolderID: String?

    mutating func clearCollectionFilters() {
        collectionQuery = ""
        collectionFilters = CollectionFilters()
        smartFolderID = nil
    }

    var hasFilters: Bool {
        noteProject != nil || noteTag != nil || noteKind != nil ||
            [.active, .paused, .planned, .finished, .pending, .completed, .pinned].contains(tab)
    }

    mutating func clearFilters() {
        tab = .all
        scroll = nil
        noteTag = nil
        noteProject = nil
        noteKind = nil
    }
}

@MainActor @Observable
final class Workbench {
    let workspace: Workspace
    let openProject: OpenProject?
    var antigravityFolder: (path: String, multiple: Bool)?
    let openDirectory: (@MainActor @Sendable (String) async throws -> Void)?
    var route: Route
    let noteDragScope = UUID()
    var noteFolders = [NoteFolder]()
    var expandedNoteFolders = Set<UUID>()
    private(set) var noteSession: NoteEditSession? {
        didSet { screenshotRequest = nil }
    }
    private(set) var overlay: Sheet? {
        didSet { screenshotRequest = nil }
    }

    // Capture, file imports and composition share the same edit request.
    var sheet: Sheet? {
        get { overlay ?? noteSession.map { .edit($0.draft) } }
        set {
            if case .edit(let draft) = newValue, workspace[draft.id.feature]?.layout == .notes {
                beginNote(draft)
            } else if newValue == nil, overlay != nil {
                overlay = nil
            } else {
                leaveNote {
                    self.overlay = newValue
                    if newValue != nil { self.searching = false }
                }
            }
        }
    }
    var searching = false {
        didSet { if searching { screenshotRequest = nil } }
    }
    private weak var assistantDesk: AssistantDesk?

    var screenshotRequest: UUID?

    func captureRegion(_ request: UUID, using recognition: any ImageRecognition) async {
        guard screenshotRequest == request, !Task.isCancelled else { return }
        defer { if screenshotRequest == request { screenshotRequest = nil } }
        do {
            guard let data = try await recognition.captureRegion(), !Task.isCancelled,
                  screenshotRequest == request, sheet == nil, !searching,
                  var draft = workspace.feature(.notes)?.draft() else { return }
            draft.image = data
            beginNote(draft)
        } catch {
            if !Task.isCancelled, screenshotRequest == request { self.error = L10n.text("截图失败，请重试。") }
        }
    }

    func beginNote(_ draft: Draft, restoredFrom: Int? = nil, current: WorkspaceRecord? = nil,
                   preview: Bool = false) {
        leaveNote {
            self.initial = false
            self.searching = false
            self.assistantDesk?.visible = false
            self.overlay = nil
            if self.inNoteLibrary, draft.expectedRevision != nil { self.route.scroll = draft.id }
            self.credentialPage = nil
            self.sitePage = nil
            let session = NoteEditSession(draft, restoredFrom: restoredFrom, current: current)
            if preview { session.mode = .preview }
            self.noteSession = session
        }
    }

    func finishNote(_ session: NoteEditSession, saved: WorkspaceRecord? = nil) {
        guard noteSession === session else { return }
        if let saved, inNoteLibrary {
            session.accept(saved)
            if route.filtered([saved]).isEmpty { route.clearFilters() }
            route.scroll = saved.id
            rows.removeAll { $0.id == saved.id }
            rows.insert(saved, at: 0)
            refresh()
            return
        }
        noteSession = nil
        if let saved { didSave(saved) }
        else { refresh() }
    }

    var inNoteLibrary: Bool {
        active?.layout == .notes && route.detail == nil && activePluginID == nil && assistantDesk?.visible != true
    }

    func filterNotes(_ change: (inout Route) -> Void) {
        var next = route
        change(&next)
        guard next.tab != route.tab || next.noteTag != route.noteTag || next.noteProject != route.noteProject ||
                next.noteKind != route.noteKind else { return }
        if let session = noteSession, let row = rows.first(where: { $0.id == session.original.id }),
           !next.filtered([row]).isEmpty {
            route = next
        } else {
            leaveNote {
                next.scroll = nil
                self.route = next
            }
        }
    }

    func selectLibraryNote(from notes: [WorkspaceRecord]) {
        guard inNoteLibrary, !loading, !busy, overlay == nil, !searching else { return }
        if let session = noteSession {
            guard let revision = session.original.expectedRevision, !session.dirty, !session.saving,
                  !session.confirming, !session.conflicted else { return }
            if let latest = notes.first(where: { $0.id == session.original.id }) {
                if latest.revision > revision {
                    beginNote(Draft(editing: latest), preview: session.mode == .preview)
                }
                return
            }
        }
        if let row = notes.first(where: { $0.id == route.scroll }) ?? notes.first {
            beginNote(Draft(editing: row), preview: true)
        } else if route.hasFilters {
            noteSession = nil
        } else {
            create(.notes)
        }
    }

    private func leaveNote(_ action: @escaping () -> Void) {
        guard let session = noteSession else { action(); return }
        session.requestLeave { [weak self, weak session] in
            guard let self, let session, self.noteSession === session else { return }
            self.noteSession = nil
            action()
        }
    }

    func showDesk(_ desk: AssistantDesk) {
        guard overlay == nil, !busy else { return }
        leaveNote {
            self.initial = false
            self.screenshotRequest = nil
            self.searching = false
            self.credentialPage = nil
            self.sitePage = nil
            // The outgoing note list can still receive its selection callback in this update.
            self.assistantDesk = desk
            desk.visible = true
        }
    }

    var projects = [WorkspaceRecord]()
    var rows = [WorkspaceRecord]()
    var linked = [WorkspaceRecord]()
    var agents = [AgentEntry]()
    var inboxSuggestions = [RecordID: ProjectSuggestion]()
    var current: WorkspaceRecord?
    struct PluginDestination: Identifiable {
        let id = UUID()
        let plugin: InstalledPlugin
        let action: PluginAction?
    }

    let pluginPages = PluginPageCache()
    private(set) var pluginPage: PluginDestination?
    private(set) var credentialPage: VaultDesk? {
        didSet {
            if let oldValue, oldValue !== credentialPage {
                oldValue.isPresented = false
                if !oldValue.unlocked && oldValue.busy { oldValue.lock() }
            }
            credentialPage?.isPresented = true
        }
    }
    private(set) var sitePage: SiteDesk?
    var activePluginID: String? {
        if sitePage != nil { return SiteDesk.pluginID }
        return credentialPage == nil ? pluginPage?.plugin.id : VaultDesk.pluginID
    }

    func openSites(scope: SiteDesk.Scope = .all, selecting: UUID? = nil, day: Bool = false, monitoring: Bool = false) {
        guard let sites, !busy, overlay == nil, collectionPanel == nil else { return }
        leaveNote {
            self.initial = false
            self.screenshotRequest = nil
            self.searching = false
            self.assistantDesk?.visible = false
            self.credentialPage = nil
            self.pluginPage = nil
            let desk = SiteDesk(service: sites)
            desk.show(scope)
            desk.monitoring = monitoring || scope != .all
            desk.day = day
            desk.selection = selecting
            self.sitePage = desk
        }
    }

    func closeSites() { sitePage = nil }

    func openCredentials(_ desk: VaultDesk, project: UUID?, selecting: UUID? = nil, creating: Bool = false) {
        guard !busy, overlay == nil, collectionPanel == nil else { return }
        leaveNote { [weak self] in
            guard let self else { return }
            self.initial = false
            self.screenshotRequest = nil
            self.searching = false
            self.pluginPage = nil
            self.sitePage = nil
            self.credentialPage = desk
            self.connectCredentials(desk)
            desk.present(project: project, selecting: selecting, creating: creating)
        }
    }

    private func connectCredentials(_ desk: VaultDesk) {
        desk.back = { [weak self] in self?.closeCredentials() }
        desk.openProject = { [weak self] id in
            guard let self, let feature = self.workspace.feature(.projects) else { return }
            self.open(id: RecordID(feature.id, key: id))
        }
    }

    func closeCredentials() {
        credentialPage = nil
    }

    var showingPluginSettings: Bool {
        if case .preferences(.plugins, _) = overlay { return true }
        return false
    }

    private(set) var pluginLibrary = [InstalledPlugin]()
    private(set) var pluginLoadFailure: String?
    var installedPlugins: [InstalledPlugin] { pluginLibrary.filter(\.enabled) }
    private(set) var sites: (any SiteServing)?
    private weak var vaultDesk: VaultDesk?
    private let activatePlugins: PluginActivation?

    private var catalogGeneration = 0

    func openPlugin(_ plugin: InstalledPlugin, action: PluginAction? = nil) {
        guard plugin.enabled, installedPlugins.contains(where: { $0.id == plugin.id && $0.revision == plugin.revision }) else { return }
        switch plugin.manifest.hostPlugin {
        case .sites:
            if overlay != nil { sheet = nil }
            openSites()
            return
        case .credentials:
            guard let vaultDesk else { return }
            if overlay != nil { sheet = nil }
            assistantDesk?.visible = false
            openCredentials(vaultDesk, project: nil)
            return
        case nil:
            guard workspace.externalPlugins != nil else { return }
        }
        leaveNote {
            self.initial = false
            self.overlay = nil
            self.assistantDesk?.visible = false
            self.screenshotRequest = nil
            self.searching = false
            self.credentialPage = nil
            self.sitePage = nil
            self.pluginPage = PluginDestination(plugin: plugin, action: action)
        }
    }

    func replacePlugin(_ id: String, with updated: InstalledPlugin?) {
        var plugins = pluginLibrary.filter { $0.id != id }
        if let updated { plugins.append(updated) }
        updatePlugins(plugins)
    }

    func refreshPlugins() async {
        guard let host = workspace.externalPlugins else { return }
        catalogGeneration += 1
        let generation = catalogGeneration
        do {
            let plugins = try await host.installed()
            guard !Task.isCancelled, generation == catalogGeneration else { return }
            updatePlugins(plugins)
        } catch {
            guard !Task.isCancelled, generation == catalogGeneration else { return }
            updatePlugins([])
            pluginLoadFailure = L10n.text("无法读取已安装的插件。")
            notice = L10n.text("读取插件失败，请在「设置 → 插件」中重试。")
        }
    }

    func updatePlugins(_ plugins: [InstalledPlugin]) {
        catalogGeneration += 1
        pluginLoadFailure = nil
        pluginLibrary = plugins.sorted { $0.manifest.displayName.localizedStandardCompare($1.manifest.displayName) == .orderedAscending }
        let active = Set(installedPlugins.compactMap(\.manifest.hostPlugin))
        if let activatePlugins {
            (vaultDesk, sites) = activatePlugins(active)
        } else {
            sites = active.contains(.sites) ? (sites ?? workspace.makeSites?()) : nil
        }
        if !active.contains(.credentials) { closeCredentials() }
        if !active.contains(.sites) { closeSites() }
        if !installedPlugins.contains(where: { $0.revision == pluginPages.revision }) { pluginPages.clear() }
        guard let page = pluginPage else { return }
        guard let current = installedPlugins.first(where: { $0.id == page.plugin.id }) else {
            pluginPage = nil
            return
        }
        if current.revision != page.plugin.revision {
            pluginPage = PluginDestination(plugin: current, action: nil)
        }
    }
    var error: String?
    var toast: RecallToast?
    var notice: String? {
        get { toast?.message }
        set { toast = newValue.map { RecallToast($0) } }
    }
    private(set) var pendingProjectTrash: [WorkspaceRecord]?
    var readingState = [RecordID: ReadingQueue.State]()

    func observeReading() async {
        let changes = await workspace.reading.changes()
        do { try await workspace.resumeReading() }
        catch { notice = L10n.text("未能恢复读取任务，可在收藏中重试") }
        for await event in changes {
            readingState[event.id] = event.state == .finished ? nil : (event.state == .progress ? .reading : event.state)
            if event.state != .reading { refresh() }
        }
    }
    var projectInputs = [RecordID: ProjectInput]()
    var savingProjectInputs = Set<RecordID>()
    var quickInput = QuickCaptureInput()
    private(set) var pomodoro: Pomodoro
    @ObservationIgnored lazy var dashboardTools = DashboardTools(defaults: preferences.defaults)
    let collectionImporter = CollectionImporter()
    var collectionPanel: CollectionPanel?
    var collectionListHidden = false
    var collectionResume: CollectionReadingPosition?
    var collectionUndo = [Draft]()
    var mediaStatus = CollectionProcessing.Status()
    var folderStatus = CollectionIntelligence.Status()
    var smartFolders = [SmartFolder]()
    var filingState = FilingState()
    var activeSmartFolder: SmartFolder? { smartFolders.first { $0.id == route.smartFolderID } }

    func observeIntelligence() async {
        let changes = await workspace.intelligence.changes()
        await workspace.intelligence.start()
        for await status in changes {
            let summaryUpdated = folderStatus.summarizing != nil && folderStatus.summarizing != status.summarizing
            folderStatus = status
            if active?.layout == .bookmarks && (summaryUpdated || !status.running) { refresh() }
        }
    }

    func removeFromSmartFolder(_ ids: Set<UUID>, folder: SmartFolder) {
        editCollection {
            try await self.workspace.intelligence.remove(ids, from: folder)
            self.notice = L10n.text("已从「%@」移出 %@ 项", "\(folder.name)", "\(ids.count)")
            self.refresh()
        }
    }

    func observeCollection() async {
        let processor = workspace.processing
        let stream = await processor.changes()
        await processor.start(backfill: true)
        var lastRefresh = ContinuousClock.now
        for await status in stream {
            let finished = mediaStatus.running && !status.running
            mediaStatus = status
            let visible = active?.layout == .bookmarks && route.detail == nil && route.collectionQuery.isEmpty
            if status.completed > 0, finished || (visible && lastRefresh.duration(to: .now) >= .seconds(1)) {
                refresh()
                lastRefresh = .now
            }
        }
    }
    var busy = false
    var loading = true
    var todayCount = 0
    var inboxCount = 0
    private var generation = 0
    private var loadedGeneration: Int?
    private var history = [Route]()
    private let preferences: WorkspacePreferences
    let previewSound: @MainActor (RecallSound) -> Void
    private var initial: Bool
    private var initialProject: Request?

    init(_ workspace: Workspace, defaults: UserDefaults = .standard, activatePlugins: PluginActivation? = nil,
         playSound: @escaping @MainActor (RecallSound) -> Void = RecallSoundPlayer().play,
         openProject: OpenProject? = nil, openDirectory: (@MainActor @Sendable (String) async throws -> Void)? = nil) {
        self.openDirectory = openDirectory
        self.openProject = openProject
        self.previewSound = playSound
        self.workspace = workspace
        self.activatePlugins = activatePlugins
        let preferences = WorkspacePreferences(defaults: defaults)
        self.preferences = preferences
        self.pomodoro = Pomodoro(defaults: defaults)
        let startup = preferences.startup(in: workspace)
        initial = startup == nil
        let home = startup ?? workspace.feature(.board) ?? workspace.features.first
        route = Route(feature: home?.id ?? "empty", tab: home.map { preferences.tab(for: $0.layout) } ?? .all)
    }

    var active: Feature? { workspace[route.detail?.feature ?? route.feature] }
    var project: WorkspaceRecord? { active?.layout == .projects ? current : nil }

    var emptyPage: Bool {
        if project != nil {
            switch route.tab {
            case .tasks:
                return !rows.contains { workspace[$0.id.feature]?.layout == .tasks }
            case .resources:
                return !rows.contains { isResource($0) } && !linked.contains { isResource($0) }
            default: return false
            }
        }
        guard route.detail == nil, !route.hasFilters else { return false }
        if active?.layout == .board {
            if route.tab == .kanban || route.tab == .all { return false }
            return !rows.contains { workspace[$0.id.feature]?.layout != .projects || $0.active }
        }
        if active?.layout == .tools { return false }
        return rows.isEmpty
    }

    func isResource(_ row: WorkspaceRecord) -> Bool {
        let layout = workspace[row.id.feature]?.layout
        return layout == .notes || layout == .bookmarks
    }

    var knowledgeProject: UUID? { project?.id.key ?? current?.projectID }

    struct Request: Hashable {
        let page: FeatureID
        let record: RecordID?
        let generation: Int
    }
    var request: Request { Request(page: route.feature, record: route.detail, generation: generation) }

    func select(_ feature: Feature, grouped: Bool) {
        leaveNote {
            self.initial = false
            self.history.removeAll()
            let tab = grouped && feature.layout == .board ? .grouped : self.preferences.tab(for: feature.layout)
            self.move(to: Route(feature: feature.id, tab: tab))
        }
    }

    func open(_ row: WorkspaceRecord) { open(id: row.id) }

    func showProject(_ project: WorkspaceRecord, tab: PageTab) {
        leaveNote {
            self.openRecord(project.id)
            self.route.scroll = nil
            self.route.tab = tab
        }
    }

    func open(id: RecordID) {
        leaveNote { self.openRecord(id) }
    }

    func switchCollectionDetail(_ id: RecordID) {
        guard let detail = route.detail, detail != id, detail.feature == id.feature,
              active?.layout == .bookmarks else { return }
        move(to: Route(feature: route.feature, detail: id))
    }

    private func openRecord(_ id: RecordID) {
        sitePage = nil
        searching = false
        overlay = nil
        pluginPage = nil
        credentialPage = nil
        if route.detail == id { return }
        initial = false
        history.append(route)
        if history.count > 60 { history.removeFirst() }
        move(to: Route(feature: route.feature, detail: id))
    }

    func back() {
        if let session = noteSession {
            session.requestLeave { self.finishNote(session) }
            return
        }
        guard route.detail != nil else { return }
        move(to: history.popLast() ?? Route(feature: route.feature))
    }

    private func move(to next: Route) {
        sitePage = nil
        pluginPage = nil
        credentialPage = nil
        screenshotRequest = nil
        searching = false
        if route.detail != next.detail || route.feature != next.feature {
            collectionResume = nil
            current = nil
            linked = []
            agents = []
            rows = []
            loading = true
            error = nil
        }
        route = next
    }

    func create(_ layout: FeatureLayout, projectID: UUID? = nil, day: String? = nil, folder: NoteFolder? = nil) {
        guard overlay == nil, let owner = workspace.feature(layout), owner.writer != nil else { return }
        var draft = owner.draft(project: projectID ?? project?.id.key, day: day)
        if layout == .notes && route.detail == nil && active?.layout == .notes {
            if let kind = route.noteKind { draft.values["kind"] = kind.rawValue }
            if route.tab == .pinned { draft.values["pinned"] = "1" }
            if let id = route.noteProject { draft.values["projectID"] = id.uuidString }
            if let tag = route.noteTag { draft.values["tags"] = tag }
            if let folder {
                draft.values["noteFolderID"] = folder.id.uuidString
                if let project = folder.projectID { draft.values["projectID"] = project.uuidString }
            }
        }
        sheet = .edit(draft)
    }

    func capture() {
        if let owner = workspace.feature(.tasks) ?? workspace.features.first(where: { $0.writer != nil }) {
            create(owner.layout)
        }
    }

    func edit(_ row: WorkspaceRecord) { sheet = .edit(Draft(editing: row)) }
    func refresh() { generation += 1 }

    func moveToTrash(_ records: [WorkspaceRecord]) {
        guard !busy, overlay == nil, inNoteLibrary || noteSession == nil,
              pendingProjectTrash == nil, !records.isEmpty else { return }
        if let session = noteSession, records.contains(where: { $0.id == session.original.id }) {
            leaveNote { self.moveToTrash(records) }
            return
        }
        if records.contains(where: { workspace[$0.id.feature]?.layout == .projects }) {
            pendingProjectTrash = records
            return
        }
        performMoveToTrash(records)
    }

    func resolveProjectTrash(confirmed: Bool) {
        guard let records = pendingProjectTrash else { return }
        pendingProjectTrash = nil
        guard confirmed, !busy else { return }
        performMoveToTrash(records)
    }

    private func performMoveToTrash(_ records: [WorkspaceRecord]) {
        busy = true
        Task { [self] in
            defer { busy = false }
            do {
                let entries = try await workspace.moveToTrash(records)
                let ids = Set(entries.map(\.id))
                for id in ids { readingState[id] = nil }
                history.removeAll { route in route.detail.map(ids.contains) == true }
                if let id = route.detail, ids.contains(id) { back() }
                if let project = route.noteProject, ids.contains(where: {
                    $0.key == project && workspace[$0.feature]?.layout == .projects
                }) { route.noteProject = nil }
                rows.removeAll { ids.contains($0.id) }
                projects.removeAll { ids.contains($0.id) }
                linked.removeAll { ids.contains($0.id) }
                let message = entries.count == 1 ? L10n.text("已移到废纸篓") : L10n.text("已将 %@ 条记录移到废纸篓", "\(entries.count)")
                toast = RecallToast(message) { [weak self] in self?.undoMoveToTrash(entries) }
                refresh()
            } catch {
                searching = false
                self.error = (error as? WorkspaceError)?.errorDescription ?? L10n.text("移到废纸篓失败，请重试。")
            }
        }
    }

    func restore(_ entries: [TrashEntry]) async throws {
        try await workspace.restoreFromTrash(entries)
        notice = L10n.text("已恢复")
        if !entries.isEmpty { playFeedback(.recovery) }
        refresh()
    }

    private func undoMoveToTrash(_ entries: [TrashEntry]) {
        guard !busy, overlay == nil, inNoteLibrary || noteSession == nil, !entries.isEmpty else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await restore(entries) }
            catch {
                searching = false
                self.error = (error as? WorkspaceError)?.errorDescription ?? L10n.text("撤销失败，请在废纸篓中重试。")
            }
        }
    }

    @discardableResult
    func showSavedProjectTask(_ saved: WorkspaceRecord) -> Bool {
        guard let project, saved.projectID == project.id.key,
              workspace[saved.id.feature]?.layout == .tasks else { return false }
        rows.removeAll { $0.id == saved.id }
        rows.insert(saved, at: 0)
        if !saved.scheduled(on: LocalDay.key()) { route.todayOnly = false }
        return true
    }

    private func playFeedback(_ cue: RecallSound) {
        if preferences.defaults.bool(forKey: WorkspacePreferences.soundsKey) { previewSound(cue) }
    }

    func updatePomodoro(_ action: Pomodoro.Action, at now: Date = .now) {
        var next = pomodoro
        let finished = next.apply(action, at: now)
        guard next != pomodoro else { return }
        do {
            preferences.defaults.set(try JSONEncoder().encode(next), forKey: Pomodoro.preference)
            pomodoro = next
            if let finished {
                if toast?.undo == nil {
                    notice = L10n.text("%@结束，可以开始%@了", "\(finished.title)", "\(next.phase.title)")
                }
                playFeedback(.completion)
            }
        } catch {
            self.error = L10n.text("无法保存番茄钟状态。")
        }
    }

    func waitForPomodoro() async {
        guard let deadline = pomodoro.deadline, await waitUntil(deadline), pomodoro.deadline == deadline else { return }
        updatePomodoro(.checkDeadline)
    }

    func updateTimer(_ action: CountdownTimer.Action) {
        if dashboardTools.updateTimer(action) {
            if toast?.undo == nil { notice = L10n.text("倒计时结束") }
        }
    }

    func waitForTimer() async {
        guard let deadline = dashboardTools.timer.deadline, await waitUntil(deadline),
              dashboardTools.timer.deadline == deadline else { return }
        updateTimer(.checkDeadline)
    }

    private func waitUntil(_ deadline: Date) async -> Bool {
        while deadline > .now {
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return false }
        }
        return !Task.isCancelled
    }

    private func playCompletion(for saved: WorkspaceRecord, previousStage: Stage?) {
        guard let previousStage, previousStage != .completed, saved.stage == .completed,
              workspace[saved.id.feature]?.layout == .tasks else { return }
        playFeedback(.completion)
    }

    func didSave(_ saved: WorkspaceRecord) {
        let newBookmark = workspace[saved.id.feature]?.layout == .bookmarks && saved.revision == 1
        if case .edit(let original) = overlay, original.id == saved.id, original.expectedRevision != nil {
            playCompletion(for: saved, previousStage: Stage(rawValue: original.values["stage"] ?? "") ?? .waiting)
        }
        sheet = nil
        if saved.values["mediaPending"] != nil { Task { await workspace.processing.start() } }
        let onProjectBoard = route.tab == .kanban && project == nil && workspace[saved.id.feature]?.layout == .projects
        let onTaskBoard = route.tab == .kanban && project != nil && saved.projectID == project?.id.key
        if newBookmark {
            if active?.layout == .bookmarks, route.detail == nil, !rows.contains(where: { $0.id == saved.id }) {
                rows.insert(saved, at: 0)
            }
            notice = L10n.text("已收藏")
        } else if route.detail == saved.id {
            current = saved
            pluginPage = nil
        } else if showSavedProjectTask(saved) {
            notice = L10n.text("已保存到任务看板「%@」", saved.stage.localizedLabel)
        } else if active?.layout == .board, route.tab == .all, activePluginID == nil,
                  workspace[saved.id.feature]?.layout == .tasks, let day = LocalDay.date(saved.day) {
            route.dashboardDay = saved.day == LocalDay.key() ? nil : day
            notice = L10n.text("已保存到 ") + saved.day
        } else if !onProjectBoard && !onTaskBoard {
            open(saved)
        }
        refresh()
    }

    func toggle(_ row: WorkspaceRecord, key: String) {
        var draft = Draft(editing: row)
        draft.values[key] = row.value(key) == "1" ? "0" : "1"
        commit(draft)
    }

    func commit(_ draft: Draft, previousStage: Stage? = nil) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let saved = try await workspace.save(draft)
                playCompletion(for: saved, previousStage: previousStage)
                if current?.id == saved.id { current = saved }
                refresh()
            } catch { self.error = error.localizedDescription }
        }
    }

    func load(_ key: Request) async {
        guard key == request else { return }
        if key == initialProject {
            initialProject = nil
            return
        }
        defer { if key == request { loading = false } }
        do {
            let projectDetail = key.record != nil && active?.layout == .projects
            let board = workspace.feature(.board)
            let owner = key.record?.feature ?? key.page
            let source = projectDetail ? board?.id ?? owner : owner
            let result: [WorkspaceRecord]
            if let record = key.record, workspace[owner]?.layout == .bookmarks,
               let batch = workspace[owner]?.reader as? any RecordBatchReading {
                result = try await batch.records(keys: [record.key])
            } else { result = try await workspace.list(source, query: "") }
            let folders = key.record == nil && workspace[source]?.layout == .notes
                ? try await workspace.noteFolders() : []
            let collectionLibrary = key.record == nil && workspace[source]?.layout == .bookmarks
            let groups = collectionLibrary ? try await workspace.intelligence.folders() : []
            let filing = collectionLibrary ? try await workspace.intelligence.filingState() : FilingState()
            var related = [WorkspaceRecord]()
            let initialPin = initial && sheet == nil && source == board?.id
                ? result.first { $0.id.feature == workspace.feature(.projects)?.id && $0.pinned }?.id : nil
            if let id = key.record ?? initialPin, let archive = workspace.noteArchive {
                let targets = try await archive.related(to: id)
                for feature in workspace.features where targets.contains(where: { $0.feature == feature.id }) {
                    let candidates: [WorkspaceRecord]
                    if source == board?.id || (source == feature.id && feature.layout != .bookmarks) {
                        candidates = result
                    } else if let batch = feature.reader as? any RecordBatchReading {
                        let keys = Set(targets.filter { $0.feature == feature.id }.map(\.key))
                        candidates = try await batch.records(keys: keys)
                    } else { candidates = try await feature.reader.list(query: "") }
                    related += candidates.filter { targets.contains($0.id) && $0.id.feature == feature.id }
                }
            }
            let directory = workspace[source]?.agents
            let entries = try await directory?.entries(projects: []) ?? []
            var latest = projects
            var inbox = inboxCount
            var today = todayCount
            if let owner = workspace.feature(.projects) {
                if source == board?.id || source == owner.id || directory != nil {
                    latest = result.filter { $0.id.feature == owner.id }
                } else if loadedGeneration != key.generation {
                    latest = try await workspace.list(owner.id, query: "")
                }
            }
            if loadedGeneration != key.generation {
                if let count = workspace.feature(.inbox)?.badgeCount { inbox = try await count() }
                if let tasks = workspace.feature(.tasks) {
                    let data: [WorkspaceRecord]
                    if source == board?.id || source == tasks.id || source == workspace.feature(.today)?.id {
                        data = result
                    } else { data = try await workspace.list(tasks.id, query: "") }
                    let day = LocalDay.key()
                    today = data.filter {
                        $0.id.feature == tasks.id && $0.stage != .completed && $0.dayGroup(on: day) != .other
                    }.count
                }
            }
            guard !Task.isCancelled, key == request else { return }
            let matches = workspace[source]?.layout == .inbox
                ? try await ProjectSuggestion.inbox(result, projects: latest) : [:]
            guard !Task.isCancelled, key == request else { return }
            inboxSuggestions = matches
            if directory != nil && !loading && agents != entries { notice = L10n.text("已更新工具列表") }
            linked = related
            noteFolders = folders
            if collectionLibrary {
                smartFolders = groups
                filingState = filing
                if route.smartFolderID != nil && activeSmartFolder == nil { route.smartFolderID = nil }
            }
            agents = entries
            projects = latest
            todayCount = today
            inboxCount = inbox
            loadedGeneration = key.generation
            error = nil
            if initial {
                initial = false
                if let pinned = latest.first(where: \.pinned), sheet == nil, !searching {
                    open(pinned)
                    if source == board?.id {
                        current = pinned
                        rows = result.filter { $0.resourceProjects.contains(pinned.id.key) }
                        linked = related
                        initialProject = request
                        loading = false
                    }
                    return
                }
            }
            if let id = key.record {
                guard let record = result.first(where: { $0.id == id }) else {
                    if noteSession == nil { back() }
                    return
                }
                current = record
                if projectDetail {
                    rows = result.filter { $0.resourceProjects.contains(id.key) }
                } else if active?.layout == .notes && !record.noteSources.isEmpty {
                    let byID = Dictionary(uniqueKeysWithValues: result.map { ($0.id, $0) })
                    rows = record.noteSources.compactMap { byID[$0] }
                } else {
                    rows = []
                }
            } else {
                rows = result
            }
        } catch {
            if !Task.isCancelled && key == request { self.error = error.localizedDescription }
        }
    }
}

struct WorkspacePageError: View {
    let model: Workbench
    let metrics: Metrics

    var body: some View {
        if let error = model.error {
            HStack {
                Text(error).foregroundStyle(Palette.warning).textSelection(.enabled)
                Spacer()
                RecallButton(L10n.text("重试")) { model.refresh() }.fixedSize()
            }
            .padding(.horizontal, metrics.inset)
            .padding(.vertical, ControlMetrics.inset)
        }
    }
}

public typealias PluginActivation = @MainActor (Set<HostPlugin>) -> (VaultDesk?, (any SiteServing)?)

public struct WorkspaceView: View {
    @Environment(\.conversationCenter) private var conversations
    @Binding private var credentialRequest: UUID?
    @Binding private var settingsRequested: Bool
    private let credentials: VaultDesk?
    private let desk: AssistantDesk?
    @Binding private var quickEntry: Bool
    @Binding private var webRequest: WebDestination?
    @State private var model: Workbench
    @AppStorage("recall.board.grouped") private var grouped = false
    @Environment(\.countdownScheduler) private var countdownScheduler
    @Environment(\.webNotices) private var webNotices
    @Environment(\.scenePhase) private var phase

    private let commandHeld: Bool
    private let externalChange: Int
    private let shortcutAvailable: Bool
    private let clipAvailable: Bool
    private let showCapture: (() -> Void)?

    public init(workspace: Workspace, quickEntry: Binding<Bool>, externalChange: Int = 0, commandHeld: Bool = false,
                shortcutAvailable: Bool = true, clipAvailable: Bool = true, credentialRequest: Binding<UUID?> = .constant(nil),
                credentials: VaultDesk? = nil, activatePlugins: PluginActivation? = nil,
                settingsRequested: Binding<Bool> = .constant(false),
                showCapture: (() -> Void)? = nil, webRequest: Binding<WebDestination?> = .constant(nil), desk: AssistantDesk? = nil,
                openProject: OpenProject? = nil, openDirectory: (@MainActor @Sendable (String) async throws -> Void)? = nil) {
        self.credentials = credentials
        self.showCapture = showCapture
        self.desk = desk
        self.commandHeld = commandHeld
        self.externalChange = externalChange
        self.shortcutAvailable = shortcutAvailable
        self.clipAvailable = clipAvailable
        _model = State(initialValue: Workbench(workspace, activatePlugins: activatePlugins, openProject: openProject, openDirectory: openDirectory))
        _quickEntry = quickEntry
        _credentialRequest = credentialRequest
        _settingsRequested = settingsRequested
        _webRequest = webRequest
    }

    public var body: some View {
        let key = model.request
        GeometryReader { proxy in
            let metrics = Metrics(size: proxy.size, noteFocus: model.inNoteLibrary && model.noteSession?.focusMode == true,
                                  externalNote: !model.inNoteLibrary && model.noteSession != nil)
            HStack(spacing: 0) {
                if !metrics.noteFocus {
                    NavigationPanel(model: model, metrics: metrics, grouped: $grouped,
                                    commandHeld: commandHeld && model.overlay == nil && !model.busy,
                                    showCapture: showCapture, desk: desk)
                        .disabled(model.credentialPage?.browsing == false)
                }
                Group {
                    if let desk, desk.visible {
                        AssistantView(desk: desk, metrics: metrics, open: { id in
                            desk.visible = false
                            model.open(id: id)
                        }, refresh: { model.refresh() })
                    } else { main(metrics) }
                }
                .background(Palette.surface)
                .clipped()
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard model.overlay == nil, !model.busy, model.collectionPanel == nil,
                      urls.count == 1, let url = urls.first, url.isFileURL else { return false }
                Task { await model.importProject(url) }
                return true
            }
            .disabled(model.overlay != nil || model.busy)
            .accessibilityHidden(model.overlay != nil)
            .overlay {
                if let sheet = model.overlay {
                    ZStack {
                        Palette.modalScrim.contentShape(Rectangle())
                            .onTapGesture {
                                switch sheet {
                                case .preferences, .trash: if !model.busy { model.sheet = nil }
                                case .edit, .progress, .versions, .links, .organize, .documentHistory, .updateDocument, .knowledge: break
                                }
                            }
                        WorkspaceSheet(item: sheet, model: model, grouped: $grouped,
                                       shortcutAvailable: shortcutAvailable, clipAvailable: clipAvailable,
                                       metrics: metrics, desk: desk)
                            .id(sheet.id)
                            .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    }
                    .transition(.opacity)
                }
            }
            .recallAnimation(value: model.overlay?.id)
            .recallToast(activeToast, suggestion: canShowWebNotice ? webNotices?.current : nil,
                         undoDisabled: model.busy)
            .onChange(of: canShowWebNotice, initial: true) { _, visible in webNotices?.setVisible(visible) }
            .onDisappear { webNotices?.setVisible(false) }
        }
        .environment(\.credentialDesk, credentials)
        .font(ContentFont.record).foregroundStyle(Palette.ink)
        .modifier(NoteLeaveGuard(session: model.noteSession))
        .recallConfirmation(L10n.text("将项目移到废纸篓？"), isPresented: Binding(
            get: { model.pendingProjectTrash != nil },
            set: { if !$0 { model.resolveProjectTrash(confirmed: false) } }
        ), presenting: model.pendingProjectTrash) { _ in
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(L10n.text("移到废纸篓"), role: .destructive) { model.resolveProjectTrash(confirmed: true) }
        } message: { records in
            let name = records.count == 1 ? "「\(records[0].title)」" : L10n.text("%@ 个项目", "\(records.count)")
            Text(L10n.text("%@可从废纸篓恢复。关联的待办、笔记、收藏和磁盘目录都会保留。", "\(name)"))
        }
        .onAppear { if grouped && model.active?.layout == .board { model.route.tab = .grouped } }
        .task(id: key) { await model.load(key) }
        .onChange(of: conversationDestination, initial: true) { _, target in
            if let target { openConversationDestination(target) }
        }
        .task(id: model.pomodoro.deadline) { await model.waitForPomodoro() }
        .onChange(of: model.dashboardTools.timer.status, initial: true) { _, status in
            // Let macOS deliver an already scheduled alert even if this window
            // observes the deadline just before the notification fires.
            guard status != .finished else { return }
            countdownScheduler?.schedule(model.dashboardTools.timer.deadline) { [play = model.previewSound] in
                play(.completion)
            }
        }
        .task(id: model.dashboardTools.timer.deadline) { await model.waitForTimer() }
        .onChange(of: credentials != nil, initial: true) {
            if credentials == nil { model.closeCredentials() }
        }
        .onChange(of: settingsRequested, initial: true) { _, requested in
            guard requested else { return }
            settingsRequested = false
            guard model.overlay == nil, model.collectionPanel == nil, !model.busy else { return }
            model.sheet = .settings
        }
        .onChange(of: credentialRequest, initial: true) { _, request in
            guard request != nil, let credentials else { return }
            credentialRequest = nil
            desk?.visible = false
            model.openCredentials(credentials, project: nil)
        }
        .task { await model.observeReading() }
        .task(id: webRequest) {
            guard let webRequest else { return }
            guard case .research(let key) = webRequest else {
                model.collectionPanel = webRequest == .failures ? .webFailures : .web
                self.webRequest = nil
                return
            }
            do {
                let row = try await model.workspace.collectionReader?.records(keys: [key]).first
                try Task.checkCancellation()
                if let row, row.suggestsResearch { model.collectionPanel = .research(row) }
                else { model.collectionPanel = .web }
                self.webRequest = nil
            } catch { if !Task.isCancelled { model.notice = L10n.text("读取建议失败，请打开收藏查看。") } }
        }
        .task { await model.observeCollection() }
        .task { await model.observeIntelligence() }
        .recallSheet(item: Bindable(model).collectionPanel) { panel in
            CollectionPanelContent(panel: panel, model: model)
        }
        .task(id: phase) { if phase == .active || model.pluginLibrary.isEmpty { await model.refreshPlugins() } }
        .onChange(of: quickEntry, initial: true) { _, value in
            if value {
                if model.overlay == nil { model.capture() }
                quickEntry = false
            }
        }
        .onChange(of: externalChange) { model.refresh() }
        .recallConfirmation(L10n.text("在 Antigravity 中选择目录"), isPresented: Binding(
            get: { model.antigravityFolder != nil },
            set: { if !$0 { model.antigravityFolder = nil } }
        ), presenting: model.antigravityFolder) { folder in
            RecallButton(L10n.text("复制目录并打开桌面版")) {
                model.copy((folder.path as NSString).expandingTildeInPath)
                model.launch(.antigravityHome, at: folder.path)
            }
            RecallButton(L10n.text("取消"), role: .cancel) {}
        } message: { folder in
            Text(folder.multiple
                 ? L10n.text("多个 Antigravity 项目包含此目录，请在客户端选择需要的项目。")
                 : L10n.text("未匹配到已登记的项目。在桌面版新建项目并添加文件夹，按 ⇧⌘G 粘贴目录。登记后可从 Recall 直接进入。"))
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: .recallProjectReported)) { _ in
            model.refresh()
        }
        .onChange(of: desk?.request, initial: true) { _, value in
            if let desk, value != nil { model.showDesk(desk); desk.request = nil }
        }
        .onChange(of: model.searching) { if model.searching { desk?.visible = false } }
        .onChange(of: phase) { _, value in
            if value == .active {
                model.updatePomodoro(.checkDeadline)
                model.updateTimer(.checkDeadline)
                model.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in model.refresh() }
    }

    private var conversationDestination: ConversationCenter.Destination? {
        guard model.overlay == nil, !model.busy, model.collectionPanel == nil,
              model.credentialPage?.browsing != false else { return nil }
        return conversations?.destination
    }

    private func openConversationDestination(_ target: ConversationCenter.Destination) {
        conversations?.destination = nil
        desk?.visible = false
        switch target {
        case .task(let id): model.open(id: id)
        case .tasks:
            if let feature = model.workspace.feature(.tasks) {
                model.select(feature, grouped: false)
            }
        }
    }

    private var canShowWebNotice: Bool {
        phase == .active && model.overlay == nil && model.collectionPanel == nil &&
        !model.busy && activeToast.wrappedValue == nil
    }

    private var activeToast: Binding<RecallToast?> {
        guard model.collectionPanel == nil else { return .constant(nil) }
        if model.toast != nil {
            if model.toast?.undo != nil, model.overlay != nil || (model.noteSession != nil && !model.inNoteLibrary) {
                return .constant(nil)
            }
            return Bindable(model).toast
        }
        guard let credentials, credentials.browsing, model.overlay == nil || model.showingPluginSettings else { return .constant(nil) }
        return Bindable(credentials).toast
    }

    private func main(_ metrics: Metrics) -> some View {
        VStack(spacing: 0) {
            if let session = model.noteSession, !model.inNoteLibrary,
               let feature = model.workspace[session.original.id.feature] {
                NoteLibrary(model: model, feature: feature, metrics: metrics)
            } else if let sites = model.sitePage {
                SitesView(desk: sites, metrics: metrics)
                    .id(ObjectIdentifier(sites))
            } else if let vault = model.credentialPage {
                CredentialsView(desk: vault, metrics: metrics)
            } else if let destination = model.pluginPage, let host = model.workspace.externalPlugins {
                PluginPanel(model: model, host: host, plugin: destination.plugin, initial: destination.action,
                            metrics: metrics, preview: { model.sheet = .edit($0) })
                    .id(destination.id)
            } else if let feature = model.active {
                if model.inNoteLibrary {
                    NoteLibrary(model: model, feature: feature, metrics: metrics)
                } else {
                    PageHeader(model: model, feature: feature, metrics: metrics, grouped: $grouped)
                        .background(Palette.surface, in: Rectangle())
                        .zIndex(1)
                    WorkspacePageError(model: model, metrics: metrics)
                    HStack(spacing: 0) {
                        if feature.layout == .bookmarks, model.route.detail != nil,
                           metrics.fitsCollectionList, !model.collectionListHidden {
                            CollectionDetailList(model: model)
                                .frame(width: metrics.collectionListWidth)
                            Divider()
                        }
                        if model.loading {
                            RecallLoading(L10n.text("正在加载页面"), delayed: true).frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            PageContent(model: model, feature: feature, metrics: metrics, shortcutAvailable: shortcutAvailable)
                                .clipped()
                                .transition(.opacity)
                                .id(ScrollKey(feature: model.route.feature, detail: model.route.detail, tab: model.route.tab))
                        }
                    }
                    .recallAnimation(Motion.selection, value: model.route.tab)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .disabled(model.searching)
        .accessibilityHidden(model.searching)
        .opacity(model.searching ? 0 : 1)
        .overlay {
            if model.searching {
                Launcher(model: model, metrics: metrics).transition(.opacity)
            }
        }
        .recallAnimation(Motion.hover, value: model.searching)
    }

    private struct ScrollKey: Hashable {
        let feature: FeatureID
        let detail: RecordID?
        let tab: PageTab
    }
}
