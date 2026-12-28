import Foundation
import RecallContracts

public struct TextFileAdapter: KnowledgeAdapter {
    public let extensions: Set<String> = ["md", "markdown", "txt", "json"]
    public init() {}

    public func preview(_ url: URL) async throws -> KnowledgeItem {
        try Task.checkCancellation()
        guard url.isFileURL, extensions.contains(url.pathExtension.lowercased()) else {
            throw WorkspaceError.invalid(L10n.text("请选择 Markdown、TXT 或 JSON 文件。"))
        }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let metadata = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard metadata.isRegularFile == true, metadata.isSymbolicLink != true else {
            throw WorkspaceError.invalid(L10n.text("请选择普通文件。"))
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 1_048_576
        guard let data = try file.read(upToCount: limit + 1), data.count <= limit,
              let text = String(data: data, encoding: .utf8), !text.contains("\0"),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WorkspaceError.invalid(L10n.text("请选择 1 MB 以内的非空 UTF-8 文本。"))
        }
        try Task.checkCancellation()
        return KnowledgeItem(kind: .attachment, title: url.lastPathComponent, text: text)
    }
}
