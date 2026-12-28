import SwiftUI
import RecallContracts

struct Editor: View {
    let workspace: Workspace
    let projects: [WorkspaceRecord]
    let cancel: () -> Void
    let didSave: (WorkspaceRecord) -> Void
    @Environment(\.credentialDesk) private var vault
    @Environment(\.isFloatingPanel) private var floating
    private let capture: CredentialCapture?
    private let credentialSaved: (() -> Void)?
    @State private var credential = Credential(kind: .api)
    @State private var originalCredential: Credential?
    @State private var enteringCredential = false
    @State private var credentialFailure: String?
    private let documentUpdate: Bool
    private let collectionOnly: Bool
    @State private var reviewing = false
    private let projectID: UUID?
    @State private var draft: Draft
    @State private var drafts = [FeatureID: Draft]()
    @State private var note: NoteEditSession?
    @State private var failure: String?
    @State private var busy = false
    @State private var generating = false
    @State private var writeOnCreate = false
    @State private var includeReference = false
    @State private var pendingAI: Draft?
    @State private var collectionInput: CollectionInput?

    init(workspace: Workspace, initial: Draft, projects: [WorkspaceRecord], documentUpdate: Bool = false,
         collectionOnly: Bool = false, capture: CredentialCapture? = nil, credentialSaved: (() -> Void)? = nil,
         cancel: @escaping () -> Void, didSave: @escaping (WorkspaceRecord) -> Void) {
        self.capture = capture
        self.credentialSaved = credentialSaved
        self.documentUpdate = documentUpdate
        self.collectionOnly = collectionOnly
        self.workspace = workspace
        _draft = State(initialValue: initial)
        if workspace[initial.id.feature]?.layout == .notes {
            _note = State(initialValue: NoteEditSession(initial))
        }
        self.projects = projects
        self.projectID = UUID(uuidString: initial.values["projectID"] ?? "")
        self.cancel = cancel
        self.didSave = didSave
    }

    private var choices: [Feature] {
        let order: [FeatureLayout] = [.tasks, .notes, .bookmarks, .projects]
        return order.compactMap(workspace.feature).filter { $0.writer != nil } +
            workspace.features.filter { $0.layout == .list && $0.writer != nil }
    }

    var body: some View {
        editor.modifier(NoteLeaveGuard(session: note))
            .onChange(of: capture?.request, initial: true) {
                if capture?.request != nil { chooseCredential(project: capture?.project) }
            }
            .onChange(of: vault == nil) {
                if vault == nil {
                    enteringCredential = false
                    originalCredential = nil
                    credential = Credential(kind: .api)
                    credentialFailure = nil
                }
            }
    }

    @ViewBuilder private var editor: some View {
        if (documentUpdate || reviewing), let action = workspace[draft.id.feature]?.writing {
            ProjectUpdate(workspace: workspace, draft: draft, action: action,
                          direct: documentUpdate, saveError: failure, cancel: {
                if documentUpdate { cancel() } else { reviewing = false }
            }, confirm: { text in
                if documentUpdate {
                    var pending = draft
                    pending.values[action.output] = text
                    save(pending)
                } else {
                    draft.values[action.output] = text
                    reviewing = false
                }
            }).disabled(busy)
        } else if let owner = workspace[draft.id.feature] {
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    if owner.layout == .notes, let sources = draft.values["sources"], draft.expectedRevision == nil {
                        Glyph(owner.glyph).padding(.trailing, 5)
                        Text(L10n.text("合并为新笔记"))
                        Text(L10n.text("来自 %@ 条笔记", "\(sources.split(separator: ",").count)")).foregroundStyle(Palette.muted)
                            .padding(.leading, 6)
                    } else if collectionOnly && draft.expectedRevision == nil {
                        Glyph(owner.glyph).padding(.trailing, 5)
                        Text(L10n.text("新建收藏"))
                    } else if draft.expectedRevision == nil {
                        ForEach(choices) { item in
                            let selected = !enteringCredential && item.id == owner.id
                            RecallTab(title: item.label, selected: selected,
                                      symbol: item.layout == .projects ? "FolderClosed" : item.glyph) {
                                switchDraft(item)
                            }
                        }
                        if vault != nil && credentialSaved != nil {
                            RecallTab(title: L10n.text("凭据"), selected: enteringCredential, symbol: "key") {
                                chooseCredential(project: projectID)
                            }
                        }
                    } else {
                        Glyph(owner.glyph).padding(.trailing, 5)
                        Text(owner.editTitle)
                    }
                    Spacer()
                    if !enteringCredential, owner.layout == .notes, let note {
                        NoteEditorControls(session: note, workspace: workspace, feature: owner,
                                           projects: projects, canSplit: false) { EmptyView() }
                    }
                    if !enteringCredential {
                        IconButton("X", L10n.text("关闭")) { leavingEditor(cancel) }.recallShortcut(.cancel)
                    }
                }
                .panelHeader(floating: floating)
                .disabled(note?.locked == true)
                if enteringCredential, let vault, let credentialSaved {
                    CredentialForm(item: $credential, original: originalCredential,
                                   projects: projects.map { ($0.id.key, $0.title) }, quick: true,
                                   locked: !vault.unlocked, failure: credentialFailure,
                                   cancel: { finishCredential(cancel) }, save: { item in
                        saveCredential(item, in: vault, saved: credentialSaved)
                    })
                } else if owner.layout == .notes, let note {
                    NoteEditorHost(workspace: workspace, session: note, projects: projects,
                                   metrics: nil, cancel: cancel, didSave: didSave)
                        .id(note.original.expectedRevision)
                        .id(ObjectIdentifier(note))
                } else if owner.layout == .bookmarks {
                    CollectionEditor(draft: $draft, selection: $collectionInput, workspace: workspace, projects: projects,
                                     failure: failure, submit: submit)
                } else {
                    RecordFields(feature: owner, projects: projects, values: $draft.values,
                                 provider: workspace.ai, generating: $generating,
                                 writeOnCreate: $writeOnCreate, includeReference: $includeReference,
                                 editing: draft.expectedRevision != nil, failure: failure,
                                 reviewDocument: {
                                     failure = nil
                                     reviewing = true
                                 }, submit: submit)
                        .id(owner.id)
                }
            }
            .frame(width: 640)
            .disabled(busy || pendingAI != nil)
            .overlay {
                if pendingAI != nil {
                    HStack(spacing: 12) {
                        RecallLoading(L10n.text("正在生成%@", "\(owner.writing?.label ?? owner.label)"), showsLabel: true)
                        RecallButton(L10n.text("取消")) { pendingAI = nil }.recallShortcut(.cancel)
                    }.padding(18).modalSurface()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Palette.modalScrim)
                }
            }
            .task(id: pendingAI?.id) {
                guard var pending = pendingAI, let action = owner.writing else { return }
                do {
                    guard let ai = workspace.ai else { throw WorkspaceError.unavailable }
                    let result = try await action.generate(using: ai, values: pending.values, includeReference: includeReference)
                    try Task.checkCancellation()
                    pending.values[action.output] = result
                    draft = pending
                    pendingAI = nil
                    writeOnCreate = false
                    save(pending)
                } catch {
                    guard !Task.isCancelled else { return }
                    pendingAI = nil
                    writeOnCreate = false
                    if case WorkspaceError.invalid(let message) = error {
                        failure = message
                    } else {
                        failure = L10n.text("生成失败。可以先保存，稍后再试。")
                    }
                }
            }
            .onChange(of: draft.values) { _, _ in failure = nil }
            .onChange(of: credential) { credentialFailure = nil }
        }
    }

    private func chooseCredential(project: UUID?) {
        guard vault != nil, credentialSaved != nil, !busy, !generating, pendingAI == nil,
              note?.locked != true, !isComposingText() else { return }
        if originalCredential == nil {
            credential = Credential(kind: .api, projects: Set([project].compactMap { $0 }))
            originalCredential = credential
        }
        enteringCredential = true
    }

    private func finishCredential(_ close: () -> Void) {
        let hasDraft = (Array(drafts.values) + [draft]).contains { pending in
            guard let owner = workspace[pending.id.feature], owner.layout != .notes else { return false }
            let initial = owner.draft(project: owner.layout == .projects ? nil : projectID)
            return pending.values.contains { key, value in value != (initial.values[key] ?? "") }
        }
        guard hasDraft || note?.dirty == true || collectionInput != nil else {
            close()
            return
        }
        credential = Credential(kind: .api)
        originalCredential = nil
        credentialFailure = nil
        enteringCredential = false
    }

    private func saveCredential(_ item: Credential, in vault: VaultDesk, saved: @escaping () -> Void) {
        guard !busy else { return }
        busy = true
        credentialFailure = nil
        Task {
            defer { busy = false }
            do {
                try await vault.capture(item)
                finishCredential(saved)
            } catch {
                credentialFailure = (error as? WorkspaceError)?.localizedDescription ?? L10n.text("凭据保存失败，请重试。")
            }
        }
    }

    private func switchDraft(_ target: Feature) {
        guard !isComposingText() else { return }
        enteringCredential = false
        guard target.id != draft.id.feature, note?.locked != true, !NoteEditSession.composing(in: note?.window) else { return }
        generating = false
        if workspace[draft.id.feature]?.layout != .notes { drafts[draft.id.feature] = draft }
        if target.layout == .notes {
            let session = note ?? NoteEditSession(target.draft(project: projectID))
            note = session
            draft = session.draft
        } else {
            draft = drafts[target.id] ?? target.draft(project: target.layout == .projects ? nil : projectID)
        }
        failure = nil
    }

    private func leavingEditor(_ action: @escaping () -> Void) {
        if let note { note.requestLeave(action) }
        else { action() }
    }

    private func submit() {
        guard !busy, !generating, pendingAI == nil else { return }
        leavingEditor(submitFields)
    }

    private func submitFields() {
        failure = nil
        var pending = draft
        if workspace[draft.id.feature]?.layout == .bookmarks, draft.expectedRevision == nil {
            saveCollection(draft)
            return
        }
        if let owner = workspace[draft.id.feature] {
            for field in owner.fields {
                guard case .directory(let name) = field.kind,
                      (pending.values[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let path = pending.values[field.id]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !path.isEmpty else { continue }
                pending.values[name] = (path as NSString).lastPathComponent
            }
        }
        if writeOnCreate, pending.expectedRevision == nil,
           let owner = workspace[pending.id.feature], let action = owner.writing,
           action.allowsCreation, (pending.values[action.output] ?? "").isEmpty,
           owner.missingRequiredField(in: pending.values) == nil {
            pendingAI = pending
            return
        }
        save(pending)
    }

    private func saveCollection(_ source: Draft) {
        let text = source.values["url"] ?? ""
        let input = collectionInput ?? .text(text)
        busy = true
        Task {
            defer { busy = false }
            do {
                var pending = try await workspace.collectionDraft(input)
                pending.analyzeWebPage = source.analyzeWebPage && pending.values["url"] != nil
                if source.values["captureBrowserURL"] == pending.values["url"] {
                    pending.values["browserTitle"] = source.values["browserTitle"]
                    pending.values["excerpt"] = source.values["excerpt"]
                }
                for key in ["tags", "title", "projectID"] {
                    if let value = source.values[key], !value.isEmpty { pending.values[key] = value }
                }
                if let capture = source.values["captureText"], CapturedLink(capture)?.address == pending.values["url"] {
                    pending.values["captureText"] = capture
                }
                let thoughts = [pending.values["thought"], source.values["thought"]]
                    .compactMap { $0 }.filter { !$0.isEmpty }
                if !thoughts.isEmpty { pending.values["thought"] = thoughts.joined(separator: "\n") }
                didSave(try await workspace.save(pending))
            } catch {
                failure = (error as? DuplicateBookmark)?.errorDescription ??
                    (error as? WorkspaceError)?.errorDescription ?? L10n.text("收藏失败，请重试。")
            }
        }
    }

    private func save(_ pending: Draft) {
        guard !busy else { return }
        busy = true
        Task {
            do { didSave(try await workspace.save(pending)) }
            catch {
                busy = false
                await Task.yield()
                failure = (error as? DuplicateBookmark)?.errorDescription ??
                    (error as? WorkspaceError)?.localizedDescription ?? L10n.text("保存失败，请重试。")
            }
        }
    }
}
