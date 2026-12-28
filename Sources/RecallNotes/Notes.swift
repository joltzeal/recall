import RecallContracts
import RecallPlatform

public enum Notes {
    static let id: FeatureID = "notes"
    public static let module = Module(id: id, migrations: CollectionName.notes.migrations(including: [NoteRepository.migration])
        + [NoteRepository.contentHistory, NoteRepository.files, NoteRepository.folderMigration]) { services in
        let repository = NoteRepository(storage: services.storage)
        return Feature(id: id, title: L10n.text("笔记"), symbol: .note, fields: [
            Field("title", L10n.text("标题"), placeholder: L10n.text("留空时使用正文首行")),
            Field("body", L10n.text("正文"), kind: .multiline, required: true, placeholder: L10n.text("写下想法、问题或备忘…")),
            Field("tags", L10n.text("标签"), kind: .tags, placeholder: L10n.text("标签，用空格或逗号分隔")),
            Field("kind", L10n.text("笔记类型"), kind: .noteKind),
            Field("projectID", L10n.text("关联项目"), kind: .project),
            Field("pinned", L10n.text("置顶笔记"), kind: .toggle)
        ], reader: repository, writer: repository, layout: .notes, writing: .summary(["title", "body"]),
           templates: templates, compose: NoteCollection.draft)
    }
}
