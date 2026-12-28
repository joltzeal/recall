import Foundation

/// Extracts the small title and preview while scanning the body in place.
/// The body is never split into an array and no full-line copy is made for
/// ordinary whitespace trimming.
enum NoteExcerpt {
    private struct Line {
        let content: Range<String.Index>
        let next: String.Index
    }

    static func extract(title rawTitle: String, body: String) -> (title: String, preview: String)? {
        guard let first = firstContentLine(in: body, from: body.startIndex) else { return nil }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            return (title, prefix(of: first, in: body, limit: 160))
        }
        let derivedTitle = prefix(of: first, in: body, limit: 80)
        guard let second = firstContentLine(in: body, from: first.next) else {
            return (derivedTitle, "")
        }
        return (derivedTitle, prefix(of: second, in: body, limit: 160))
    }

    private static func prefix(of line: Line, in body: String, limit: Int) -> String {
        // Trimming is scalar-based, so a combining mark can leave the trimmed
        // boundary inside a grapheme. Only that rare case materializes the line.
        if let lower = line.content.lowerBound.samePosition(in: body),
           let upper = line.content.upperBound.samePosition(in: body) {
            return String(body[lower..<upper].prefix(limit))
        }
        let scalarSlice = body.unicodeScalars[line.content]
        return String(String.UnicodeScalarView(scalarSlice).prefix(limit))
    }

    private static func firstContentLine(in body: String, from start: String.Index) -> Line? {
        let whitespace = CharacterSet.whitespaces
        let scalars = body.unicodeScalars
        var cursor = start
        let end = body.endIndex
        while cursor < end {
            var contentStart = cursor
            var contentEnd = cursor
            while contentEnd < end, !body[contentEnd].isNewline {
                contentEnd = body.index(after: contentEnd)
            }
            let next = contentEnd < end ? body.index(after: contentEnd) : end
            while contentStart < contentEnd, whitespace.contains(scalars[contentStart]) {
                contentStart = scalars.index(after: contentStart)
            }
            while contentEnd > contentStart {
                let previous = scalars.index(before: contentEnd)
                guard whitespace.contains(scalars[previous]) else { break }
                contentEnd = previous
            }
            if contentStart < contentEnd {
                return Line(content: contentStart..<contentEnd, next: next)
            }
            cursor = next
        }
        return nil
    }
}
