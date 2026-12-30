import Foundation

public enum ContextManager {
    /// Budget the escaped string before it becomes part of a JSON message.
    package static func fit(_ text: String, bytes: Int) -> String {
        var remaining = bytes - 3
        let portion = takePrefix(text, remaining: &remaining)
        return portion.utf8.count == text.utf8.count ? text : portion + "…"
    }

    /// Keep the unused budget for subsequent lines and pagination markers.
    package static func takePrefix(_ text: String, remaining: inout Int) -> String {
        for index in text.unicodeScalars.indices {
            let scalar = text.unicodeScalars[index]
            let cost = switch scalar.value {
            case 0..<32: 6
            case 34, 92: 2
            default: scalar.utf8.count
            }
            guard cost <= remaining else { return String(text.unicodeScalars[..<index]) }
            remaining -= cost
        }
        return text
    }

    public static func excerpts(for question: String, from sources: [CollaborationSource],
                                maximumBytes: Int = 60_000) throws -> [CollaborationSource] {
        var seen = Set<RecordID>()
        let unique = sources.filter { seen.insert($0.id).inserted }
        guard !unique.isEmpty else { return [] }
        let budget = min(60_000, maximumBytes) / unique.count
        guard budget >= 256 else { throw WorkspaceError.invalid(L10n.text("所选资料过多，请分批发送。")) }
        let query = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256))
        var words = query.isEmpty ? [] : [query]
        query.enumerateSubstrings(in: query.startIndex..., options: .byWords) { word, _, _, stop in
            if let word, word.count > 1, word != query { words.append(word) }
            if words.count == 10 { stop = true }
        }
        return try unique.enumerated().map { index, source in
            try Task.checkCancellation()
            let prefix = "[\(index + 1)] "
            var excerpt = fit(source.text, bytes: budget - 12)
            if excerpt != source.text {
                let heading = fit(source.title, bytes: min(budget / 4, 256))
                for word in words {
                    guard let match = source.text.range(of: word, options: .caseInsensitive) else { continue }
                    let start = source.text.index(match.lowerBound, offsetBy: -min(120, budget / 24),
                                                  limitedBy: source.text.startIndex) ?? source.text.startIndex
                    if start > source.text.startIndex {
                        excerpt = fit(heading + "\n…" + source.text[start...], bytes: budget - 12)
                    }
                    break
                }
            }
            return CollaborationSource(id: source.id, title: source.title, text: prefix + excerpt)
        }
    }
}
