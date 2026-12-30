import Foundation
import SwiftUI
import RecallContracts

@MainActor @Observable
public final class AssistantDesk {
    public let workspace: Workspace
    public let service: any BotServing
    public private(set) var snapshot = BotSnapshot()
    public var visible = false
    public var selected = BotProfile.primary
    public var request: UUID?
    public var issue: String?
    public var quick: (() -> Void)?
    private(set) var progress = [UUID: (steps: [BotStep], text: String)]()
    private(set) var activities = [UUID: BotActivity]()

    public func receive(_ id: UUID, activity: BotActivity) {
        guard running.contains(where: { $0.id == id }) else { return }
        activities[id] = activity
    }

    public func receive(_ id: UUID, steps: [BotStep], text: String) {
        guard running.contains(where: { $0.id == id }) else { return }
        progress[id] = (steps, text)
    }
    public var settingsChanged: ((BotSnapshot) -> Void)?
    public var askPermission: (() async -> Bool)?
    public var handled: ((BotRun) -> Void)?
    var page = Page.chat
    var needsFilter: Bool?
    public var viewingConversation: Bool { visible && page == .chat && query.isEmpty }

    func showInbox(needsMe: Bool? = nil) {
        needsFilter = needsMe
        page = .inbox
    }
    var sheet: Panel?
    var pendingDeletion: (profile: BotProfile, book: BotBook)?
    var filter = ""
    var query = ""
    var history = [BotRun]()
    var canLoadMore = false
    var focusRun: UUID?
    private var refreshID = UUID()
    private var historyID = UUID()
    @ObservationIgnored private var inputs = [UUID: BotInput]()
    @ObservationIgnored private var quickInputs = [UUID: BotInput]()
    var quickJob: UUID?
    private var draftChat = BotJob(name: L10n.text("新对话"))
    private var quickDraft = BotJob(name: L10n.text("快捷交办"))
    var composingNew: Bool { selected == draftChat.id }
    var quickTarget: BotJob { jobs.first { $0.id == quickJob } ?? quickDraft }

    public func newChat() {
        filter = ""
        select(draftChat.id)
    }

    func isFresh(_ id: UUID) -> Bool { id == draftChat.id || id == quickDraft.id }

    func sent(_ id: UUID) {
        if id == quickDraft.id {
            quickDraft = BotJob(name: L10n.text("快捷交办"))
            quickInputs[id] = nil
        }
        if id == draftChat.id { draftChat = BotJob(name: L10n.text("新对话")) }
    }
    public var notifications: [BotRun] { snapshot.runs.filter(\.unread) }
    public var running: [BotRun] { snapshot.runs.filter(\.active) }
    var hasUnfinishedWork: Bool {
        !running.isEmpty || [inputs, quickInputs].contains { group in
            group.values.contains { $0.busy || $0.valid || $0.proposed != nil }
        }
    }
    public var jobs: [BotJob] { snapshot.book.jobs }
    public var job: BotJob {
        if composingNew { return draftChat }
        return jobs.first(where: { $0.id == selected }) ?? BotJob(id: BotProfile.primary, name: "Recall")
    }
    var bot: BotProfile { snapshot.book.bots.first(where: { $0.id == job.bot }) ?? BotProfile(name: "Recall") }
    var input: BotInput { inputFor(selected, quick: false) }
    var displayed: [BotRun] {
        switch page {
        case .inbox: notifications
        case .running: running
        case .results: history.filter { ($0.toolCards.isEmpty || $0.hasToolAnswer == true) && ($0.status == .done || $0.status == .question) }
        case .materials: history.filter { !$0.materials.isEmpty }
        case .chat: Array(history.reversed())
        }
    }

    enum Page: String { case chat = "对话", results = "成果", materials = "资料", inbox = "消息", running = "后台任务" }
    enum Panel: Identifiable {
        case profile(BotProfile), job(BotJob), preferences, source(BotMaterial), use(BotRun), skill(BotRun)
        var id: String {
            switch self {
            case .profile: "profile"
            case .job: "job"
            case .preferences: "preferences"
            case .source: "source"
            case .use: "use"
            case .skill: "skill"
            }
        }
    }

    public init(workspace: Workspace, service: any BotServing) {
        self.workspace = workspace
        self.service = service
    }

    func inputFor(_ id: UUID, quick: Bool) -> BotInput {
        if let existing = quick ? quickInputs[id] : inputs[id] { return existing }
        let input = BotInput()
        if quick { quickInputs[id] = input } else { inputs[id] = input }
        return input
    }

    public func reload() async {
        let key = UUID()
        refreshID = key
        do {
            let state = try await service.snapshot()
            guard key == refreshID else { return }
            snapshot = state
            let active = Set(running.map(\.id))
            progress = progress.filter { active.contains($0.key) }
            activities = activities.filter { active.contains($0.key) }
            settingsChanged?(state)
            if !composingNew && !jobs.contains(where: { $0.id == selected }) {
                selected = BotProfile.primary
                query = ""
                focusRun = nil
                history = []
            }
            if let quickJob, !jobs.contains(where: { $0.id == quickJob }) { self.quickJob = nil }
            if visible { await load() }
        } catch { issue = L10n.text("无法读取助手工作记录。") }
    }

    func load(more: Bool = false) async {
        if composingNew {
            history = []
            canLoadMore = false
            return
        }
        let key = UUID()
        historyID = key
        let job = selected
        let anchor = more ? history.last?.id : nil
        do {
            var rows = try await service.history(job: job, query: query, before: anchor)
            let wanted = focusRun
            var hasMore = rows.count == 40
            while !more && hasMore && (rows.count < history.count || (wanted != nil && !rows.contains(where: { $0.id == wanted }))) {
                guard key == historyID else { return }
                let batch = try await service.history(job: job, query: query, before: rows.last?.id)
                hasMore = batch.count == 40
                rows += batch
            }
            guard key == historyID, job == selected else { return }
            if more { history += rows } else { history = rows }
            canLoadMore = hasMore
        } catch { if !Task.isCancelled { issue = L10n.text("无法读取对话。") } }
    }

    public func show(_ run: BotRun? = nil) {
        if let run {
            select(run.job)
            focusRun = run.id
            perform(.read(run.id))
        } else {
            showInbox()
        }
        request = UUID()
    }

    public func selectNotification(job: UUID, run: UUID?) {
        select(job)
        focusRun = run
        request = UUID()
    }

    func select(_ id: UUID) {
        if selected != id || !query.isEmpty { history = [] }
        selected = id
        focusRun = nil
        query = ""
        page = .chat
        Task { await load() }
    }

    public func perform(_ action: BotCommand) {
        Task {
            do {
                let item: BotRun?
                if case .read(let id) = action {
                    item = notifications.first { $0.id == id } ?? history.first { $0.id == id }
                } else { item = nil }
                try await service.perform(action)
                if let item { handled?(item) }
                await reload()
            } catch { issue = error.localizedDescription }
        }
    }

    func save(_ book: BotBook, token: String? = nil) async throws {
        if book.settings.desktop && !snapshot.book.settings.desktop {
            guard await askPermission?() == true else {
                throw WorkspaceError.invalid(L10n.text("请在系统设置中允许 Recall 通知，或关闭桌面通知后保存。"))
            }
        }
        try await service.perform(.save(book, token: token))
        await reload()
    }

    func saveJob(_ draft: BotJob, in original: BotBook) async throws {
        var job = draft
        var book = original
        if job.schedule == .watch || job.schedule == .manual { job.reminder = false }
        if !job.requiresConsent {
            job.authorized = false
            job.sources = []
            job.address = ""
            job.stopWhen = ""
        }
        if job.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            job.name = String(job.goal.prefix(26))
        }
        if let i = book.jobs.firstIndex(where: { $0.id == job.id }) { book.jobs[i] = job }
        else { book.jobs.append(job) }
        try await save(book)
        select(job.id)
    }

    func setPaused(_ job: BotJob) {
        var book = snapshot.book
        guard let index = book.jobs.firstIndex(of: job) else { return }
        book.jobs[index].paused.toggle()
        perform(.save(book, token: nil))
    }

    func deleteProfile(_ profile: BotProfile, from original: BotBook) async throws {
        guard profile.id != BotProfile.primary, original.bots.contains(profile) else {
            throw WorkspaceError.conflict
        }
        var book = original
        book.bots.removeAll { $0.id == profile.id }
        book.jobs.removeAll { $0.bot == profile.id }
        try await save(book)
        for job in original.jobs where job.bot == profile.id {
            inputs[job.id] = nil
            quickInputs[job.id] = nil
        }
    }

    enum Destination: String, CaseIterable {
        case note = "新建笔记", task = "新建待办", appendNote = "追加至笔记"
        case project = "追加至项目文档", memory = "助手记忆"

        var target: FeatureLayout? {
            switch self {
            case .appendNote: .notes
            case .project: .projects
            default: nil
            }
        }
    }

    func adopt(_ text: String, title: String, to destination: Destination,
               target: WorkspaceRecord?, botID: UUID, book: BotBook) async throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WorkspaceError.invalid(L10n.text("请填写要采用的内容。"))
        }
        if destination == .memory {
            var updated = book
            guard let index = updated.bots.firstIndex(where: { $0.id == botID }) else { throw WorkspaceError.conflict }
            updated.bots[index].memory += "\n" + text
            try await save(updated)
            return
        }
        var draft: Draft
        if let layout = destination.target {
            guard let target, workspace[target.id.feature]?.layout == layout else {
                throw WorkspaceError.invalid(L10n.text("请选择目标记录。"))
            }
            draft = Draft(editing: target)
            let field = layout == .notes ? "body" : "document"
            draft.values[field] = (target.values[field] ?? "") + "\n\n" + text
        } else {
            let layout: FeatureLayout = destination == .task ? .tasks : .notes
            guard let owner = workspace.feature(layout) else { throw WorkspaceError.unavailable }
            draft = owner.draft(text: text)
            if layout == .notes {
                draft.values["title"] = title
                draft.values["kind"] = NoteKind.article.rawValue
            }
        }
        _ = try await workspace.save(draft)
    }
}

@MainActor @Observable
final class BotInput {
    var text = ""
    var materials = [BotMaterial]()
    var proposed: BotJob?
    var error: String?
    var busy = false
    var folder: URL?
    var modelID: String?
    var mode = BotMode.chat {
        didSet {
            if mode == .chat { selectFolder(nil) }
        }
    }
    var shareNames = false
    var shareText = false

    func selectFolder(_ url: URL?) {
        folder = url
        shareNames = false
        shareText = false
        if mode == .create { mode = .assist }
    }
    var valid: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !materials.isEmpty }

    func append(_ material: BotMaterial) {
        guard !materials.contains(where: { $0.title == material.title && $0.text == material.text }) else { return }
        materials.append(material)
    }

    func importFiles(_ urls: [URL], workspace: Workspace) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                for url in urls {
                    guard let adapter = workspace.knowledge?.adapters.first(where: { $0.extensions.contains(url.pathExtension.lowercased()) }) else {
                        throw WorkspaceError.invalid(L10n.text("支持 TXT、Markdown、JSON、PDF 和图片。"))
                    }
                    let item = try await adapter.preview(url)
                    var source = BotMaterial(title: item.title, text: item.text)
                    source.kind = url.pathExtension.lowercased()
                    append(source)
                }
            } catch { self.error = (error as? WorkspaceError)?.errorDescription ?? L10n.text("文件读取失败，已保留现有材料。") }
        }
    }

    func readLink(_ link: CapturedLink, workspace: Workspace) {
        guard !busy, let url = URL(string: link.address), let provider = workspace.provider(for: link.address) else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let page = try await provider.read(url)
                var source = BotMaterial(title: page.title, text: [page.description, page.text].joined(separator: "\n"))
                source.kind = "web"
                append(source)
            } catch { self.error = L10n.text("无法读取这个公开网页。") }
        }
    }

    func send(to desk: AssistantDesk, job: UUID, messageOnly: Bool = false, completion: @escaping () -> Void) {
        guard !busy, valid else { return }
        var run = BotRun(job: job, text: text, materials: materials)
        run.mode = mode
        run.modelID = modelID
        run.messageOnly = messageOnly || mode == .chat
        run.localFolder = folder
        run.shareNames = shareNames
        run.shareText = shareText
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let fresh = desk.isFresh(job)
                try await desk.service.perform(fresh ? .sendTemporary(run) : .send(run))
                if fresh { desk.sent(job) }
                if text == run.text { text = "" }
                if folder == run.localFolder { selectFolder(nil) }
                materials.removeAll { run.materials.contains($0) }
                await desk.reload()
                completion()
            } catch { self.error = error.localizedDescription }
        }
    }
}
