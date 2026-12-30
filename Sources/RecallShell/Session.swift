import AppKit
import Observation
import ServiceManagement
import RecallContracts
import RecallDesignSystem

@MainActor @Observable
final class Session {
    @ObservationIgnored private var siteMonitor: Task<Void, Never>?

    deinit { siteMonitor?.cancel() }

    private var sites: (any SiteServing)?
    private(set) var proximity: (any ProximityServing)?
    private(set) var conversations: ConversationCenter?
    @ObservationIgnored private var island: IslandController?

    func activatePlugins(_ enabled: Set<HostPlugin>) -> (VaultDesk?, (any SiteServing)?) {
        if enabled.contains(.sites) {
            if sites == nil, let service = workspace?.makeSites?() {
                sites = service
                siteMonitor = Task { await service.monitor() }
            }
        } else {
            siteMonitor?.cancel()
            siteMonitor = nil
            sites = nil
        }
        if enabled.contains(.credentials) != (credentials != nil) {
            configureCredentials(enabled: enabled.contains(.credentials))
        }
        return (credentials?.desk, sites)
    }

    let loginItem = LoginItemSettings(read: {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        // A newly installed app may have no login item to look up yet.
        case .notRegistered, .notFound: return .disabled
        case .requiresApproval: return .requiresApproval
        @unknown default: return .unavailable
        }
    }, update: { enabled in
        if enabled { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
    }, openSettings: SMAppService.openSystemSettingsLoginItems)

    var credentialRequest: UUID?
    var settingsRequested = false
    var openWorkspace: (() -> Void)?
    private(set) var workspaceShortcutAvailable = false
    @ObservationIgnored private lazy var workspaceShortcut = GlobalShortcut(.workspace) { [weak self] in
        self?.openWorkspace?()
    }
    private(set) var credentialsAvailable = false
    private(set) var newCredentialAvailable = false
    private let credentialCapture = CredentialCapture()
    @ObservationIgnored private lazy var newCredentialShortcut = GlobalShortcut(.newCredential) { [weak self] in
        self?.newCredential()
    }
    private(set) var credentials: CredentialSession?
    @ObservationIgnored private lazy var credentialsShortcut = GlobalShortcut(.credentials) { [weak self] in
        self?.showCredentials()
    }

    private func configureCredentials(enabled: Bool) {
        guard enabled else {
            credentialRequest = nil
            credentialsShortcut.unregister()
            newCredentialShortcut.unregister()
            newCredentialAvailable = false
            credentialsAvailable = false
            credentialCapture.clear()
            credentialCapture.desk = nil
            credentials?.shutdown()
            credentials = nil
            return
        }
        if credentials == nil, let workspace, let vault = workspace.makeVault?() {
            credentials = CredentialSession(vault: vault, projects: workspace.feature(.projects)?.reader)
            credentialCapture.desk = credentials?.desk
            credentials?.desk.quickCreate = { [weak self] project in self?.newCredential(project: project) }
        }
        credentialsAvailable = credentialsShortcut.register(shortcuts)
        newCredentialAvailable = newCredentialShortcut.register(shortcuts)
    }

    func newCredential(project: UUID? = nil) {
        guard credentials != nil else { return }
        credentialCapture.begin(project: project)
        capture()
    }

    func showCredentials() {
        guard credentials != nil else { return }
        credentialRequest = UUID()
        openWorkspace?()
    }

    private(set) var desk: AssistantDesk?
    private(set) var delegateAvailable = false
    @ObservationIgnored private var assistantPanel: CapturePanel?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var wake: Task<Void, Never>?
    @ObservationIgnored private let notifications = AssistantNotifications()
    @ObservationIgnored let countdown = CountdownNotifications()
    @ObservationIgnored private lazy var delegateKey = GlobalShortcut(.delegate) { [weak self] in self?.delegateWork() }

    func delegateWork() {
        guard let desk else { return }
        if assistantPanel == nil {
            assistantPanel = CapturePanel(desk: desk) { [weak self] in
                self?.assistantPanel?.orderOut(nil)
                self?.assistantPanel = nil
            }
        }
        assistantPanel?.present()
    }

    func startDesk(open: @escaping (BotRun?) -> Void) {
        guard let workspace, let service = workspace.assistant, desk == nil else { return }
        let desk = AssistantDesk(workspace: workspace, service: service)
        desk.newChat()
        self.desk = desk
        desk.quick = { [weak self] in self?.delegateWork() }
        delegateAvailable = delegateKey.register(shortcuts)
        notifications.install(desk)
        notifications.openCredentials = { [weak self] in self?.showCredentials() }
        notifications.open = open
        listener = Task { [weak self, weak desk] in
            do {
                let updates = try await service.connect()
                await desk?.reload()
                for await event in updates {
                    guard let self, let desk else { break }
                    switch event {
                    case .changed: await desk.reload()
                    case .activity(let id, let value): desk.receive(id, activity: value)
                    case .progress(let id, let steps, let text):
                        desk.receive(id, steps: steps, text: text)
                    case .problem(let message): desk.issue = message
                    case .alert(let run, let job): await self.notifications.alert(run, job: job)
                    }
                }
            } catch { desk?.issue = L10n.text("助手启动失败，请重新打开 Recall。") }
        }
        wake = Task {
            for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didWakeNotification) {
                try? await service.perform(.wake)
            }
        }
    }
    @ObservationIgnored let webNotices = WebNotices()
    var requestedWebItem: WebDestination?
    func showWebMessage(_ message: String) { webNotices.message(message) }
    private(set) var workspace: Workspace?
    private(set) var loading = false
    private(set) var failure: String?
    var quickEntry = false
    private(set) var clipAvailable = false
    private(set) var screenshotAvailable = false
    @ObservationIgnored private lazy var screenshotShortcut = GlobalShortcut(.screenshot) { [weak self] in
        self?.screenshot()
    }
    @ObservationIgnored private var capturing = false
    @ObservationIgnored private var screenshotPanel: CapturePanel?
    @ObservationIgnored private var selectedTexts = [String]()
    private(set) var browserAvailable = false
    @ObservationIgnored private lazy var browserShortcut = GlobalShortcut(.browser) { [weak self] in self?.bookmarkPage() }
    private(set) var quickAvailable = false
    @ObservationIgnored private lazy var quick = GlobalShortcut(.quick) { [weak self] in self?.capture(compact: true) }
    private(set) var temporaryNoteAvailable = false
    @ObservationIgnored private(set) var temporaryNotePanel: TemporaryNotePanel?
    @ObservationIgnored private lazy var temporaryNoteShortcut = GlobalShortcut(.temporaryNote) { [weak self] in
        self?.showTemporaryNote()
    }
    @ObservationIgnored private lazy var clipShortcut = GlobalShortcut(.clip) { [weak self] in self?.clip() }
    private(set) var shortcutAvailable = false
    private(set) var externalChange = 0
    @ObservationIgnored private var panel: CapturePanel?
    @ObservationIgnored private lazy var shortcut = GlobalShortcut { [weak self] in self?.capture() }

    var completionMessage: String?
    private var pendingLinks = [URL]()

    func receive(_ url: URL) {
        guard url.scheme == "recall-task" else { return }
        guard let workspace else {
            pendingLinks.append(url)
            return
        }
        Task {
            do {
                guard let handoff = workspace.handoff else { throw WorkspaceError.unavailable }
                _ = try await handoff.complete(using: url)
                externalChange += 1
            } catch {
                completionMessage = L10n.text("回写失败。请检查任务是否已修改、完成或撤销授权。")
            }
        }
    }

    private(set) var shortcuts = UserDefaults.standard.string(forKey: ShortcutMap.preference)
        .flatMap(ShortcutMap.init(rawValue:)) ?? ShortcutMap(legacy: .standard)

    var captureActions: [ConversationCenter.QuickAction] {
        func item(_ key: GlobalShortcut, _ available: Bool, _ title: String, _ symbol: String) -> ConversationCenter.QuickAction {
            let hint = available ? shortcuts[key.command].hint : nil
            return (key.command, MenuBarPanel.Item(title, symbol, hint: hint) { key.action() })
        }
        return [
            item(quick, quickAvailable, L10n.text("随手记"), "Feather"),
            item(shortcut, shortcutAvailable, L10n.text("快速记录"), "SquarePen"),
            item(screenshotShortcut, screenshotAvailable, L10n.text("截取屏幕区域…"), "viewfinder"),
            item(temporaryNoteShortcut, temporaryNoteAvailable, L10n.text("临时笔记"), "note.text"),
            item(browserShortcut, browserAvailable, L10n.text("收藏当前网页"), "Bookmark"),
            item(clipShortcut, clipAvailable, L10n.text("收集选文或剪贴板"), "doc.on.clipboard")
        ]
    }

    var unavailableShortcuts: Set<ShortcutAction> {
        var states: [ShortcutAction: Bool] = [
            .workspace: workspaceShortcutAvailable, .capture: shortcutAvailable, .quick: quickAvailable,
            .clip: clipAvailable, .temporaryNote: temporaryNoteAvailable, .browser: browserAvailable,
            .screenshot: screenshotAvailable
        ]
        if desk != nil { states[.delegate] = delegateAvailable }
        if credentials != nil {
            states[.credentials] = credentialsAvailable
            states[.newCredential] = newCredentialAvailable
        }
        return Set(states.compactMap { action, available in
            !available && shortcuts[action].enabled ? action : nil
        })
    }

    func installShortcut(_ updated: ShortcutMap? = nil) {
        if let updated {
            // Release changed combinations first so reset can swap two bindings.
            let keys = [workspaceShortcut, shortcut, temporaryNoteShortcut, quick, clipShortcut, screenshotShortcut,
                        delegateKey, browserShortcut, credentialsShortcut, newCredentialShortcut]
            for key in keys where updated[key.command] != shortcuts[key.command] {
                key.unregister()
            }
            shortcuts = updated
        }
        workspaceShortcutAvailable = workspaceShortcut.register(shortcuts)
        shortcutAvailable = shortcut.register(shortcuts)
        temporaryNoteAvailable = temporaryNoteShortcut.register(shortcuts)
        quickAvailable = quick.register(shortcuts)
        clipAvailable = clipShortcut.register(shortcuts)
        screenshotAvailable = screenshotShortcut.register(shortcuts)
        if desk != nil { delegateAvailable = delegateKey.register(shortcuts) }
        browserAvailable = browserShortcut.register(shortcuts)
        if credentials != nil { configureCredentials(enabled: true) }
    }

    func bookmarkPage() {
        guard let workspace else { return }
        if let panel { panel.present(); return }
        do {
            let draft = try BrowserCapture.current().draft(in: workspace)
            let settings = UserDefaults.standard
            guard settings.bool(forKey: "recall.browser.instant") else {
                capture(initial: draft)
                return
            }
            Task {
                do {
                    let saved = try await workspace.save(draft)
                    externalChange += 1
                    showWebMessage(saved.values["webJob"] == "analyze" ? L10n.text("已收藏，正在读取并分析") : L10n.text("已收藏当前网页"))
                } catch {
                    capture(initial: draft, message: (error as? DuplicateBookmark)?.errorDescription ?? L10n.text("收藏失败，请重试。"))
                }
            }
        } catch {
            capture(initial: workspace.feature(.bookmarks)?.draft(), message: error.localizedDescription)
        }
    }

    func screenshot() {
        if let screenshotPanel { screenshotPanel.present(); return }
        guard !capturing, let workspace, let recognition = workspace.recognition else { return }
        capturing = true
        Task { [self] in
            defer { capturing = false }
            do {
                guard let image = try await recognition.captureRegion() else { return }
                screenshotPanel = CapturePanel(workspace: workspace, screenshot: image) { [weak self] saved in
                    guard let self else { return }
                    if saved { self.externalChange += 1 }
                    self.screenshotPanel?.orderOut(nil)
                    self.screenshotPanel = nil
                }
                screenshotPanel?.present()
            } catch {
                showWebMessage(L10n.text("截图失败，请重试。"))
                openWorkspace?()
            }
        }
    }

    func receiveSelection(_ text: String) {
        selectedTexts.append(text)
        presentSelection()
    }

    private func presentSelection() {
        guard let workspace, let text = selectedTexts.first else { return }
        if let panel { panel.present(); return }
        guard let note = try? workspace.capture(text, kind: .notes) else { return }
        selectedTexts.removeFirst()
        capture(initial: note)
    }

    func clip() {
        guard let workspace else { return }
        if let panel {
            panel.present()
            return
        }
        do {
            capture(initial: try ClipInput.draft(workspace: workspace))
        } catch {
            capture(initial: workspace.feature(.notes)?.draft(), message: error.localizedDescription)
        }
    }

    func showTemporaryNote() {
        if temporaryNotePanel == nil {
            temporaryNotePanel = TemporaryNotePanel { [weak self] in self?.temporaryNotePanel = nil }
        }
        temporaryNotePanel?.present()
    }

    func capture(initial: Draft? = nil, message: String? = nil, compact: Bool = false) {
        guard let workspace else {
            quickEntry = true
            return
        }
        if panel == nil {
            panel = CapturePanel(workspace: workspace, initial: initial, message: message, compact: compact,
                                 capture: credentialCapture, dismiss: { [weak self] in
                self?.closePanel()
            }, saved: { [weak self] in
                self?.externalChange += 1
                self?.closePanel()
            })
        }
        panel?.present()
    }

    private func closePanel() {
        panel?.orderOut(nil)
        panel = nil
        credentialCapture.clear()
        presentSelection()
    }

    func checkForCapture() throws {
        if panel != nil || capturing || screenshotPanel != nil || assistantPanel != nil ||
            temporaryNotePanel != nil || !selectedTexts.isEmpty {
            throw UpdateError.pendingWork
        }
    }

    // Loading and notification listeners belong to the session even if the
    // first window closes while the database is still opening.
    func startSession(using start: @escaping @Sendable () async throws -> Workspace) {
        guard workspace == nil, !loading else { return }
        if AppRestart.waitingForPreviousInstance {
            loading = true
            Task {
                // The previous instance owns the database, shortcuts and scheduled work until it exits.
                let deadline = ContinuousClock.now + .seconds(30)
                while AppRestart.waitingForPreviousInstance {
                    guard ContinuousClock.now < deadline else {
                        NSApp.terminate(nil)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                loading = false
                startSession(using: start)
            }
            return
        }
        notifications.openCountdown = { [weak self] in self?.openWorkspace?() }
        notifications.install()
        installShortcut()
        Task { [self] in
            await load(using: start)
            guard let workspace else { return }
            if let makeProximity = workspace.makeProximity {
                proximity = makeProximity(MacProximitySystem { [weak self] in
                    self?.credentials?.desk.lock()
                })
                proximity?.restore()
            }
            if let center = ConversationCenter(workspace: workspace, open: ConversationOpener.open) {
                conversations = center
                center.quickActions = captureActions
                center.icon = { source in
                    ConversationOpener.application(source).map { NSWorkspace.shared.icon(forFile: $0.path) }
                }
                island = IslandController(center: center)
                center.showWorkspace = { [weak self] in self?.openWorkspace?() }
                center.didSave = { [weak self] in self?.externalChange += 1 }
                center.start()
            }
            webNotices.start(workspace: workspace) { [weak self] id in
                self?.requestedWebItem = id
                self?.openWorkspace?()
            }
            startDesk { [weak self] run in
                if let run { self?.desk?.show(run) }
                self?.openWorkspace?()
            }
        }
    }

    func load(using start: @Sendable () async throws -> Workspace) async {
        guard !loading, workspace == nil else { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            workspace = try await start()
            presentSelection()
            for url in pendingLinks { receive(url) }
            pendingLinks.removeAll()
        } catch {
            failure = error.localizedDescription
        }
    }
}
