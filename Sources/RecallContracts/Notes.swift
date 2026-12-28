import Foundation

public enum NoteKind: String, CaseIterable, Sendable {
    case quick, article

    public var label: String { self == .quick ? L10n.text("速记") : L10n.text("长笔记") }
}

public enum NoteTags {
    public static func combined(_ values: Values) -> [String] {
        let manual = parse(values["tags"] ?? "")
        var seen = Set(manual.map { $0.lowercased() })
        let suggested = (values["insightTags"] ?? "").components(separatedBy: " · ").compactMap { tag -> String? in
            let name = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            return !name.isEmpty && seen.insert(name.lowercased()).inserted ? name : nil
        }
        return manual + suggested
    }

    public static func parse(_ input: String) -> [String] {
        var seen = Set<String>()
        return input.split { $0.isWhitespace || ",，、".contains($0) }.compactMap { token in
            let name = String(token.drop(while: { $0 == "#" || $0 == "＃" }))
            guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { return nil }
            return name
        }
    }
}

public extension WorkspaceRecord {
    var noteKind: NoteKind { NoteKind(rawValue: values["kind"] ?? "") ?? .article }
    var tags: [String] { NoteTags.parse(values["tags"] ?? "") }
    var noteTags: [String] { NoteTags.combined(values) }
    var noteSources: [RecordID] {
        (values["sources"] ?? "").split(separator: ",").compactMap { value in
            UUID(uuidString: String(value)).map { RecordID(id.feature, key: $0) }
        }
    }
}
