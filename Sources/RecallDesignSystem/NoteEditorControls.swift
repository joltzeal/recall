import SwiftUI
import RecallContracts

struct NoteModeOptions: View {
    let session: NoteEditSession
    let canSplit: Bool

    var body: some View {
        if session.mode != .inline {
            RecallButton(L10n.text("原地编辑")) { session.switchMode(.inline) }
        }
        if session.mode != .edit {
            RecallButton(L10n.text("Markdown 源码")) { session.switchMode(.edit) }
        }
        if session.mode != .preview {
            RecallButton(L10n.text("预览")) { session.switchMode(.preview) }
        }
        if canSplit && session.mode != .split {
            RecallButton(L10n.text("分栏预览")) { session.switchMode(.split) }
        }
    }
}

private struct NoteHeadingOptions: View {
    let commands: NoteCommands

    var body: some View {
        RecallButton(L10n.text("一级标题")) { commands.insert("# ") }
        RecallButton(L10n.text("二级标题")) { commands.insert("## ") }
        RecallButton(L10n.text("三级标题")) { commands.insert("### ") }
    }
}

struct NoteToolbar: View {
    let session: NoteEditSession
    let metrics: Metrics

    private var commands: NoteCommands { session.commands }

    private var modeTitle: String {
        switch session.mode {
        case .edit: "Markdown"
        case .inline: L10n.text("原地编辑")
        case .preview: L10n.text("预览")
        case .split: L10n.text("分栏预览")
        }
    }

    var body: some View {
        HStack(spacing: metrics.noteToolbarGap) {
            if session.mode == .preview {
                RecallButton { session.switchMode(.edit) } label: {
                    RecallLabel(L10n.text("编辑正文"), symbol: "Pencil", size: 15)
                }
                .keyboardShortcut("e").recallHelp(L10n.text("编辑正文"), shortcut: "⌘ E")
            } else if session.mode == .inline {
                Text(L10n.text("输入 / 插入内容")).font(ContentFont.caption).foregroundStyle(Palette.muted)
            } else {
                RecallIconMenu(title: L10n.text("标题级别"), symbol: "textformat", tint: Palette.secondary) {
                    NoteHeadingOptions(commands: commands)
                }
                IconButton("bold", L10n.text("加粗"), shortcut: "⌘ B", tint: Palette.secondary, action: commands.bold)
                IconButton("italic", L10n.text("斜体"), shortcut: "⌘ I", tint: Palette.secondary, action: commands.italic)
                IconButton("list.bullet", L10n.text("列表"), tint: Palette.secondary) { commands.insert("- ") }
                IconButton("checklist", L10n.text("任务清单"), tint: Palette.secondary) { commands.insert("- [ ] ") }
                IconButton("Link2", L10n.text("插入链接"), tint: Palette.secondary) { commands.insert("[", suffix: "](https://)") }
                IconButton("photo", L10n.text("插入图片或文件"), tint: Palette.secondary, action: insertFiles)
            }
            Spacer(minLength: 0)
            RecallMenu(.compact) {
                NoteModeOptions(session: session, canSplit: metrics.splitNote)
            } label: {
                MenuTitle(title: modeTitle)
            }
            .accessibilityLabel(L10n.text("切换编辑与预览")).accessibilityValue(modeTitle)
        }
        .font(ContentFont.record).foregroundStyle(Palette.secondary)
        .padding(.horizontal, metrics.inset)
        .frame(height: ControlMetrics.noteToolbarHeight)
        .overlay(alignment: .top) { Palette.divider.frame(height: ControlMetrics.hairline) }
        .disabled(session.processing || session.generating || session.confirming)
    }

    private func insertFiles() {
        guard let editor = commands.editor as? NoteSourceView, editor.isEditable,
              !NoteEditSession.composing(in: session.window) else { return }
        let range = editor.selectedRange()
        let source = editor.string
        let urls = RecallFilePanel.open(title: L10n.text("插入图片或文件"), prompt: L10n.text("插入"), multiple: true)
        guard !urls.isEmpty, editor.string == source, editor.isEditable, !editor.hasMarkedText() else { return }
        commands.focus()
        editor.pasteFiles?(urls.map(CollectionInput.file), range)
    }
}

/// The library, standalone editor and capture window share the same title-bar menu.
struct NoteEditorControls<Extra: View>: View {
    @Environment(\.recallShortcuts) private var shortcuts
    @Bindable var session: NoteEditSession
    let workspace: Workspace
    let feature: Feature
    let projects: [WorkspaceRecord]
    let canSplit: Bool
    var library = false
    var history: (() -> Void)?
    @ViewBuilder let extra: () -> Extra

    @FocusState private var focus: String?

    private var pinned: Bool { session.draft.values["pinned"] == "1" }
    private var organizing: Bool { session.submission == .save(true) }

    var body: some View {
        if !session.conflicted && (session.dirty || session.locked) {
            saveButton
        } else if library && session.mode != .preview && !session.conflicted && session.original.expectedRevision != nil {
            RecallLabel(L10n.text("已保存"), symbol: "Check", size: 13)
                .foregroundStyle(Palette.muted)
                .padding(.trailing, ControlMetrics.inset)
        }
        if let history {
            IconButton("History", L10n.text("版本历史"), tint: Palette.secondary, action: history)
                .disabled(session.locked || session.processing || session.generating || session.confirming)
        }
        if library {
            IconButton(session.focusMode ? "arrow.down.right.and.arrow.up.left" : "viewfinder",
                       session.focusMode ? L10n.text("退出专注模式") : L10n.text("专注模式"), tint: Palette.secondary) {
                session.focusMode.toggle()
            }
        }
        RecallIconMenu(title: L10n.text("笔记选项、格式与预览")) {
            NoteModeOptions(session: session, canSplit: canSplit)
            if session.mode != .preview {
                RecallSubmenu(L10n.text("Markdown 格式")) { formatting }
            }
            if !session.conflicted {
                Divider()
                RecallButton(L10n.text("类型、标签、项目与置顶…")) { session.panel = .metadata }
                if feature.writing != nil {
                    RecallButton(L10n.text("摘要…")) { session.panel = .summary }
                }
                if workspace.ai != nil { aiMenu }
            }
            extra()
        }
        .disabled(session.locked || session.processing || session.confirming)
        .recallPopover(item: $session.panel, arrowEdge: .bottom) { item in
            switch item {
            case .metadata: metadata
            case .summary:
                if let action = feature.writing { summary(action) }
            }
        }
        .onChange(of: session.panel) { _, value in
            if value == nil {
                session.generating = false
                session.commands.focus()
            }
        }
    }

    @ViewBuilder private var formatting: some View {
        let commands = session.commands
        RecallButton(L10n.text("加粗")) { commands.bold() }.keyboardShortcut("b")
        RecallButton(L10n.text("斜体")) { commands.italic() }.keyboardShortcut("i")
        RecallButton(L10n.text("行内代码")) { commands.insert("`", suffix: "`") }
        Divider()
        NoteHeadingOptions(commands: commands)
        Divider()
        RecallButton(L10n.text("列表")) { commands.insert("- ") }
        RecallButton(L10n.text("清单")) { commands.insert("- [ ] ") }
        RecallButton(L10n.text("引用")) { commands.insert("> ") }
        RecallButton(L10n.text("代码块")) { commands.insert("~~~\n", suffix: "\n~~~") }
    }

    private var aiMenu: some View {
        RecallSubmenu(L10n.text("AI 整理")) {
            RecallButton(L10n.text("保存并 AI 整理")) {
                guard canSubmit, session.eligibleForOrganization, !NoteEditSession.composing(in: session.window) else { return }
                session.submission = .save(true)
            }.disabled(!canSubmit || !session.eligibleForOrganization)
            Text(L10n.text("满 %@ 字时发送正文，生成摘要和标签", "\(NoteOrganization.minimum)"))
            if !feature.templates.isEmpty {
                Divider()
                ForEach(feature.templates.indices, id: \.self) { index in
                    RecallButton(feature.templates[index].label) { session.templateRequest = index }
                }
            }
        }.disabled(session.generating)
    }

    private var canSubmit: Bool {
        session.canSave && !session.locked && !session.processing && !session.generating && !session.confirming
    }

    private func submit() {
        guard canSubmit, !NoteEditSession.composing(in: session.window) else { return }
        session.submission = .save(false)
    }

    private var saveButton: some View {
        RecallButton(action: submit) {
            Text(L10n.text("保存"))
                .opacity(session.locked ? 0 : 1)
                .overlay {
                    if session.locked {
                        RecallLoading(organizing ? L10n.text("正在保存并整理笔记") : L10n.text("正在保存笔记")).controlSize(.mini)
                    }
                }
        }
        .buttonStyle(PrimaryButton()).fixedSize()
        .recallHelp(L10n.text("保存笔记"), shortcut: "⌘S · " + shortcuts[.submit].hint)
        .keyboardShortcut("s", modifiers: .command)
        .background {
            RecallButton(L10n.text("保存笔记"), action: submit).buttonStyle(FlatButton())
                .recallShortcut(.submit)
                .accessibilityHidden(true).allowsHitTesting(false).opacity(0)
        }
        .disabled(!canSubmit)
    }

    private var metadata: some View {
        let projectID = session.draft.values["projectID"] ?? ""
        let project = projects.first { $0.id.key == UUID(uuidString: projectID) }
        let projectName = project?.title ?? (projectID.isEmpty ? L10n.text("未归类") : L10n.text("项目不可用"))
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.text("类型"))
                Spacer()
                RecallSelect(title: L10n.text("笔记类型"), selection: Binding(
                    get: { session.draft.values["kind"] ?? NoteKind.article.rawValue },
                    set: { session.draft.values["kind"] = $0 }
                ), options: [(NoteKind.quick.rawValue, L10n.text("速记")), (NoteKind.article.rawValue, L10n.text("文章"))])
            }
            HStack {
                Text(L10n.text("项目"))
                Spacer()
                RecallSelect(title: L10n.text("项目"), selection: Binding(
                    get: { project?.id.key.uuidString ?? projectID },
                    set: { session.draft.values["projectID"] = $0 }
                ), options: [("", L10n.text("未归类"))] + projects.map { ($0.id.key.uuidString, $0.title) },
                             placeholder: projectName).frame(maxWidth: 180, alignment: .trailing)
            }
            RecallTagField(title: L10n.text("标签，用空格或逗号分隔"), text: Binding(
                get: { session.draft.values["tags"] ?? "" },
                set: { session.draft.values["tags"] = $0 }
            ))
            .focused($focus, equals: "tags")
            .onSubmit { session.panel = nil }.accessibilityLabel(L10n.text("笔记标签"))
            if insight != nil, let tags = session.draft.values["insightTags"], !tags.isEmpty {
                Text(L10n.text("AI 标签  ") + tags).font(ContentFont.caption).foregroundStyle(Palette.focus).textSelection(.enabled)
            }
            RecallCheckbox(L10n.text("置顶笔记"), isOn: Binding(
                get: { pinned }, set: { session.draft.values["pinned"] = $0 ? "1" : "0" }
            ))
        }.padding(ControlMetrics.popoverInset).frame(width: ControlMetrics.popoverWidth)
    }

    private var insight: String? {
        guard session.original.values["body"] == session.draft.values["body"] else { return nil }
        return session.draft.values["insight"]
    }

    private func summary(_ action: WritingAction) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let insight {
                VStack(alignment: .leading, spacing: 9) {
                    Text(L10n.text("AI 摘要")).font(ContentFont.heading).foregroundStyle(Palette.focus)
                    ScrollView {
                        Text(verbatim: insight).lineSpacing(4).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 128)
                    if let tags = session.draft.values["insightTags"] {
                        Text(verbatim: tags).foregroundStyle(Palette.focus).textSelection(.enabled)
                    }
                    Palette.divider.frame(height: 1)
                }.padding(.horizontal, 18)
            }
            WritingField(action: action, provider: workspace.ai, values: $session.draft.values,
                         generating: $session.generating, reference: .constant(false), writeOnCreate: .constant(false),
                         editing: session.draft.expectedRevision != nil, reviewDocument: nil)
        }.frame(width: ControlMetrics.previewPopoverWidth).padding(.vertical, 16)
    }
}
