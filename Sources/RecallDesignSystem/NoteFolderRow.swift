import AppKit
import SwiftUI
import RecallContracts

struct NewNoteFolderButton: View {
    let model: Workbench
    @State private var creating = false

    var body: some View {
        IconButton("folder.badge.plus", L10n.text("新建文件夹"), size: 15, box: .compact, tint: Palette.secondary) {
            creating = true
        }
        .recallPopover(isPresented: $creating) {
            FolderNameField(name: "", action: L10n.text("创建")) { name in
                creating = false
                model.fileNotes(.create(NoteFolder(name: name), []), message: L10n.text("已创建文件夹"))
            }
        }
    }
}

private struct FolderNameField: View {
    @State var name: String
    let action: String
    let submit: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = !title.isEmpty && title.count <= 80
        HStack(spacing: 8) {
            RecallTextField(L10n.text("文件夹名称"), text: $name, size: .compact,
                            error: title.count > 80 ? L10n.text("最多 80 个字符") : nil)
                .focused($focused)
                .onSubmit { if valid { submit(title) } }
            RecallButton(action) { submit(title) }.buttonStyle(PrimaryButton()).disabled(!valid)
        }
        .frame(width: 250).padding(ControlMetrics.popoverInset)
        .onAppear { focused = true }
    }
}

struct NoteFolderRow: View {
    let model: Workbench
    let folder: NoteFolder
    let members: [WorkspaceRecord]
    let project: String?
    @State private var renaming = false
    @State private var dissolving = false

    var body: some View {
        let open = model.expandedNoteFolders.contains(folder.id)
        HoverActions { hovering in
            RecallButton {
                if open { model.expandedNoteFolders.remove(folder.id) }
                else { model.expandedNoteFolders.insert(folder.id) }
            } label: {
                HStack(spacing: ControlMetrics.labelSpacing) {
                    DisclosureGlyph(open: open)
                    Glyph.mark("Folder", 15)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: folder.name).font(ContentFont.record).foregroundStyle(Palette.glassLabel)
                        if let project { Text(verbatim: project).font(ContentFont.small) }
                    }
                    Spacer(minLength: 0)
                    if hovering { Spacer().frame(width: ControlMetrics.height) }
                }
                .padding(.leading, ControlMetrics.labelSpacing)
                .frame(minHeight: NoteTheme.treeRow).contentShape(Rectangle())
            }.buttonStyle(FlatButton(.row)).recallHelp(folder.name)
                .accessibilityValue("\(members.count)")
        } actions: {
            RecallIconMenu(title: L10n.text("文件夹操作")) { actions }
        }
        .lineLimit(1).foregroundStyle(Palette.secondary)
        .recallContextMenu { actions }
        .draggable(NoteDrag(scope: model.noteDragScope, source: .folder(folder.id, folder.revision)))
        .modifier(NoteDrop(model: model, target: .folder(folder)))
        .recallPopover(isPresented: $renaming) {
            FolderNameField(name: folder.name, action: L10n.text("重命名")) { title in
                renaming = false
                model.fileNotes(.rename(folder, title), message: L10n.text("文件夹已重命名"))
            }
        }
        .recallConfirmation(L10n.text("解散「%@」？", "\(folder.name)"), isPresented: $dissolving) {
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(L10n.text("解散文件夹")) {
                model.fileNotes(.dissolve(folder, members), message: L10n.text("已解散文件夹"))
            }
        } message: { Text(L10n.text("其中的笔记会移回全部笔记，保留各自的项目关联。")) }
    }

    @ViewBuilder private var actions: some View {
        RecallButton(L10n.text("在文件夹中新建笔记")) { model.create(.notes, folder: folder) }
        RecallButton(L10n.text("重命名")) { renaming = true }
        RecallButton(L10n.text("导出文件夹…"), action: export)
        Divider()
        RecallButton(L10n.text("解散文件夹")) { dissolving = true }
    }

    private func export() {
        guard let parent = RecallFilePanel.open(.directory, title: L10n.text("导出「%@」中的已保存笔记", "\(folder.name)"),
                                               prompt: L10n.text("导出到此处"), createDirectories: true).first else { return }
        model.busy = true
        Task {
            defer { model.busy = false }
            do {
                let count = try await model.workspace.exportNoteFolder(folder, into: parent)
                model.notice = L10n.text("已导出文件夹，共 %@ 条笔记", "\(count)")
            } catch {
                model.notice = (error as? WorkspaceError)?.errorDescription ?? L10n.text("导出失败，请检查所选位置后重试")
            }
        }
    }
}
