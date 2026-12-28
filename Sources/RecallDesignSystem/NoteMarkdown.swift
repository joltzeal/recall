import Foundation
import SwiftUI
import RecallContracts

/// The editor and preview share a single Foundation Markdown parse.
struct NoteMarkdown: Sendable {
    let source: String
    let content: AttributedString
    let paragraphs: [Paragraph]

    init(_ source: String) {
        self.source = source
        let options = AttributedString.MarkdownParsingOptions(appliesSourcePositionAttributes: true)
        content = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
        paragraphs = Self.group(content)
    }

    static func excerpt(_ source: String) -> String {
        let sample = String(source.prefix(160))
        guard !sample.isEmpty, let parsed = try? AttributedString(markdown: sample) else { return sample }
        let text = String(parsed.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? sample : text
    }

    struct Paragraph: Identifiable, Sendable {
        let id: Int
        let intent: PresentationIntent?
        let text: AttributedString
        var cells = [[AttributedString]]()
        var image: URL?
    }

    // Use parser positions to distinguish repeated tasks from escaped text or code examples.
    func taskMarker(in paragraph: Paragraph) -> NSRange? {
        guard paragraph.intent?.components.contains(where: {
            if case .listItem = $0.kind { return true }
            return false
        }) == true, let position = paragraph.text.runs.first?.markdownSourcePosition,
              let range = Range(position, in: source) else { return nil }
        let prefix = source[range.lowerBound...].prefix(4).lowercased()
        guard prefix == "[ ] " || prefix == "[x] " else { return nil }
        return NSRange(location: NSRange(range, in: source).location + 1, length: 1)
    }

    private static func group(_ content: AttributedString) -> [Paragraph] {
        var result = [Paragraph]()
        var tableID: Int?
        var rowID: Int?
        for (intent, range) in content.runs[\.presentationIntent] {
            let text = AttributedString(content[range])
            let components = intent?.components ?? []
            if let table = components.last, case .table = table.kind, components.count >= 3 {
                if tableID != table.identity {
                    result.append(Paragraph(id: result.count, intent: intent, text: text))
                    tableID = table.identity
                    rowID = nil
                }
                let index = result.count - 1
                if rowID != components[1].identity {
                    result[index].cells.append([])
                    rowID = components[1].identity
                }
                let row = result[index].cells.count - 1
                result[index].cells[row].append(text)
            } else {
                for (url, span) in text.runs[\.imageURL] {
                    let image = url?.scheme == NoteFile.scheme ? url : nil
                    result.append(Paragraph(id: result.count, intent: intent,
                                            text: AttributedString(text[span]), image: image))
                }
            }
        }
        return result
    }
}

struct NoteMarkdownPreview: View {
    let document: NoteMarkdown
    let files: NoteFiles
    var setTask: ((NSRange, Bool) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(document.paragraphs) { paragraph in
                block(paragraph).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(ContentFont.reading).lineSpacing(5).foregroundStyle(Palette.ink)
        .textSelection(.enabled).tint(Palette.focus)
    }

    @ViewBuilder private func block(_ paragraph: NoteMarkdown.Paragraph) -> some View {
        let components = paragraph.intent?.components ?? []
        let text = paragraph.text
        if let url = paragraph.image, let key = NoteFile.key(for: url) {
            NoteInlineImage(files: files, key: key, url: url, label: String(text.characters))
        } else if !paragraph.cells.isEmpty {
            table(paragraph.cells)
        } else if case .header(let level) = components.first?.kind {
            Text(text).font(Font(ContentFont.editorHeading(level)))
                .padding(.top, paragraph.id == 0 ? 0 : 10).padding(.bottom, 2)
        } else if case .codeBlock(let language) = components.first?.kind {
            VStack(alignment: .leading, spacing: 8) {
                if let language, !language.isEmpty {
                    Text(language).font(ContentFont.caption).foregroundStyle(Palette.muted)
                }
                ScrollView(.horizontal) {
                    Text(verbatim: String(text.characters).trimmingCharacters(in: .newlines))
                        .font(ContentFont.code).fixedSize()
                }
            }.padding(13).background(Palette.canvas, in: RoundedRectangle(cornerRadius: 8))
        } else if components.first?.kind == .thematicBreak {
            Palette.divider.frame(height: 1)
        } else if let item = components.first(where: { if case .listItem = $0.kind { true } else { false } }),
                  case .listItem(let number) = item.kind {
            let lists = components.filter { $0.kind == .orderedList || $0.kind == .unorderedList }
            let prefix = String(text.characters.prefix(4)).lowercased()
            let task = prefix == "[ ] " || prefix == "[x] "
            let done = prefix == "[x] "
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if task {
                    if let setTask, let marker = document.taskMarker(in: paragraph) {
                        RecallCheckbox(String(text.characters.dropFirst(4)), isOn: Binding(
                            get: { done }, set: { setTask(marker, $0) }
                        ), showsLabel: false)
                    } else {
                        RecallTaskMark(done: done)
                    }
                    Text(AttributedString(text[text.characters.dropFirst(4).startIndex...]))
                        .strikethrough(done).foregroundStyle(done ? Palette.muted : Palette.ink)
                } else {
                    Text(lists.first?.kind == .orderedList ? "\(number)." : "•").fixedSize()
                    Text(text)
                }
            }.padding(.leading, CGFloat(max(0, lists.count - 1)) * 16)
        } else if components.contains(where: { $0.kind == .blockQuote }) {
            Text(text).foregroundStyle(Palette.secondary)
                .padding(.leading, 13).padding(.vertical, 4)
                .overlay(alignment: .leading) { Capsule().fill(Palette.divider).frame(width: 3) }
        } else {
            Text(text)
        }
    }

    private func table(_ rows: [[AttributedString]]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(rows[row].indices, id: \.self) { column in
                            Text(rows[row][column]).fontWeight(row == 0 ? .semibold : .regular)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.background(row == 0 ? Palette.input : .clear)
                }
            }.background(Palette.section).clipShape(RoundedRectangle(cornerRadius: 7))
        }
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
