import Foundation

public enum MarkdownBlock: Equatable, Sendable {
    case heading(Int, String)
    case code(String, String)
    case table([[String]])
    case task(Bool, String)
    case quote(String)
    case rule
    case text(String)

    public static func parse(_ source: String) -> [Self] {
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var blocks = [Self]()
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            i += 1
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fence = String(trimmed.prefix(while: { $0 == trimmed.first }))
                let start = i
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { i += 1 }
                blocks.append(.code(String(trimmed.dropFirst(fence.count)), lines[start..<i].joined(separator: "\n")))
                if i < lines.count { i += 1 }
                continue
            }
            let level = trimmed.prefix(while: { $0 == "#" }).count
            if (1...6).contains(level), trimmed.dropFirst(level).first == " " {
                blocks.append(.heading(level, String(trimmed.dropFirst(level + 1))))
            } else if ["---", "***", "___"].contains(trimmed) {
                blocks.append(.rule)
            } else if trimmed.hasPrefix("> ") {
                blocks.append(.quote(String(trimmed.dropFirst(2))))
            } else if ["- [ ] ", "- [x] ", "* [ ] ", "* [x] "].contains(trimmed.prefix(6).lowercased()) {
                blocks.append(.task(trimmed.prefix(6).lowercased().contains("x"), String(trimmed.dropFirst(6))))
            } else if line.contains("|"), i < lines.count, isSeparator(lines[i], columns: cells(line).count) {
                var table = [cells(line)]
                i += 1
                while i < lines.count && lines[i].contains("|") {
                    table.append(cells(lines[i]))
                    i += 1
                }
                blocks.append(.table(table))
            } else if !trimmed.isEmpty {
                let bullet = trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ")
                blocks.append(.text(bullet ? "•  " + trimmed.dropFirst(2) : line))
            }
        }
        return blocks
    }

    private static func cells(_ line: String) -> [String] {
        var value = line.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("|") { value.removeFirst() }
        if value.hasSuffix("|") { value.removeLast() }
        return value.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isSeparator(_ line: String, columns: Int) -> Bool {
        let parts = cells(line)
        return line.contains("|") && parts.count == columns && parts.allSatisfy {
            let dash = $0.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return dash.count >= 3 && dash.allSatisfy { $0 == "-" }
        }
    }
}

public enum MarkdownFile {
    public static func read(_ url: URL, feature: Feature) async throws -> Draft {
        guard url.isFileURL, ["md", "markdown", "txt"].contains(url.pathExtension.lowercased()),
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw WorkspaceError.invalid(L10n.text("请选择 Markdown 或 TXT 文件。"))
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 8 * 1024 * 1024
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit, var body = String(data: data, encoding: .utf8), !body.contains("\0") else {
            throw WorkspaceError.invalid(L10n.text("请选择 8 MB 以内的 UTF-8 文本文件。"))
        }
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        var draft = feature.draft(text: body)
        draft.values["kind"] = NoteKind.article.rawValue
        draft.values["title"] = url.deletingPathExtension().lastPathComponent
        return draft
    }

    public static func write(_ record: WorkspaceRecord, to url: URL) async throws {
        guard url.isFileURL else { throw WorkspaceError.unavailable }
        let text = record.values["body"] ?? ""
        guard !text.isEmpty else { throw WorkspaceError.invalid(L10n.text("笔记暂无可导出的正文。")) }
        try Data(text.utf8).write(to: url, options: .atomic)
    }
}
