import Foundation
import PDFKit
import RecallContracts

public struct MediaFileAdapter: KnowledgeAdapter {
    public let extensions: Set<String> = ["pdf", "png", "jpg", "jpeg", "heic", "tiff"]
    public init() {}

    public func preview(_ url: URL) async throws -> KnowledgeItem {
        guard url.isFileURL, extensions.contains(url.pathExtension.lowercased()) else {
            throw WorkspaceError.invalid(L10n.text("请选择 PDF 或图片。"))
        }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let metadata = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard metadata.isRegularFile == true, metadata.isSymbolicLink != true else {
            throw WorkspaceError.invalid(L10n.text("请选择普通文件。"))
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let maxBytes = 20 * 1024 * 1024
        guard let data = try file.read(upToCount: maxBytes + 1), data.count <= maxBytes else {
            throw WorkspaceError.invalid(L10n.text("请选择 20 MB 以内的文件。"))
        }
        let text: String
        if url.pathExtension.lowercased() == "pdf" {
            guard let document = PDFDocument(data: data), !document.isLocked else {
                throw WorkspaceError.invalid(L10n.text("无法打开此 PDF。"))
            }
            var pages = [String]()
            var length = 0
            for index in 0..<document.pageCount {
                try Task.checkCancellation()
                if let page = document.page(at: index)?.string {
                    length += page.utf8.count + 1
                    guard length <= 1_048_576 else { throw WorkspaceError.invalid(L10n.text("PDF 文字超过 1 MB，请先拆分。")) }
                    pages.append(page)
                }
            }
            text = pages.joined(separator: "\n")
        } else {
            text = try await LocalRecognition().recognize(data)
        }
        try Task.checkCancellation()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WorkspaceError.invalid(L10n.text("未找到可提取的文字。"))
        }
        return KnowledgeItem(kind: .attachment, title: url.lastPathComponent, text: text)
    }
}
