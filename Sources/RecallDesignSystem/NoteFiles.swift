import AppKit
import SwiftUI
import UniformTypeIdentifiers
import RecallContracts

struct NotePaste: Sendable {
    let key = String(UUID().uuidString.suffix(12))
    let file: NoteFile

    var markdown: String {
        let type = UTType(filenameExtension: (file.name as NSString).pathExtension)
        let image = type?.conforms(to: .image) == true
        let label = file.name.map { character in
            if character.isNewline { return " " }
            return "\\[]*_~\u{60}<>".contains(character) ? "\\" + String(character) : String(character)
        }.joined()
        return "\(image ? "!" : "")[\(label)](\(NoteFile.scheme):\(key))"
    }

    static func read(_ inputs: [CollectionInput]) async throws -> [NotePaste] {
        var result = [NotePaste]()
        for input in inputs {
            try Task.checkCancellation()
            let file: NoteFile
            switch input {
            case .file(let url):
                file = try readFile(url)
            case .data(let data, let name):
                guard data.count <= NoteFile.maxBytes else { throw WorkspaceError.invalid(L10n.text("单个文件不能超过 20 MB。")) }
                file = NoteFile(name: name, data: data)
            case .text:
                throw WorkspaceError.invalid(L10n.text("请单独粘贴文件或文字。"))
            }
            result.append(NotePaste(file: file))
        }
        return result
    }

    private static func readFile(_ url: URL) throws -> NoteFile {
        guard url.isFileURL else { throw WorkspaceError.unavailable }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize else {
            throw WorkspaceError.invalid(L10n.text("请选择普通文件。"))
        }
        guard size <= NoteFile.maxBytes else { throw WorkspaceError.invalid(L10n.text("单个文件不能超过 20 MB。")) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: size + 1) ?? Data()
        guard data.count == size else { throw WorkspaceError.invalid(L10n.text("文件已变化，请重新粘贴。")) }
        return NoteFile(name: url.lastPathComponent, data: data)
    }
}

struct NoteFiles {
    let record: RecordID
    let archive: (any NoteArchive)?
    var pending: [String: NoteFileSource] = [:]

    func load(_ key: String) async throws -> NoteFile {
        if case .pasted(let file) = pending[key] { return file }
        guard let archive else { throw WorkspaceError.unavailable }
        if case .merged(let source) = pending[key] { return try await archive.file(for: source, key: key) }
        return try await archive.file(for: record, key: key)
    }
}

// Resolve just the first local image for visible rows. Never fetch remote Markdown links.
struct NoteThumbnail: View {
    let row: WorkspaceRecord
    let archive: any NoteArchive
    @State private var image: NSImage?

    static func firstImageKey(in source: String) -> String? {
        guard source.contains("![") else { return nil }
        guard let match = source.firstMatch(of: #/!\[(?:\\.|[^\]\\\r\n])*\]\(recall-file:([A-Fa-f0-9]{12})\)/#) else {
            return nil
        }
        return String(match.1)
    }

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: ControlMetrics.noteThumbnail, height: ControlMetrics.noteThumbnail)
                    .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
                    .accessibilityHidden(true)
            }
        }
        .task(id: row.revision) {
            image = nil
            let data: Data?
            if let imageID = row.imageID {
                data = try? await archive.image(for: row.id, key: imageID)
            } else if let key = Self.firstImageKey(in: row.value("body")) {
                data = try? await archive.file(for: row.id, key: key).data
            } else {
                return
            }
            guard !Task.isCancelled else { return }
            image = data.flatMap(NSImage.init(data:))
        }
        .onDisappear { image = nil }
    }
}

struct NoteInlineImage: View {
    let files: NoteFiles
    let key: String
    let url: URL
    let label: String
    @State private var bitmap: NSImage?

    var body: some View {
        RecallLink(destination: url) {
            if let bitmap {
                Image(nsImage: bitmap).resizable().scaledToFit().frame(maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
                    .accessibilityLabel(label)
            } else {
                Text(verbatim: label)
            }
        }
        .task(id: key) {
            bitmap = nil
            if let file = try? await files.load(key), !Task.isCancelled {
                bitmap = NSImage(data: file.data)
            }
        }
    }
}

extension View {
    func noteFileLinks(_ files: NoteFiles) -> some View {
        modifier(NoteFileLinks(files: files))
    }
}

private struct NoteFileLinks: ViewModifier {
    let files: NoteFiles
    @State private var selection: String?
    @State private var failed = false

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                if let key = NoteFile.key(for: url) {
                    selection = key
                    return .handled
                }
                return ["https", "http"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
            })
            .task(id: selection) {
                guard let key = selection else { return }
                defer { if selection == key { selection = nil } }
                do {
                    let file = try await files.load(key)
                    guard !Task.isCancelled else { return }
                    guard let url = RecallFilePanel.save(name: file.name, title: L10n.text("另存笔记文件")) else { return }
                    try file.data.write(to: url, options: .atomic)
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
            .recallAlert(L10n.text("无法另存文件"), isPresented: $failed, message: L10n.text("文件读取或保存失败，请重试。"))
    }
}
