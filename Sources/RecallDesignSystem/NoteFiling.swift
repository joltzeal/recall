import SwiftUI
import UniformTypeIdentifiers
import RecallContracts

struct NoteDrag: Codable, Transferable {
    enum Source: Codable {
        case note(RecordID, Int)
        case folder(UUID, Int)
        case draft(RecordID)
    }
    let scope: UUID
    let source: Source

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "local.recall.note-filing"))
            .visibility(.ownProcess)
    }
}

struct NoteDrop: ViewModifier {
    enum Target {
        case project(UUID)
        case note(WorkspaceRecord)
        case draft(RecordID)
        case folder(NoteFolder)
    }
    let model: Workbench
    let target: Target
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: ControlMetrics.radius)
                        .strokeBorder(Palette.focus, lineWidth: 2).allowsHitTesting(false)
                }
            }
            .dropDestination(for: NoteDrag.self) { items, _ in
                guard items.count == 1, let item = items.first else { return false }
                return model.dropNote(item, onto: target)
            } isTargeted: { targeted = $0 }
    }
}

extension Workbench {
    func dropNote(_ item: NoteDrag, onto target: NoteDrop.Target) -> Bool {
        guard item.scope == noteDragScope, inNoteLibrary, !busy, !loading, overlay == nil, !searching,
              noteSession?.locked != true, noteSession?.confirming != true,
              !NoteEditSession.composing(in: noteSession?.window) else { return false }
        switch item.source {
        case .folder(let id, let revision):
            guard case .project(let project) = target,
                  let folder = noteFolders.first(where: { $0.id == id && $0.revision == revision }) else { return false }
            let members = rows.filter { $0.noteFolderID == id }
            fileNotes(.linkFolder(folder, members, project), message: L10n.text("已关联文件夹和 %@ 条笔记", "\(members.count)"))
        case .note(let id, let revision):
            guard let row = rows.first(where: { $0.id == id && $0.revision == revision }) else { return false }
            switch target {
            case .project(let project):
                fileNotes(.linkNote(row, project), message: L10n.text("笔记已关联项目"))
            case .folder(let folder):
                guard row.noteFolderID != folder.id else { return false }
                fileNotes(.move(row, folder), message: L10n.text("已移入「%@」", "\(folder.name)"))
            case .note(let other):
                guard row.id != other.id else { return false }
                groupNotes([other, row])
            case .draft(let draftID):
                guard noteSession?.draft.id == draftID, noteSession?.draft.expectedRevision == nil else { return false }
                groupNotes([row], includingDraft: draftID)
            }
        case .draft(let id):
            guard let session = noteSession, session.draft.id == id, session.draft.expectedRevision == nil,
                  session.dirty else { return false }
            switch target {
            case .project(let project):
                session.draft.values["projectID"] = project.uuidString
            case .folder(let folder):
                session.draft.values["noteFolderID"] = folder.id.uuidString
                if let project = folder.projectID { session.draft.values["projectID"] = project.uuidString }
            case .note(let other):
                groupNotes([other], includingDraft: id)
                return true
            case .draft: return false
            }
            notice = L10n.text("已更新草稿，保存后生效")
        }
        return true
    }

    private func groupNotes(_ notes: [WorkspaceRecord], includingDraft draftID: RecordID? = nil) {
        let names = Set(noteFolders.map(\.name))
        var name = L10n.text("新建文件夹")
        var suffix = 2
        while names.contains(name) {
            name = L10n.text("新建文件夹 %@", "\(suffix)")
            suffix += 1
        }
        let folder = NoteFolder(name: name)
        let message = draftID == nil ? L10n.text("已创建「%@」", "\(name)") : L10n.text("已创建「%@」，草稿将在保存后加入", "\(name)")
        fileNotes(.create(folder, notes), message: message, includingDraft: draftID)
    }

    func fileNotes(_ change: NoteChange, message: String, includingDraft draftID: RecordID? = nil) {
        guard !busy, inNoteLibrary else { return }
        if let session = noteSession {
            guard !session.locked, !session.confirming, !session.processing, !session.generating,
                  !NoteEditSession.composing(in: session.window) else {
                notice = L10n.text("请在当前操作完成后重试")
                return
            }
            if let row = change.records.first(where: { $0.id == session.original.id }),
               session.conflicted || row.revision != session.original.expectedRevision {
                notice = L10n.text("笔记已更新，请先处理当前草稿")
                return
            }
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                let saved = try await workspace.organizeNotes(change)
                if inNoteLibrary {
                    let byID = Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0) })
                    if let session = noteSession, let row = byID[session.original.id] {
                        session.acceptFiling(row)
                        if route.filtered([row]).isEmpty { route.clearFilters() }
                    }
                    rows = rows.map { byID[$0.id] ?? $0 }
                    if let session = noteSession, session.original.expectedRevision == nil {
                        session.updateDraftFolder(change, includingDraft: draftID)
                    }
                    switch change {
                    case .create(let folder, _), .move(_, .some(let folder)):
                        expandedNoteFolders.insert(folder.id)
                    case .dissolve(let folder, _):
                        expandedNoteFolders.remove(folder.id)
                    default: break
                    }
                }
                notice = message
                refresh()
            } catch {
                if case WorkspaceError.conflict = error { refresh() }
                notice = (error as? WorkspaceError)?.errorDescription ?? L10n.text("整理笔记失败，请重试")
            }
        }
    }
}
