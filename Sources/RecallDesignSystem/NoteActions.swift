import AppKit
import SwiftUI
import RecallContracts

struct NoteActions: View {
    let model: Workbench
    let feature: Feature
    let metrics: Metrics

    var body: some View {
        if model.inNoteLibrary {
            libraryHeader
        } else if let item = model.current, let archive = model.workspace.noteArchive {
            if metrics.narrow {
                RecallIconMenu(title: L10n.text("更多操作")) {
                    RecallButton(L10n.text("关联记录")) { model.sheet = .links(item, archive) }
                    if feature.layout == .notes {
                        RecallButton(L10n.text("版本历史")) { model.sheet = .versions(item, archive) }
                        RecallButton(L10n.text("导出 Markdown 正文")) { exportFile(item) }
                    }
                }
            } else {
                if feature.layout == .notes {
                    IconButton("History", L10n.text("版本历史")) { model.sheet = .versions(item, archive) }
                    IconButton("square.and.arrow.up", L10n.text("导出 Markdown 正文")) { exportFile(item) }
                }
                RecallButton { model.sheet = .links(item, archive) } label: {
                    HStack(spacing: 6) {
                        Glyph("Link2")
                        Text(model.linked.isEmpty ? L10n.text("关联") : L10n.text("关联 %@", "\(model.linked.count)"))
                    }
                }.buttonStyle(FlatButton()).foregroundStyle(Palette.secondary)
            }
        } else if feature.layout == .notes && model.route.detail == nil {
            if metrics.narrow {
                RecallIconMenu(title: L10n.text("更多操作")) { RecallButton(L10n.text("导入 Markdown 或 TXT"), action: importFile) }
            } else {
                RecallButton(action: importFile) {
                    RecallLabel(L10n.text("导入"), symbol: "square.and.arrow.down", size: 15)
                }.buttonStyle(FlatButton()).foregroundStyle(Palette.secondary).recallHelp(L10n.text("导入 Markdown 或 TXT"))
            }
        }
    }

    private var libraryHeader: some View {
        let selected = model.rows.first { $0.id == model.noteSession?.original.id }
        let compact = metrics.narrow
        return HStack(spacing: ControlMetrics.labelSpacing) {
            if let session = model.noteSession {
                if session.dirty || (selected == nil && !model.rows.isEmpty) {
                    IconButton("ArrowLeft", L10n.text("取消编辑")) { model.back() }
                        .recallShortcut(.cancel).disabled(session.locked)
                }
                folderMenu(session, selected: selected)
                let reading = session.mode == .preview
                if let selected, reading || !compact {
                    Glyph("ChevronRight", 10).foregroundStyle(Palette.muted)
                    RecallButton { model.open(selected) } label: {
                        Text(verbatim: NoteMarkdown.excerpt(selected.title))
                            .font(ContentFont.heading).foregroundStyle(Palette.ink).truncationMode(.middle)
                    }
                    .buttonStyle(FlatButton(.compact))
                    .recallHelp(L10n.text("查看笔记详情、来源和关联"))
                }
                Spacer(minLength: 0).frame(height: ControlMetrics.titleBar).background(WindowDragArea())
                if feature.writer != nil && !metrics.noteFocus {
                    newNote
                }
                if reading && !compact {
                    IconButton("pencil.line", L10n.text("原地编辑"), tint: Palette.secondary) {
                        session.switchMode(.inline)
                    }
                    .disabled(session.processing || session.generating || session.confirming || session.locked)
                }
                IconButton(reading ? "SquarePen" : "eye", reading ? L10n.text("编辑正文") : L10n.text("预览"),
                           shortcut: "⌘ E", tint: Palette.ink) {
                    session.switchMode(reading ? .edit : .preview)
                }
                .keyboardShortcut("e")
                .disabled(session.processing || session.generating || session.confirming || session.locked)
                if let selected, let archive = model.workspace.noteArchive, !compact {
                    IconButton("Link2", L10n.text("关联记录")) { model.sheet = .links(selected, archive) }
                }
                NoteEditorControls(session: session, workspace: model.workspace, feature: feature,
                                   projects: model.projects, canSplit: metrics.splitNote, library: true,
                                   history: compact ? nil : historyAction(selected)) {
                    Divider()
                    RecallButton(L10n.text("导入 Markdown 或 TXT"), action: importFile)
                    if let selected {
                        RecallButton(L10n.text("查看笔记详情、来源和关联")) { model.open(selected) }
                        if let archive = model.workspace.noteArchive {
                            if compact {
                                RecallButton(L10n.text("版本历史")) { model.sheet = .versions(selected, archive) }
                            }
                            RecallButton(L10n.text("关联记录")) { model.sheet = .links(selected, archive) }
                        }
                        RecallButton(L10n.text("导出已保存的 Markdown 正文")) { exportFile(selected) }
                        MoveToTrashButton(model: model, row: selected)
                    }
                }.id(ObjectIdentifier(session)).fixedSize()
            } else {
                Spacer().frame(height: ControlMetrics.titleBar).background(WindowDragArea())
                if feature.writer != nil { newNote }
                RecallIconMenu(title: L10n.text("更多操作")) { RecallButton(L10n.text("导入 Markdown 或 TXT"), action: importFile) }
            }
        }
        .font(ContentFont.record).foregroundStyle(Palette.secondary).lineLimit(1)
        .padding(.leading, metrics.noteFocus ? ControlMetrics.windowButtons : 0)
        .workspaceHeader(metrics)
    }

    private var newNote: some View {
        IconButton("Plus", L10n.text("新建笔记"), tint: Palette.ink) { model.create(.notes) }
    }

    private func historyAction(_ row: WorkspaceRecord?) -> (() -> Void)? {
        guard let row, let archive = model.workspace.noteArchive else { return nil }
        return { model.sheet = .versions(row, archive) }
    }

    private func folderMenu(_ session: NoteEditSession, selected: WorkspaceRecord?) -> some View {
        let id = session.draft.values["noteFolderID"].flatMap(UUID.init(uuidString:))
        let name = model.noteFolders.first { $0.id == id }?.name ?? L10n.text("全部笔记")
        let options = Group {
            RecallButton(L10n.text("移出文件夹")) { move(session, row: selected, to: nil) }.disabled(id == nil)
            ForEach(model.noteFolders) { folder in
                RecallButton(folder.name) { move(session, row: selected, to: folder) }
                    .disabled(folder.id == id)
            }
            Divider()
            RecallButton(L10n.text("类型、标签、项目与置顶…")) { session.panel = .metadata }
        }
        return Group {
            if metrics.compactNoteEditor {
                RecallIconMenu(title: L10n.text("笔记文件夹 · ") + name, symbol: "Folder") { options }
            } else {
                RecallMenu(.compact) { options } label: {
                    Text(verbatim: name).font(ContentFont.record).foregroundStyle(Palette.secondary)
                }.recallHelp(name)
            }
        }
        .disabled(session.locked || session.conflicted || session.processing || session.generating)
    }

    private func move(_ session: NoteEditSession, row: WorkspaceRecord?, to folder: NoteFolder?) {
        if let row {
            model.fileNotes(.move(row, folder), message: folder.map { L10n.text("已移入「%@」", "\($0.name)") } ?? L10n.text("已移出文件夹"))
        } else if session.draft.expectedRevision == nil {
            session.draft.values["noteFolderID"] = folder?.id.uuidString
            if let project = folder?.projectID { session.draft.values["projectID"] = project.uuidString }
        }
    }

    private func importFile() {
        guard let url = RecallFilePanel.open(title: L10n.text("导入 Markdown 或 TXT"), prompt: L10n.text("导入")).first else { return }
        let project = model.route.noteProject
        let tag = model.route.noteTag
        model.busy = true
        Task {
            defer { model.busy = false }
            do {
                var draft = try await MarkdownFile.read(url, feature: feature)
                if let project { draft.values["projectID"] = project.uuidString }
                if let tag { draft.values["tags"] = tag }
                model.beginNote(draft)
            } catch { model.error = error.localizedDescription }
        }
    }

    private func exportFile(_ row: WorkspaceRecord) {
        let title = row.title.components(separatedBy: CharacterSet(charactersIn: "/:\n\r")).joined(separator: "-")
        guard let url = RecallFilePanel.save(name: String(title.prefix(50)) + ".md", title: L10n.text("导出 Markdown 正文")) else { return }
        model.busy = true
        Task {
            defer { model.busy = false }
            do {
                try await MarkdownFile.write(row, to: url)
                model.notice = L10n.text("已导出 Markdown 正文")
            } catch { model.error = error.localizedDescription }
        }
    }
}
