import AppKit
import SwiftUI
import RecallContracts

public extension EnvironmentValues {
    @Entry var credentialDesk: VaultDesk? = nil
}

@MainActor
public final class VaultClipboard {
    private static let marker = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private let board: NSPasteboard
    private var stamp: Int?
    private var expiry: Task<Void, Never>?

    public init(_ board: NSPasteboard = .general) { self.board = board }

    public static func protected(_ board: NSPasteboard) -> Bool {
        board.types?.contains(marker) == true
    }

    func put(_ text: String) throws {
        let item = NSPasteboardItem()
        guard item.setData(Data(), forType: Self.marker), item.setString(text, forType: .string) else {
            throw WorkspaceError.invalid(L10n.text("复制失败。"))
        }
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([item]) else { throw WorkspaceError.invalid(L10n.text("复制失败。")) }
        stamp = board.changeCount
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { self?.clear() }
        }
    }

    public func clear() {
        expiry?.cancel()
        if let stamp, board.changeCount == stamp, Self.protected(board) { board.clearContents() }
        stamp = nil
    }
}

@MainActor @Observable
public final class VaultDesk {
    static let pluginID = HostPlugin.credentials.rawValue
    public var didOpen: () -> Void = {}
    public var isPresented = false
    public var quickCreate: (UUID?) -> Void = { _ in }
    var showingDetail = false
    private var capturing = false
    var back: () -> Void = {}
    let vault: any CredentialVault
    private let reader: (any RecordReader)?
    private let clipboard: VaultClipboard
    private var snapshot: VaultSnapshot?
    private var operation: Task<Void, Never>?
    private var generation = UUID()
    public private(set) var reset = UUID()
    public var openProject: (UUID) -> Void = { _ in }
    public var reminders: ([Date]) -> Void = { _ in }
    var exists: Bool?
    var touchIDEnabled = false
    var touchIDAvailable = false
    var message: String?
    var toast: RecallToast?
    var notice: String? {
        get { toast?.message }
        set { toast = newValue.map { RecallToast($0) } }
    }
    var projects = [UUID: String]()
    var project: UUID?
    var environment = ""
    var search = ""
    var selected: UUID?
    enum Filter: String, CaseIterable {
        case all = "全部", favorites = "星标", recent = "最近"
        case expiring = "即将到期", expired = "已过期", unlinked = "未关联"
    }
    var filter = Filter.all
    var kind: CredentialKind?
    var editing: Credential?
    var importing = false
    var restoring = false
    public var browsing: Bool { editing == nil && !importing && !restoring }
    var busy: Bool { operation != nil || capturing }
    var unlocked: Bool { snapshot != nil }
    var items: [Credential] { snapshot?.items ?? [] }
    var environments: [String] { Set(items.map(\.environment).filter { !$0.isEmpty }).sorted() }
    var orderedProjects: [UUID] { projects.keys.sorted { (projects[$0] ?? "") < (projects[$1] ?? "") } }
    var filters: [Filter] { Filter.allCases }

    public init(vault: any CredentialVault, projects: (any RecordReader)?, clipboard: VaultClipboard) {
        self.vault = vault
        reader = projects
        self.clipboard = clipboard
    }

    var visible: [Credential] {
        items.filter { entry in
            guard project.map(entry.projects.contains) ?? true, environment.isEmpty || entry.environment == environment,
                  kind == nil || kind == entry.kind, entry.matches(search, projectNames: projects) else { return false }
            switch filter {
            case .favorites: return entry.favorite
            case .recent: return entry.lastUsed != nil
            case .expiring: return entry.due(within: 7) && !entry.due(within: -1)
            case .expired: return entry.due(within: -1)
            case .unlinked: return entry.projects.isEmpty
            case .all: return true
            }
        }.sorted {
            if filter == .recent { return ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
            if $0.favorite != $1.favorite { return $0.favorite }
            return $0.modified > $1.modified
        }
    }

    func related(to project: UUID) -> [Credential] {
        items.filter { $0.projects.contains(project) }.sorted { $0.modified > $1.modified }
    }

    func newCredential() {
        var item = Credential(kind: kind ?? .api, projects: Set([project].compactMap { $0 }))
        item.environment = environment
        editing = item
        message = nil
    }

    func capture(_ item: Credential) async throws {
        guard !busy else { throw WorkspaceError.invalid(L10n.text("凭据库正在处理其他操作，请稍后重试。")) }
        try item.validate()
        capturing = true
        defer { capturing = false }
        guard let snapshot else {
            try await vault.capture(item)
            return
        }
        let token = generation
        let updated = try await snapshot.writer.save(snapshot.items + [item], revision: snapshot.revision)
        guard token == generation else { return }
        self.snapshot = updated
        if item.expires != nil { schedule() }
        if browsing && isPresented { clearFiltersForSave(item) }
    }

    public func present(project id: UUID?, selecting: UUID? = nil, creating: Bool = false) {
        didOpen()
        guard !busy, browsing else { return }
        reset = UUID()
        clearFilters()
        project = id
        selected = selecting
        showingDetail = selecting != nil
        if creating && unlocked { newCredential() }
        if !unlocked {
            exists = nil
            run {
                let found = try await self.vault.exists()
                try Task.checkCancellation()
                let enabled = try await self.vault.touchIDEnabled()
                try Task.checkCancellation()
                self.touchIDAvailable = self.vault.supportsTouchID
                self.touchIDEnabled = enabled
                self.exists = found
                if found && enabled && self.touchIDAvailable {
                    try await self.authenticate(pin: "", backup: nil, touchID: true, enroll: false)
                }
            }
        } else { run { try await self.loadProjects() } }
    }

    func clearFilters() {
        search = ""
        selected = nil
        showingDetail = false
        project = nil
        environment = ""
        kind = nil
        filter = .all
        notice = nil
        message = nil
    }

    public func lock() {
        generation = UUID()
        operation?.cancel()
        operation = nil
        snapshot = nil
        editing = nil
        importing = false
        restoring = false
        projects = [:]
        let scope = project
        clearFilters()
        project = scope
        clipboard.clear()
        reset = UUID()
    }

    private func loadProjects() async throws {
        guard let reader else { return }
        let rows = try await reader.list(query: "")
        try Task.checkCancellation()
        projects = Dictionary(rows.map { ($0.id.key, $0.title) }, uniquingKeysWith: { a, _ in a })
    }

    func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        notice = nil
        message = nil
        let token = UUID()
        generation = token
        operation = Task {
            defer { if generation == token { operation = nil } }
            do {
                try Task.checkCancellation()
                try await work()
            } catch {
                if generation == token {
                    message = (error as? WorkspaceError)?.localizedDescription ?? L10n.text("操作失败，请检查文件和存储权限后重试。")
                }
            }
        }
    }

    func configure(pin: String?, touchID: Bool) {
        guard let snapshot else { return }
        run {
            let changed = try await snapshot.writer.configure(pin: pin, touchID: touchID, revision: snapshot.revision)
            try Task.checkCancellation()
            self.snapshot = changed
            self.touchIDEnabled = touchID
            self.notice = L10n.text("解锁方式已更新")
        }
    }

    func enter(pin: String, backup: Data?, touchID: Bool = false, enroll: Bool = false) {
        run { try await self.authenticate(pin: pin, backup: backup, touchID: touchID, enroll: enroll) }
    }

    private func authenticate(pin: String, backup: Data?, touchID: Bool, enroll: Bool) async throws {
        let unlocked: VaultSnapshot
        if touchID {
            unlocked = try await self.vault.unlockWithTouchID()
        } else if self.exists == false {
            unlocked = try await self.vault.create(pin: pin, backup: backup)
        } else {
            unlocked = try await self.vault.unlock(pin: pin)
        }
        try Task.checkCancellation()
        self.didOpen()
        self.snapshot = unlocked
        self.exists = true
        if unlocked.pendingCount > 0 {
            message = L10n.text("有 %@ 条暂存凭据未能合并，已保留原数据。", "\(unlocked.pendingCount)")
        }
        self.schedule()
        try await self.loadProjects()
        if enroll {
            do {
                let configured = try await unlocked.writer.configure(pin: nil, touchID: true, revision: unlocked.revision)
                try Task.checkCancellation()
                self.snapshot = configured
                self.touchIDEnabled = true
            } catch {
                try Task.checkCancellation()
                self.message = L10n.text("已创建 PIN，Touch ID 未启用。可在「设置 → 插件 → 凭据库」中重试。")
            }
        }
    }

    func schedule() {
        reminders(items.compactMap(\.expires))
    }

    func save(_ changes: [Credential], deleting: UUID? = nil, then: @escaping () -> Void) {
        guard let snapshot else { return }
        var updated = snapshot.items.filter { $0.id != deleting }
        let indices = Dictionary(uniqueKeysWithValues: updated.indices.map { (updated[$0].id, $0) })
        for item in changes {
            if let index = indices[item.id] { updated[index] = item }
            else { updated.append(item) }
        }
        run {
            let result = try await snapshot.writer.save(updated, revision: snapshot.revision)
            try Task.checkCancellation()
            self.snapshot = result
            if snapshot.items.compactMap(\.expires) != result.items.compactMap(\.expires) { self.schedule() }
            then()
        }
    }

    func edit(_ item: Credential) {
        var edited = item
        edited.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.environment = item.environment.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.modified = Date()
        save([edited]) {
            self.editing = nil
            self.clearFiltersForSave(edited)
            self.notice = L10n.text("已保存")
        }
    }

    func link(_ item: Credential, to project: UUID) {
        var linked = item
        linked.projects.insert(project)
        edit(linked)
    }

    func clearFiltersForSave(_ item: Credential) {
        let previous = project
        clearFilters()
        if let previous, item.projects.contains(previous) { project = previous }
        selected = item.id
        showingDetail = true
    }

    func copy(_ text: String, from entries: [Credential]) {
        guard !text.isEmpty, !busy else { return }
        do {
            try clipboard.put(text)
            let used = entries.map { entry in
                var item = entry
                item.lastUsed = Date()
                return item
            }
            save(used) { self.notice = L10n.text("已复制，30 秒后清除") }
        } catch { message = error.localizedDescription }
    }

    func exportBackup() {
        guard let snapshot else { return }
        guard let url = RecallFilePanel.save(name: "Recall-" + LocalDay.key() + ".recallvault",
                                            title: L10n.text("导出加密凭据库"), level: .modalPanel), unlocked else { return }
        run {
            let bytes = try await snapshot.writer.backup(revision: snapshot.revision)
            try Task.checkCancellation()
            try bytes.write(to: url, options: .atomic)
            self.notice = L10n.text("已导出，恢复时请使用当前 PIN")
        }
    }

    func pickFile(backup: Bool) throws -> Data? {
        guard let url = RecallFilePanel.open(title: backup ? L10n.text("选择加密备份") : L10n.text("选择 ENV 文件"),
                                            showHidden: !backup, level: .modalPanel).first else { return nil }
        let limit = (backup ? 16 : 1) * 1024 * 1024
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize, size <= limit,
              let data = try? Data(contentsOf: url), data.count <= limit else {
            throw WorkspaceError.invalid(L10n.text("无法读取文件，请检查格式、大小和权限。"))
        }
        return data
    }
}
