import Foundation
import RecallContracts

enum NoteCollection {
    static func draft(from selection: [WorkspaceRecord]) throws -> Draft {
        guard !selection.isEmpty, selection.allSatisfy({ $0.id.feature == Notes.id }),
              Set(selection.map(\.id)).count == selection.count else {
            throw WorkspaceError.invalid(L10n.text("请选择要整理的笔记。"))
        }
        let originals = selection.sorted { ($0.updated ?? .distantPast) < ($1.updated ?? .distantPast) }
        let sections = originals.map { record in
            let body = record.values["body"] ?? ""
            let title = (record.values["title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if record.imageID != nil, body.unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains) {
                return title.isEmpty ? NoteFields.defaultImageTitle : title
            }
            return title.isEmpty ? body : "\(title)\n\n\(body)"
        }
        let tags = NoteTags.parse(originals.flatMap(\.tags).joined(separator: " "))
        var values: Values = [
            "kind": NoteKind.article.rawValue,
            "body": sections.joined(separator: "\n\n---\n\n"),
            "tags": tags.joined(separator: " "),
            "sources": originals.map { $0.id.key.uuidString }.joined(separator: ",")
        ]
        if let project = originals.first?.projectID, originals.allSatisfy({ $0.projectID == project }) {
            values["projectID"] = project.uuidString
        }
        var draft = Draft(new: Notes.id, values: values)
        for record in originals {
            for key in NoteFile.keys(in: record.values["body"] ?? "") {
                draft.noteFiles[key] = .merged(record.id)
            }
        }
        return draft
    }
}
