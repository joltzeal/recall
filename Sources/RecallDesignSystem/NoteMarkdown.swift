import Foundation
import SwiftUI
import RecallContracts
import Textual

// Select Textual's existential overload for both local and remote attachments.
private let eraseAttachment: @Sendable (any Textual.Attachment) -> AnyAttachment = AnyAttachment.init

/// Share source positions with the editor while Textual lays out the preview.
struct NoteMarkdown: Sendable {
    let id = UUID()
    let source: String
    let content: AttributedString
    let preview: AttributedString
    let tasks: [URL: TaskMarker]

    struct TaskMarker: Sendable {
        let range: NSRange
        let done: Bool
    }

    init(_ source: String) {
        self.source = source
        let options = AttributedString.MarkdownParsingOptions(appliesSourcePositionAttributes: true)
        let parsed = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
        content = parsed
        var preview = parsed
        var tasks = [URL: TaskMarker]()
        for (url, range) in parsed.runs[\.imageURL] {
            if let url, NoteFile.key(for: url) != nil {
                preview[range].link = url
            }
        }
        // Only source-backed list markers can toggle a task. Code and escaped brackets stay literal.
        for (intent, range) in parsed.runs[\.presentationIntent] {
            guard intent?.components.contains(where: {
                if case .listItem = $0.kind { return true }
                return false
            }) == true, let position = parsed[range].runs.first?.markdownSourcePosition,
                  let indices = Range(position, in: source) else { continue }
            let prefix = source[indices.lowerBound...].prefix(4).lowercased()
            guard prefix == "[ ] " || prefix == "[x] ",
                  String(parsed[range].characters.prefix(4)).lowercased() == prefix,
                  let url = URL(string: "recall-task:" + UUID().uuidString) else { continue }
            let done = prefix == "[x] "
            let marker = NSRange(location: NSRange(indices, in: source).location + 1, length: 1)
            tasks[url] = TaskMarker(range: marker, done: done)
            let end = parsed.characters.index(range.lowerBound, offsetBy: 3)
            preview[range.lowerBound..<end].textual.attachment = eraseAttachment(NoteTaskMark(done: done))
            preview[range.lowerBound..<end].link = url
            if done { preview[end..<range.upperBound].strikethroughStyle = .single }
        }
        self.preview = preview
        self.tasks = tasks
    }

    static func excerpt(_ source: String) -> String {
        let sample = String(source.prefix(160))
        guard !sample.isEmpty, let parsed = try? AttributedString(markdown: sample) else { return sample }
        let text = String(parsed.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? sample : text
    }
}

extension NoteMarkdown: MarkupParser {
    func attributedString(for input: String) throws -> AttributedString {
        preview
    }
}

private struct NoteTaskMark: Textual.Attachment {
    let done: Bool
    var description: String { done ? "[x]" : "[ ]" }
    var body: some View { RecallTaskMark(done: done) }

    func sizeThatFits(_ proposal: ProposedViewSize, in environment: TextEnvironmentValues) -> CGSize {
        CGSize(width: ControlMetrics.checkSize, height: ControlMetrics.checkSize)
    }
}

private struct NoteImageLoader: AttachmentLoader {
    let files: NoteFiles

    func attachment(for url: URL, text: String, environment: ColorEnvironmentValues) async throws -> AnyAttachment {
        if let key = NoteFile.key(for: url) {
            let file = try await files.load(key)
            guard let bitmap = NSBitmapImageRep(data: file.data)?.cgImage else { throw URLError(.cannotDecodeContentData) }
            return eraseAttachment(NoteImageAttachment(bitmap: bitmap, description: text))
        }
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { throw URLError(.unsupportedURL) }
        let remote: any AttachmentLoader = .image()
        return eraseAttachment(try await remote.attachment(for: url, text: text, environment: environment))
    }
}

private struct NoteImageAttachment: Textual.Attachment {
    let bitmap: CGImage
    let description: String

    var body: some View {
        Image(bitmap, scale: 1, label: Text(verbatim: description)).resizable().scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, in environment: TextEnvironmentValues) -> CGSize {
        let width = CGFloat(bitmap.width)
        let height = CGFloat(bitmap.height)
        let scale = min(1, (proposal.width ?? width) / width, ControlMetrics.noteImageHeight / height)
        return CGSize(width: width * scale, height: height * scale)
    }
}

struct NoteMarkdownPreview: View {
    let document: NoteMarkdown
    let files: NoteFiles
    var setTask: ((NSRange, Bool) -> Void)?
    @Environment(\.openURL) private var openURL

    var body: some View {
        StructuredText(document.source, parser: document)
            .textual.imageAttachmentLoader(NoteImageLoader(files: files))
            .textual.textSelection(.enabled)
            .font(ContentFont.reading).foregroundStyle(Palette.ink).tint(Palette.focus)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.openURL, OpenURLAction { url in
                if let marker = document.tasks[url] {
                    setTask?(marker.range, !marker.done)
                    return .handled
                }
                openURL(url)
                return .handled
            })
            .id(document.id)
    }
}

struct NoteDocumentView: View {
    let text: String
    let files: NoteFiles
    @State private var document: NoteMarkdown?

    var body: some View {
        Group {
            if let document, document.source == text {
                NoteMarkdownPreview(document: document, files: files)
            } else {
                RecallLoading(L10n.text("正在排版笔记")).controlSize(.small)
            }
        }.task(id: text) {
            let result = await Task.detached(priority: .userInitiated) { [text] in NoteMarkdown(text) }.value
            if !Task.isCancelled { document = result }
        }
    }
}
