import Foundation
import RecallContracts

/// Only the user's message and the explicitly attached materials can create roots.
/// The model selects opaque handles. Providers alone can issue child handles.
actor ResourceReader {
    static let name = "read_resource"
    private let roots: [String: ContentResource.Child]
    private var loaded = [String: ContentResource]()
    private var issued = [String: ContentResource.Child]()

    init(run: BotRun, workspace: Workspace) {
        var entries = run.materials.map { material in
            ContentResource.Child(material.title) { ContentResource(text: material.text) }
        }
        if !workspace.providers.isEmpty,
           let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            var seen = Set<URL>()
            for match in detector.matches(in: run.text, range: NSRange(run.text.startIndex..., in: run.text)) {
                guard entries.count < 32, let range = Range(match.range, in: run.text),
                      run.text[range].lowercased().hasPrefix("https://"),
                      let url = match.url, url.scheme?.lowercased() == "https",
                      url.user == nil, url.password == nil, seen.insert(url).inserted,
                      let provider = workspace.provider(for: url.absoluteString) else { continue }
                entries.append(ContentResource.Child(url.absoluteString) {
                    try await provider.resource(at: url)
                })
            }
        }
        roots = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ("R\($0.offset + 1)", $0.element) })
    }

    nonisolated var index: String {
        guard !roots.isEmpty else { return "" }
        return "本轮资料编号\n" + roots.keys.sorted().map { key in
            key + " " + ContextManager.fit(roots[key]?.name.debugDescription ?? "", bytes: 256)
        }.joined(separator: "\n")
    }

    nonisolated var tools: [CollaborationTool] {
        guard !roots.isEmpty else { return [] }
        let tool = CollaborationTool(
            name: Self.name,
            description: "Read selected sources as numbered lines. Open returned child references to explore further.",
            arguments: ["ref": "Source or child reference", "start": "First line, starting at 1",
                        "offset": "Continuation offset within the first line, only as returned by a previous page",
                        "query": "Optional literal text to find within this resource"],
            required: ["ref"], title: L10n.text("读取资料"), kind: .lookup
        ) { fields in
            guard let ref = fields["ref"], let start = Int(fields["start"] ?? "1"), start > 0,
                  let offset = Int(fields["offset"] ?? "0"), offset >= 0 else {
                throw WorkspaceError.invalid(L10n.text("工具参数不完整或包含未知字段，请重试。"))
            }
            return .text(try await self.read(ref, start: start, offset: offset, query: fields["query"]))
        }
        return [tool]
    }

    private func read(_ ref: String, start: Int, offset: Int, query: String?) async throws -> String {
        guard let source = roots[ref] ?? issued[ref] else { throw WorkspaceError.unavailable }
        let resource: ContentResource
        if let cached = loaded[ref] {
            resource = cached
        } else {
            resource = try await source.open()
            try Task.checkCancellation()
            loaded[ref] = resource
        }
        var result = ContextManager.fit(source.name, bytes: 512)
        var remainingBytes = 15_500
        var lineNumber = 0
        var count = 0
        func append(_ line: String, child: ContentResource.Child? = nil) -> Bool {
            lineNumber += 1
            guard lineNumber >= start else { return true }
            if let query, !query.isEmpty, !line.localizedStandardContains(query) { return true }
            guard count < 100, remainingBytes > 64 else {
                result += "\nnext start=\(lineNumber)"
                return false
            }
            let skip = lineNumber == start ? offset : 0
            let content = skip == 0 ? line : String(line.unicodeScalars.dropFirst(skip))
            let prefix = "\(lineNumber) "
            remainingBytes -= 6 + prefix.utf8.count
            let portion = ContextManager.takePrefix(content, remaining: &remainingBytes)
            result += "\n" + prefix + portion
            if let child { issued["\(ref).\(lineNumber)"] = child }
            if portion.utf8.count < content.utf8.count {
                result += "\nnext start=\(lineNumber) offset=\(skip + portion.unicodeScalars.count)"
                return false
            }
            count += 1
            return true
        }
        var remaining = resource.text[...]
        while !remaining.isEmpty {
            try Task.checkCancellation()
            let end = remaining.firstIndex(where: \.isNewline) ?? remaining.endIndex
            if !append(String(remaining[..<end])) { return result }
            remaining = remaining[end...].dropFirst()
        }
        for child in resource.children {
            try Task.checkCancellation()
            if !append("\(ref).\(lineNumber + 1) " + child.name, child: child) { return result }
        }
        return result + (count == 0 ? "\nNo matching lines." : "\nEnd.")
    }
}
