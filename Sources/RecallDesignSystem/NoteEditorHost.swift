import AppKit
import SwiftUI
import RecallContracts

// One instance per opening. A refresh can replace the reading snapshot, never the editing base.
@MainActor @Observable
final class NoteEditSession {
    private(set) var original: Draft
    private(set) var restoredFrom: Int?
    var draft: Draft
    enum Mode { case edit, inline, split, preview }
    enum Submission: Equatable { case save(Bool), reload }
    enum Panel: String, Identifiable {
        case metadata, summary
        var id: String { rawValue }
    }

    let commands = NoteCommands()
    var mode = Mode.edit
    var focusMode = false
    var panel: Panel?
    var templateRequest: Int?
    var processing = false
    var generating = false
    var submission: Submission?
    var locked: Bool { saving || submission != nil }
    private(set) var saving = false
    private(set) var conflicted = false
    @ObservationIgnored private var automaticRecognitionPending: Bool
    var failure: String?
    var confirming = false
    private var departure: (() -> Void)?
    @ObservationIgnored weak var window: NSWindow?

    init(_ draft: Draft, restoredFrom: Int? = nil, current: WorkspaceRecord? = nil) {
        self.original = current.map(Draft.init(editing:)) ?? draft
        self.draft = draft
        self.restoredFrom = restoredFrom
        automaticRecognitionPending = draft.image != nil
    }

    func switchMode(_ mode: Mode) {
        guard !locked, !processing, !confirming, !Self.composing(in: window) else { return }
        self.mode = mode
    }

    func takeAutomaticRecognition() -> Bool {
        defer { automaticRecognitionPending = false }
        return automaticRecognitionPending
    }

    private func comparable(_ values: Values) -> Values {
        var result = values
        for key in ["title", "summary", "body", "projectID"] where result[key] == "" { result[key] = nil }
        result["tags"] = NoteTags.parse(values["tags"] ?? "").joined(separator: " ")
        result["pinned"] = values["pinned"] ?? "0"
        result["kind"] = values["kind"] ?? NoteKind.article.rawValue
        return result
    }

    var dirty: Bool {
        if draft.image != original.image || comparable(draft.values) != comparable(original.values) { return true }
        guard draft.expectedRevision == nil else { return false }
        return draft.image != nil || ["title", "body", "summary", "sources"].contains { !(draft.values[$0] ?? "").isEmpty }
    }

    var canSave: Bool { !conflicted && (draft.expectedRevision == nil || dirty) }

    var draftText: String {
        var parts = ["title", "body"].compactMap { draft.values[$0] }.filter { !$0.isEmpty }
        if let tags = draft.values["tags"], !tags.isEmpty { parts.append(L10n.text("标签：") + tags) }
        if let summary = draft.values["summary"], !summary.isEmpty { parts.append(L10n.text("摘要：") + summary) }
        return parts.joined(separator: "\n\n")
    }

    func accept(_ record: WorkspaceRecord) {
        // TextKit can redo a paste that was undone just before saving.
        let pending = draft.noteFiles
        original = Draft(editing: record)
        draft = original
        if !pending.isEmpty && !conflicted {
            let saved = NoteFile.keys(in: record.values["body"] ?? "")
            draft.noteFiles = pending.filter { !saved.contains($0.key) }
        }
        restoredFrom = nil
        conflicted = false
        failure = nil
    }

    func updateDraftFolder(_ change: NoteChange, includingDraft id: RecordID?) {
        let current = draft.values["noteFolderID"]
        let wasDirty = dirty
        switch change {
        case .create(let folder, _) where id == draft.id:
            draft.values["noteFolderID"] = folder.id.uuidString
        case .dissolve(let folder, _) where current == folder.id.uuidString:
            draft.values["noteFolderID"] = nil
        case .linkFolder(let folder, _, let project) where current == folder.id.uuidString:
            draft.values["projectID"] = project?.uuidString
        default: return
        }
        if !wasDirty { original = draft }
    }

    // A drag commits only filing metadata. Keep unsaved text, pasted bytes and undo history.
    func acceptFiling(_ saved: WorkspaceRecord) {
        guard saved.id == original.id, let revision = original.expectedRevision,
              saved.revision == revision + 1, !conflicted else { return }
        var next = Draft(editing: saved)
        next.values = draft.values
        for key in ["noteFolderID", "projectID"] where saved.values[key] != original.values[key] {
            next.values[key] = saved.values[key]
        }
        next.image = draft.image
        next.noteFiles = draft.noteFiles
        next.noteInsightBody = draft.noteInsightBody
        original = Draft(editing: saved)
        draft = next
    }

    func reload(in workspace: Workspace) async {
        guard conflicted, !saving, !confirming, !Task.isCancelled, !Self.composing(in: window),
              let revision = draft.expectedRevision, let reader = workspace[draft.id.feature]?.reader else { return }
        let snapshot = draft
        saving = true
        defer { saving = false }
        do {
            let rows: [WorkspaceRecord]
            if let batch = reader as? any RecordBatchReading {
                rows = try await batch.records(keys: [snapshot.id.key])
            } else {
                rows = try await reader.list(query: "")
            }
            guard !Task.isCancelled else { return }
            guard let latest = rows.first(where: { $0.id == snapshot.id }), latest.revision > revision,
                  draft.id == snapshot.id, draft.expectedRevision == revision,
                  draft.values == snapshot.values, draft.image == snapshot.image, !Self.composing(in: window) else {
                failure = L10n.text("无法载入新版本，已保留草稿。")
                return
            }
            accept(latest)
        } catch {
            if !Task.isCancelled { failure = L10n.text("读取失败，已保留草稿。请重试。") }
        }
    }

    static func composing(in window: NSWindow? = nil) -> Bool {
        isComposingText(in: window)
    }

    func requestLeave(_ action: @escaping () -> Void) {
        guard !locked, !confirming, !Self.composing(in: window) else { return }
        guard dirty else { action(); return }
        departure = action
        confirming = true
    }

    func resolveLeave(discard: Bool) {
        let action = departure
        departure = nil
        confirming = false
        if discard { action?() }
    }

    var eligibleForOrganization: Bool {
        guard restoredFrom == nil, let body = draft.values["body"],
              draft.expectedRevision == nil || original.values["body"] != body else { return false }
        return NoteOrganization.applies(to: body)
    }

    func save(in workspace: Workspace, organize: Bool = false) async -> WorkspaceRecord? {
        guard canSave, !saving, !confirming, !Self.composing(in: window), !Task.isCancelled else { return nil }
        let snapshot = draft
        failure = nil
        saving = true
        defer { saving = false }
        do {
            let result = try await workspace.saveCapture(snapshot, organizingNote: organize && eligibleForOrganization)
            guard !Task.isCancelled, result.id == snapshot.id,
                  draft.values == snapshot.values, draft.image == snapshot.image else { return nil }
            return result
        } catch {
            guard !Task.isCancelled else { return nil }
            if case WorkspaceError.conflict = error, snapshot.expectedRevision != nil {
                conflicted = true
                failure = L10n.text("笔记已更新，当前草稿已保留。")
                return nil
            }
            failure = (error as? WorkspaceError)?.errorDescription ?? L10n.text("保存失败，输入已保留。请重试。")
            return nil
        }
    }
}

// Attach to the owner of the editor so a cached note remains protected when
// the quick capture panel switches types or search covers the main column.
struct NoteLeaveGuard: ViewModifier {
    let session: NoteEditSession?
    @Environment(\.dismissWindow) private var dismissWindow

    func body(content: Content) -> some View {
        content
            .recallConfirmation(L10n.text("放弃尚未保存的笔记修改？"), isPresented: Binding(
                get: { session?.confirming == true },
                set: { session?.confirming = $0 }
            )) {
                RecallButton(L10n.text("继续编辑"), role: .cancel) { session?.resolveLeave(discard: false) }
                RecallButton(L10n.text("放弃修改"), role: .destructive) { session?.resolveLeave(discard: true) }
            }
            .background {
                if let session {
                    NoteWindowContext(session: session).allowsHitTesting(false)
                    if #available(macOS 15, *) {
                        Color.clear
                            .windowDismissBehavior(session.locked ? .disabled : .automatic)
                            .dismissalConfirmationDialog(L10n.text("放弃尚未保存的笔记修改？"), shouldPresent: session.dirty) {
                                RecallButton(L10n.text("继续编辑"), role: .cancel) {}
                                RecallButton(L10n.text("放弃修改并关闭"), role: .destructive) { dismissWindow() }
                            }
                    }
                }
            }
    }
}

// A nonactivating capture panel can have marked text without an app key window.
private struct NoteWindowContext: NSViewRepresentable {
    let session: NoteEditSession

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.delegate.session = session
        session.window = view.window
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: NSView {
        let delegate = CloseDelegate()

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            detach()
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            delegate.session?.window = window
            // macOS 14 predates dismissalConfirmationDialog.
            if #available(macOS 15, *) { return }
            guard let window, window.delegate !== delegate else { return }
            delegate.original = window.delegate
            window.delegate = delegate
        }

        func detach() {
            if let window, window.delegate === delegate { window.delegate = delegate.original }
        }
    }

    final class CloseDelegate: NSObject, NSWindowDelegate {
        @MainActor weak var session: NoteEditSession?
        weak var original: (any NSWindowDelegate)?

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard let session, session.dirty || session.locked || NoteEditSession.composing(in: sender) else {
                return original?.windowShouldClose?(sender) ?? true
            }
            session.requestLeave { [weak self, weak sender] in
                guard let self, let sender, sender.delegate === self else { return }
                sender.delegate = original
                sender.performClose(nil)
            }
            return false
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            original
        }
    }
}

struct NoteEditorHost: View {
    let workspace: Workspace
    let session: NoteEditSession
    let projects: [WorkspaceRecord]
    // The quick capture panel supplies its own type switcher and close button.
    let metrics: Metrics?
    let cancel: () -> Void
    let didSave: (WorkspaceRecord) -> Void
    var inLibrary = false
    var updated: Date?

    @FocusState private var focus: String?
    @State private var organizationFailed = false
    @State private var confirmReload = false
    @State private var copyFeedback: String?

    private var caption: String {
        if let source = session.restoredFrom, let base = session.draft.expectedRevision {
            return L10n.text("恢复 v%@ · 基于 v%@", "\(source)", "\(base)")
        }
        if let revision = session.draft.expectedRevision { return L10n.text("编辑笔记 · 第 %@ 版", "\(revision)") }
        if let sources = session.draft.values["sources"] { return L10n.text("整理 %@ 条笔记", "\(sources.split(separator: ",").count)") }
        return L10n.text("新建笔记")
    }

    var body: some View {
        VStack(spacing: 0) {
            if let metrics, !inLibrary { header(metrics) }
            if let feature = workspace[session.draft.id.feature] {
                let inset = metrics?.inset ?? ControlMetrics.fieldGroupInset
                let reading = inLibrary && session.mode == .preview
                if let metrics, !reading {
                    heading(metrics)
                        .padding(.horizontal, inset)
                        .padding(.top, ControlMetrics.contentTop)
                }
                NoteBody(session: session, workspace: workspace, feature: feature, focused: $focus,
                         canSplit: metrics?.splitNote ?? false, inset: inset, readingMetrics: reading ? metrics : nil)
                    .padding(.top, reading ? 0 : (metrics == nil ? ControlMetrics.fieldVertical : ControlMetrics.inset))
                    .padding(.bottom, reading ? 0 : ControlMetrics.contentTop)
                if session.failure != nil || session.conflicted || organizationFailed || (inLibrary && isRecovery) {
                    feedback.padding(.horizontal, inset).padding(.bottom, ControlMetrics.fieldInset)
                }
                if let metrics, !reading {
                    NoteToolbar(session: session, metrics: metrics)
                }
            } else {
                EmptyState("FileText", L10n.text("笔记功能暂不可用"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(height: metrics == nil ? 438 : nil)
        .font(ContentFont.record).foregroundStyle(Palette.ink)
        .background(metrics == nil ? Palette.modal : .clear)
        .disabled(session.locked)
        .onChange(of: session.confirming) { _, confirming in
            if !confirming { focus = "body" }
        }
        .onAppear {
            if session.mode != .preview { focus = "body" }
        }
        .onDisappear {
            session.submission = nil
            session.resolveLeave(discard: false)
        }
        .onChange(of: session.draft.values) {
            copyFeedback = nil
            if session.dirty { organizationFailed = false }
            if !session.conflicted { session.failure = nil }
        }
        .task(id: session.submission) {
            guard let submission = session.submission else { return }
            let saved: WorkspaceRecord?
            switch submission {
            case .save(let requested):
                saved = await session.save(in: workspace, organize: requested)
                organizationFailed = requested && saved != nil && saved?.values["insight"] == nil
            case .reload:
                await session.reload(in: workspace)
                saved = nil
            }
            guard !Task.isCancelled, session.submission == submission else { return }
            session.submission = nil
            if let saved { didSave(saved) }
            else { focus = "body" }
        }
    }

    private func heading(_ metrics: Metrics) -> some View {
        let values = session.draft.values
        let title = values["title"] ?? ""
        let tags = NoteTags.combined(values).map { "# " + $0 }.joined(separator: "    ")
        let project = projects.first { $0.id.key.uuidString == values["projectID"] }
        return VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
            if session.mode != .preview || !title.isEmpty || focus == "title" {
                RecallTextField(L10n.text("添加标题"), text: Binding(
                    get: { session.draft.values["title"] ?? "" },
                    set: { session.draft.values["title"] = $0 }
                ), axis: .vertical, embedded: true)
                .font(ContentFont.projectTitle)
                .lineLimit(1...(metrics.short ? 2 : 3))
                .focused($focus, equals: "title")
                .accessibilityLabel(L10n.text("笔记标题"))
                .recallHelp(L10n.text("标题留空时使用正文首行"))
                .onSubmit {
                    session.switchMode(.edit)
                    focus = "body"
                }
            }
            HStack(spacing: ControlMetrics.fieldInset) {
                if let updated {
                    Text(updated, format: .dateTime.month().day().hour().minute()).fixedSize()
                } else {
                    Text(L10n.text("草稿")).fixedSize()
                }
                Text("·")
                RecallButton { session.panel = .metadata } label: {
                    HStack(spacing: ControlMetrics.fieldInset) {
                        if values["pinned"] == "1" { Glyph("Pin", 12) }
                        if let project { Text(verbatim: project.title) }
                        if !tags.isEmpty { Text(verbatim: tags) }
                        else if project == nil { Text(L10n.text("添加标签")) }
                    }
                    .frame(minHeight: ControlMetrics.compactHeight)
                }
                .buttonStyle(FlatButton(.fitted))
                .recallHelp(L10n.text("编辑类型、项目、标签和置顶状态"))
                .disabled(session.processing || session.conflicted || session.generating)
            }
            .font(ContentFont.record).foregroundStyle(Palette.muted).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var conflictActions: some View {
        HStack(spacing: 6) {
            RecallButton(copyFeedback ?? L10n.text("复制草稿")) {
                copyFeedback = Workbench.copyText(session.draftText)
            }.disabled(session.draftText.isEmpty).recallHelp(L10n.text("复制标题、正文、标签和摘要"))
            RecallButton(L10n.text("重新载入")) { confirmReload = true }
                .disabled(session.processing || session.generating || session.confirming)
                .opacity(session.submission == .reload ? 0 : 1)
                .overlay {
                    if session.submission == .reload { RecallLoading(L10n.text("正在重新载入笔记")).controlSize(.mini) }
                }
        }
        .buttonStyle(FlatButton(.compact)).fixedSize()
        .frame(minHeight: ControlMetrics.toolbarHeight)
        .recallConfirmation(L10n.text("放弃当前草稿并载入最新版本？"), isPresented: $confirmReload) {
            RecallButton(L10n.text("继续编辑"), role: .cancel) { focus = "body" }
            RecallButton(L10n.text("放弃并重新载入"), role: .destructive) { session.submission = .reload }
        } message: {
            Text(L10n.text("载入成功后，草稿中的文字和截图将被替换。可先复制草稿文字。"))
        }
    }

    private func header(_ metrics: Metrics) -> some View {
        HStack(spacing: 8) {
            IconButton("ArrowLeft", L10n.text("返回")) { session.requestLeave(cancel) }
                .recallShortcut(.cancel)
                .padding(.leading, -(ControlMetrics.height - 16) / 2)
            Text(caption).font(ContentFont.title)
            Spacer(minLength: 8).frame(height: ControlMetrics.titleBar).background(WindowDragArea())
            if let feature = workspace[session.draft.id.feature] {
                NoteEditorControls(session: session, workspace: workspace, feature: feature,
                                   projects: projects, canSplit: metrics.splitNote) { EmptyView() }
            }
        }
        .lineLimit(1)
        .workspaceHeader(metrics)
    }

    private var isRecovery: Bool {
        session.restoredFrom != nil || (session.draft.expectedRevision == nil && session.draft.values["sources"] != nil)
    }

    private var feedback: some View {
        HStack(spacing: 6) {
            if let failure = session.failure {
                Text(failure).foregroundStyle(Palette.warning).lineLimit(2).recallHelp(failure)
            } else if organizationFailed {
                Text(L10n.text("已保存，AI 整理失败")).foregroundStyle(Palette.warning)
            } else if isRecovery {
                Text(caption).lineLimit(1).foregroundStyle(Palette.gold)
            }
            Spacer(minLength: 0)
            if session.conflicted { conflictActions }
        }.font(ContentFont.caption)
    }
}
