import SwiftUI
import RecallContracts

extension Feature {
    var titleField: Field? {
        guard writer != nil else { return nil }
        let key = layout == .projects ? "name" : "title"
        return fields.first { $0.id == key && $0.kind == .text }
    }
}

@MainActor @Observable
final class TitleEdit {
    private let snapshot: WorkspaceRecord
    let field: Field
    var text: String
    var saving = false
    var failure: String?

    init(_ row: WorkspaceRecord, field: Field) {
        snapshot = row
        self.field = field
        text = row.value(field.id)
    }

    func save(in model: Workbench) async -> Bool {
        guard !saving else { return false }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty && field.required {
            failure = L10n.text("请填写%@。", "\(field.label)")
            return false
        }
        guard value != snapshot.value(field.id) else { return true }
        saving = true
        defer { saving = false }
        // A foreground refresh can replace the displayed row during editing.
        // Always submit the revision the user started with.
        var draft = Draft(editing: snapshot)
        draft.values[field.id] = value
        do {
            let saved = try await model.workspace.save(draft)
            if model.current?.id == saved.id { model.current = saved }
            model.refresh()
            return true
        } catch {
            failure = (error as? WorkspaceError)?.localizedDescription ?? L10n.text("保存失败，请重试。")
            return false
        }
    }
}

private struct TitleField: View {
    let model: Workbench
    @Bindable var edit: TitleEdit
    let finish: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                RecallTextField(edit.field.placeholder, text: $edit.text)
                    .focused($focused).focusedValue(edit).accessibilityLabel(edit.field.label)
                    .onSubmit(save)
                    .onExitCommand(perform: finish)
                    .onChange(of: edit.text) { edit.failure = nil }
                IconButton("Check", L10n.text("保存名称"), size: 14, box: .compact, shortcut: "↵", action: save)
                IconButton("X", L10n.text("取消重命名"), size: 14, box: .compact, shortcut: "Esc", action: finish)
            }
            if let failure = edit.failure {
                Text(failure).font(ContentFont.caption).foregroundStyle(Palette.warning).lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(edit.saving)
        .task { focused = true }
    }

    private func save() {
        Task {
            if await edit.save(in: model) { finish() }
            else { focused = true }
        }
    }
}

struct RecordTitle: View {
    let model: Workbench
    let row: WorkspaceRecord
    var displayTitle: String?
    @State private var edit: TitleEdit?

    var body: some View {
        if let edit {
            TitleField(model: model, edit: edit) { self.edit = nil }
                .font(ContentFont.panelTitle).frame(minHeight: 34)
        } else if let field = model.workspace[row.id.feature]?.titleField {
            HoverActions { _ in
                title.padding(.trailing, ControlMetrics.height)
                    .highPriorityGesture(TapGesture(count: 2).onEnded { edit = TitleEdit(row, field: field) })
                    .recallHelp(model.project?.id == row.id ? row.title + L10n.text("\n双击重命名") : L10n.text("双击重命名"))
                    .accessibilityAction(named: L10n.text("重命名")) { edit = TitleEdit(row, field: field) }
            } actions: {
                IconButton("Pencil", L10n.text("重命名"), size: 14) { edit = TitleEdit(row, field: field) }
            }
        } else {
            title
        }
    }

    private var title: some View {
        Text(verbatim: displayTitle ?? row.webTitle).font(ContentFont.projectTitle).tracking(-0.35)
            .lineSpacing(3).multilineTextAlignment(.leading).accessibilityAddTraits(.isHeader)
            .frame(minHeight: 34).fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

struct RecordLine<Content: View>: View {
    let model: Workbench
    let row: WorkspaceRecord
    let inset: CGFloat
    let height: CGFloat
    var selecting = false
    var sidebarTint: ThemeColor?
    var hideActions = false
    var actionsOnLastLine = false
    var taskProject: UUID?
    @ViewBuilder let content: (_ actionWidth: CGFloat) -> Content
    @State private var edit: TitleEdit?

    var body: some View {
        let pin = model.workspace[row.id.feature]?.fields.contains { $0.id == "pinned" && $0.kind == .toggle } == true
        let actionWidth = ControlMetrics.compactHeight * (pin ? 2 : 1) + (pin ? 2 : 0)
        if let edit {
            TitleField(model: model, edit: edit) { self.edit = nil }
                .padding(.horizontal, sidebarTint == nil ? inset : 0)
                .frame(minHeight: height)
        } else if !selecting, let field = model.workspace[row.id.feature]?.titleField {
            HoverActions(alignment: actionsOnLastLine ? .bottomTrailing : .trailing) { visible in
                let reserve = sidebarTint == nil || (visible && !hideActions)
                content(reserve ? actionWidth : 0)
                    .recallContextMenu {
                        RecallButton(L10n.text("重命名")) { edit = TitleEdit(row, field: field) }
                        RecallButton(L10n.text("编辑记录")) { model.edit(row) }
                        if let taskProject {
                            RecallButton(L10n.text("转为待办…")) { model.proposeTask(row.title, project: taskProject) }
                        }
                        if model.inNoteLibrary, row.noteFolderID != nil, model.workspace[row.id.feature]?.layout == .notes {
                            RecallButton(L10n.text("移出文件夹")) { model.fileNotes(.move(row, nil), message: L10n.text("已移出文件夹")) }
                        }
                        if pin {
                            RecallButton(row.pinned ? L10n.text("取消置顶") : L10n.text("置顶")) { model.toggle(row, key: "pinned") }
                        }
                        if model.workspace[row.id.feature]?.writer?.trash != nil {
                            Divider()
                            MoveToTrashButton(model: model, row: row)
                        }
                    }
            } actions: {
                HStack(spacing: 2) {
                    IconButton("Pencil", L10n.text("重命名"), size: 13, box: sidebarTint == nil ? .inline : .compact, tint: sidebarTint ?? Palette.secondary) {
                        edit = TitleEdit(row, field: field)
                    }
                    if pin {
                        IconButton(row.pinned ? "pin.fill" : "Pin", row.pinned ? L10n.text("取消置顶") : L10n.text("置顶"),
                                   size: 13, box: sidebarTint == nil ? .inline : .compact, tint: sidebarTint ?? Palette.secondary) {
                            model.toggle(row, key: "pinned")
                        }
                    }
                }.padding(.trailing, inset)
                    .padding(.bottom, actionsOnLastLine ? ControlMetrics.noteItemGap : 0)
                    .opacity(hideActions ? 0 : 1).allowsHitTesting(!hideActions)
            }
        } else {
            content(selecting ? actionWidth : 0)
        }
    }
}
