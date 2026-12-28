import Foundation
import RecallContracts

enum NoteFields {
    static let defaultImageTitle = L10n.text("截图")

    static func validateMetadata(_ record: WorkspaceRecord, previous: () throws -> Values) throws {
        let fields = record.values
        let invalidPin = fields["pinned"].map { $0 != "0" && $0 != "1" } ?? false
        let invalidSources = !validSources(fields["sources"], excluding: record.id.key)
        guard invalidPin || invalidSources else { return }

        // Older versions accepted malformed fields. Keep them verbatim on unrelated edits.
        let old = try previous()
        if invalidPin, fields["pinned"] != old["pinned"] {
            throw WorkspaceError.invalid(L10n.text("置顶状态无效。"))
        }
        if invalidSources, fields["sources"] != old["sources"] {
            throw WorkspaceError.invalid(L10n.text("来源笔记标识无效。"))
        }
    }

    private static func validSources(_ sources: String?, excluding owner: UUID) -> Bool {
        guard let sources, !sources.isEmpty else { return true }
        var seen: Set<UUID> = [owner]
        for token in sources.split(separator: ",", omittingEmptySubsequences: false) {
            guard let id = UUID(uuidString: String(token)), seen.insert(id).inserted else { return false }
        }
        return true
    }

    static func preparingImage(in draft: Draft) throws -> Draft {
        guard let image = draft.image else { return draft }
        guard !image.isEmpty, image.count <= 20 * 1024 * 1024 else {
            throw WorkspaceError.invalid(L10n.text("请选择 20 MB 以内的截图。"))
        }
        var pending = draft
        pending.values["imageID"] = UUID().uuidString
        return pending
    }

    static func normalize(_ fields: inout Values) throws -> (title: String, summary: String) {
        if let kind = fields["kind"], NoteKind(rawValue: kind) == nil {
            throw WorkspaceError.invalid(L10n.text("请选择笔记类型。"))
        }
        if let tags = fields["tags"] {
            fields["tags"] = NoteTags.parse(tags).joined(separator: " ")
        }

        // DocumentStore's summary column is the list preview. The user's summary stays in the payload.
        let title = fields["title"] ?? ""
        if let excerpt = NoteExcerpt.extract(title: title, body: fields["body"] ?? "") {
            return (excerpt.title, excerpt.preview)
        }
        guard fields["imageID"] != nil else { throw WorkspaceError.invalid(L10n.text("请填写笔记内容。")) }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty ? defaultImageTitle : trimmed, "")
    }
}
