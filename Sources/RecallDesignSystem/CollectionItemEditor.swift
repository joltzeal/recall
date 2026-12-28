import SwiftUI
import RecallContracts

extension WorkspaceRecord {
    func annotationDraft(_ text: String) -> Draft? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != value("annotation") else { return nil }
        var draft = Draft(editing: self)
        draft.values["annotation"] = trimmed.isEmpty ? nil : trimmed
        return draft
    }
}

/// Tags can target a selection. An annotation always belongs to the displayed item.
struct CollectionItemEditor: View {
    let model: Workbench
    let row: WorkspaceRecord
    var selection: CollectionTagSelection?
    var isCover = false
    var compact = false
    var limitTagHeight = false
    @State private var original: WorkspaceRecord?
    @State private var text = ""
    @State private var saving = false
    @State private var failure: String?
    @FocusState private var focused: Bool
    @Environment(\.openURL) private var openURL

    private var annotation: String { row.value("annotation") }
    private var action: String {
        if isCover { return annotation.isEmpty ? L10n.text("为封面添加批注") : L10n.text("编辑封面批注") }
        return annotation.isEmpty ? L10n.text("添加批注") : L10n.text("编辑批注")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 4) {
                if let selection {
                    CollectionTagEditor(model: model, selection: selection, limitHeight: limitTagHeight)
                }
                if original == nil {
                    if selection == nil {
                        RecallButton(action: begin) {
                            RecallLabel(action, symbol: "SquarePen", size: 16)
                        }.buttonStyle(FlatButton(.inline)).font(ContentFont.body).foregroundStyle(Palette.nav)
                    } else {
                        if !isCover, row.hasXCard, let url = row.xDestination {
                            IconButton("arrow.up.right", L10n.text("在 X 中查看"), size: 14, box: .inline) { openURL(url) }
                                .recallHelp(L10n.text("在 X 中查看"))
                        }
                        if !isCover, row.webResource == .repository || row.hasXCard, !row.needsWebWork,
                           row.value("insight").isEmpty, model.workspace.collectionAI.webEnabled,
                           model.workspace.ai != nil, model.workspace.provider(for: row.value("url")) != nil {
                            IconButton("sparkles", row.analysisTitle, size: 14, box: .inline, tint: Palette.focus) {
                                model.collectionPanel = .webAnalysis([row])
                            }.recallHelp(L10n.text("生成中文摘要、标签和后续建议"))
                        }
                        IconButton(annotation.isEmpty ? "text.bubble" : "text.bubble.fill", action,
                                   size: 14, box: .inline, tint: annotation.isEmpty ? Palette.muted : Palette.focus,
                                   action: begin)
                        .recallHelp(annotation.isEmpty ? action : annotation)
                    }
                }
            }
            if let original {
                editor(original)
            } else if !compact && !annotation.isEmpty {
                if selection == nil {
                    Text(verbatim: annotation)
                        .font(ContentFont.body).lineSpacing(ControlMetrics.collectionLineSpacing)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } else {
                    RecallButton(action: begin) {
                        Text(verbatim: annotation).lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(Palette.secondary)
                    }
                    .buttonStyle(FlatButton(.inline))
                    .recallHelp(annotation)
                }
            }
        }
        .font(ContentFont.caption)
    }

    private func editor(_ original: WorkspaceRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RecallTextField(isCover ? L10n.text("封面批注") : L10n.text("批注"), text: $text, axis: .vertical)
                .lineLimit(2...6).focused($focused)
                .onAppear { focused = true }
                .onExitCommand { cancel() }
            if let failure { Text(failure).foregroundStyle(Palette.warning) }
            HStack(spacing: 3) {
                if saving { RecallLoading(L10n.text("正在保存批注")) }
                Spacer(minLength: 0)
                RecallButton(L10n.text("取消"), action: cancel).buttonStyle(FlatButton(.compact))
                RecallButton(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !annotation.isEmpty ? L10n.text("删除批注") : L10n.text("保存")) {
                    save(original)
                }
                .buttonStyle(FlatButton(.compact)).foregroundStyle(Palette.focus)
                .recallShortcut(.submit, enabled: focused)
            }
        }
        .disabled(saving)
    }

    private func begin() {
        original = row
        text = annotation
        failure = nil
    }

    private func cancel() {
        original = nil
        text = ""
        failure = nil
    }

    private func save(_ original: WorkspaceRecord) {
        guard !saving, !model.busy else { return }
        guard let draft = original.annotationDraft(text) else {
            cancel()
            return
        }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.applyCollectionEdits([draft])
                cancel()
            } catch {
                failure = (error as? WorkspaceError)?.errorDescription ?? L10n.text("批注保存失败，请重试。")
            }
        }
    }
}
