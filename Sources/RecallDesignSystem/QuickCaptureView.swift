import SwiftUI
import RecallContracts

package struct ScreenshotCapture: View {
    let workspace: Workspace
    let image: Data
    let finish: (Bool) -> Void
    @State private var saving = false
    @State private var failure: String?

    package init(workspace: Workspace, image: Data, finish: @escaping (Bool) -> Void) {
        self.workspace = workspace
        self.image = image
        self.finish = finish
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.panelInset) {
            if let preview = NSImage(data: image) {
                Image(nsImage: preview).resizable().scaledToFit()
                    .frame(width: ControlMetrics.screenshotWidth, height: ControlMetrics.screenshotHeight)
            }
            if let failure { Text(failure).foregroundStyle(Palette.warning) }
            HStack {
                RecallButton(L10n.text("取消")) { finish(false) }.buttonStyle(Pill()).recallShortcut(.cancel)
                Spacer()
                if saving { RecallLoading(L10n.text("正在保存")) }
                RecallButton(L10n.text("保存到收藏")) { save(.bookmarks) }.buttonStyle(Pill())
                RecallButton(L10n.text("保存到笔记")) { save(.notes) }.buttonStyle(PrimaryButton()).recallShortcut(.submit)
            }
        }
        .frame(width: ControlMetrics.screenshotWidth)
        .padding(ControlMetrics.panelInset).disabled(saving)
        .floatingPanelSurface().recallAppearance()
    }

    func draft(for destination: FeatureLayout) async throws -> Draft {
        if destination == .bookmarks {
            return try await workspace.collectionDraft(.data(image, name: L10n.text("截图") + ".png"))
        }
        guard destination == .notes, var note = workspace.feature(.notes)?.draft() else {
            throw WorkspaceError.unavailable
        }
        note.image = image
        return note
    }

    private func save(_ destination: FeatureLayout) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                _ = try await workspace.save(draft(for: destination))
                finish(true)
            } catch {
                failure = (error as? WorkspaceError)?.errorDescription ?? L10n.text("保存失败，请重试。")
            }
        }
    }
}

struct QuickCaptureInput {
    var text = ""
    var selection: FeatureLayout?
    var analyzeLink = true
    var tags = ""

    var longNote: Bool { kind == .notes && NoteOrganization.applies(to: text) }

    func save(in workspace: Workspace, organize: Bool) async throws -> WorkspaceRecord {
        var pending = kind == .bookmarks ? try await workspace.collectionDraft(.text(text))
            : try workspace.capture(text, kind: kind)
        pending.analyzeWebPage = kind == .bookmarks && analyzeLink && pending.values["url"] != nil
        if kind == .notes, !tags.isEmpty { pending.values["tags"] = tags }
        return try await workspace.saveCapture(pending, organizingNote: organize && longNote)
    }

    var kind: FeatureLayout {
        selection ?? (CapturedLink(text) == nil ? .tasks : .bookmarks)
    }
}

struct CaptureTypeSelect: View {
    let workspace: Workspace
    @Binding var input: QuickCaptureInput
    var didChoose: () -> Void = {}

    var body: some View {
        let types = workspace.features.filter { $0.layout.captureLabel != nil }
        // Explicitly picking the inferred type locks it even when the text changes later.
        RecallSelect(title: L10n.text("记录类型"), selection: Binding(
            get: { input.kind },
            set: { input.selection = $0; didChoose() }
        ), options: types.map { ($0.layout, $0.label) }, compact: true, placeholder: L10n.text("待办"))
        .fixedSize()
    }
}

struct QuickNoteOptions: View {
    @Binding var input: QuickCaptureInput
    @Binding var organize: Bool
    let workspace: Workspace
    @State private var editingTags = false

    var body: some View {
        if input.kind == .bookmarks, workspace.ai != nil, workspace.collectionAI.webEnabled,
           let link = CapturedLink(input.text), workspace.provider(for: link.address) != nil {
            RecallCheckbox(L10n.text("AI 分析"), isOn: $input.analyzeLink).fixedSize()
                .recallHelp(L10n.text("分析公开网页、博主简介、推文及引用文字或仓库代码片段，生成摘要和标签"))
        } else if input.kind == .notes {
            IconButton("tag", L10n.text("添加标签"), size: 14, box: .compact, tint: input.tags.isEmpty ? Palette.nav : Palette.focus) {
                editingTags = true
            }
            .recallPopover(isPresented: $editingTags) {
                RecallTagField(title: L10n.text("标签，用空格或逗号分隔"), text: $input.tags, size: .compact)
                    .padding(ControlMetrics.popoverInset).frame(width: ControlMetrics.popoverWidth)
                    .onSubmit { editingTags = false }
            }
            if workspace.ai != nil && input.longNote {
                RecallCheckbox(L10n.text("AI 整理"), isOn: $organize).fixedSize()
                    .recallHelp(L10n.text("保存时发送本条正文给 AI 生成摘要和标签"))
            }
        }
    }
}

@MainActor @Observable
public final class CredentialCapture {
    public var desk: VaultDesk?
    private(set) var request: UUID?
    private(set) var project: UUID?

    public init() {}

    public func begin(project: UUID? = nil) {
        guard desk != nil else { return }
        self.project = project
        request = UUID()
    }

    public func clear() {
        request = nil
        project = nil
    }
}

public struct QuickCaptureView: View {
    private let capture: CredentialCapture?
    let workspace: Workspace
    let dismiss: () -> Void
    let saved: () -> Void
    @State private var draft: Draft?
    @State private var projects = [WorkspaceRecord]()
    @State private var projectFailure = false
    @State private var projectAttempt = 0
    @State private var failure: String?
    let compact: Bool
    @State private var input = QuickCaptureInput()
    @AppStorage(NoteOrganization.preference) private var organize = true
    @State private var busy = false
    @State private var confirmDiscard = false
    @FocusState private var focused: Bool

    public init(workspace: Workspace, initial: Draft? = nil, message: String? = nil, compact: Bool = false,
                capture: CredentialCapture? = nil, dismiss: @escaping () -> Void, saved: @escaping () -> Void) {
        self.capture = capture
        self.compact = compact
        self.workspace = workspace
        self.dismiss = dismiss
        self.saved = saved
        _failure = State(initialValue: message)
        _draft = State(initialValue: initial ?? workspace.feature(.tasks)?.draft() ??
            workspace.features.first(where: { $0.writer != nil })?.draft())
    }

    public var body: some View {
        VStack(spacing: 0) {
            if compact && capture?.request == nil {
                HStack(spacing: 10) {
                    RecallTextField(L10n.text("记下待办、想法或粘贴链接…"), text: $input.text, axis: .vertical, size: .quick)
                        .accessibilityLabel(L10n.text("快速记录"))
                        .focused($focused).lineLimit(1...5).onSubmit { submit() }
                        .onChange(of: input.text) { failure = nil }
                    CaptureTypeSelect(workspace: workspace, input: $input) { focused = true }
                    if let capture, capture.desk != nil {
                        IconButton("key", L10n.text("快速新建凭据")) { capture.begin() }
                    }
                    QuickNoteOptions(input: $input, organize: $organize, workspace: workspace)
                    RecallButton { submit() } label: {
                        Text(L10n.text("保存")).opacity(busy ? 0 : 1).overlay {
                            if busy { RecallLoading(L10n.text("正在保存")).controlSize(.mini) }
                        }
                    }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                        .background {
                            if input.kind == .notes {
                                RecallButton(L10n.text("保存笔记"), action: submit).keyboardShortcut("s")
                                    .buttonStyle(FlatButton()).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                    IconButton("X", L10n.text("取消")) {
                        guard !NoteEditSession.composing() else { return }
                        if input.text.isEmpty && input.tags.isEmpty { dismiss() }
                        else { confirmDiscard = true }
                    }.recallShortcut(.cancel)
                }.padding(16).frame(width: 580).disabled(busy).onAppear { focused = true }
                .recallConfirmation(L10n.text("放弃尚未保存的内容？"), isPresented: $confirmDiscard) {
                    RecallButton(L10n.text("继续编辑"), role: .cancel) { focused = true }
                    RecallButton(L10n.text("放弃修改"), role: .destructive, action: dismiss)
                }
                if let failure { Text(failure).foregroundStyle(Palette.warning).padding(.bottom, 12) }
            } else if let draft {
                Editor(workspace: workspace, initial: draft, projects: projects,
                       capture: capture, credentialSaved: {
                           if compact && (!input.text.isEmpty || !input.tags.isEmpty) { capture?.clear() }
                           else { saved() }
                       },
                       cancel: {
                           if compact { capture?.clear() }
                           else { dismiss() }
                       }, didSave: { _ in saved() })
                    .environment(\.credentialDesk, capture?.desk)
                if projectFailure {
                    HStack {
                        Text(L10n.text("无法读取关联项目，仍可保存到收集箱。")).foregroundStyle(Palette.warning)
                        RecallButton(L10n.text("重试")) { projectAttempt += 1 }
                    }.padding(.bottom, 8)
                }
                if let failure {
                    Text(failure).foregroundStyle(Palette.muted).padding(8)
                }
            } else {
                EmptyState("SquarePen", L10n.text("暂无可用的记录类型")) {
                    RecallButton(L10n.text("关闭"), action: dismiss).recallShortcut(.cancel)
                }
            }
        }
        .font(ContentFont.record).foregroundStyle(Palette.ink)
        .floatingPanelSurface().recallAppearance()
        .task(id: compact && capture?.request == nil ? nil : projectAttempt) {
            guard !compact || capture?.request != nil, let owner = workspace.feature(.projects) else { return }
            projectFailure = false
            do {
                let rows = try await workspace.list(owner.id, query: "")
                if !Task.isCancelled { projects = rows }
            } catch {
                if !Task.isCancelled { projectFailure = true }
            }
        }
    }

    private func submit() {
        guard !busy, !confirmDiscard, !NoteEditSession.composing() else { return }
        let snapshot = input
        let requested = organize && snapshot.longNote
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await snapshot.save(in: workspace, organize: requested)
                saved()
            } catch {
                failure = (error as? DuplicateBookmark)?.errorDescription ??
                    (error as? WorkspaceError)?.errorDescription ?? L10n.text("保存失败，请重试。")
                focused = true
            }
        }
    }
}
