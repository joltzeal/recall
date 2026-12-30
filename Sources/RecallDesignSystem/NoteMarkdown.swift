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
    let hasImages: Bool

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
        var hasImages = false
        for (url, range) in parsed.runs[\.imageURL] {
            guard let url else { continue }
            hasImages = true
            if NoteFile.key(for: url) != nil { preview[range].link = url }
        }
        self.hasImages = hasImages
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
            // A top-level checklist already has a marker. Retain the list structure
            // for numbered and nested items, where indentation carries meaning.
            if let components = intent?.components, components.count == 3,
               case .paragraph = components[0].kind, case .unorderedList = components[2].kind {
                preview[range].presentationIntent = PresentationIntent(.paragraph, identity: components[0].identity)
            }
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
        guard source.contains("$") else { return preview }
        var result = AttributedString()
        for (intent, range) in preview.runs[\.presentationIntent] {
            let block = preview[range]
            guard let intent, case .paragraph = intent.components.first?.kind,
                  block.characters.contains("$") else {
                result.append(block)
                continue
            }
            if let equation = displayEquation(block, intent: intent) {
                result.append(equation)
            } else {
                appendInlineMath(in: block, to: &result)
            }
        }
        return result
    }

    // Multiline equations span several Foundation runs. Feed Textual's math
    // fence the original TeX, before Markdown processes its escapes.
    private func displayEquation(_ block: AttributedSubstring, intent: PresentationIntent) -> AttributedString? {
        guard intent.components.count == 1, let paragraph = intent.components.first,
              let first = block.runs.first?.markdownSourcePosition,
              let last = block.runs.last?.markdownSourcePosition,
              let start = Range(first, in: source)?.lowerBound,
              let end = Range(last, in: source)?.upperBound else { return nil }
        let raw = source[start..<end]
        guard raw.hasPrefix("$$"), raw.hasSuffix("$$"), raw.count > 4 else { return nil }
        let latex = raw.dropFirst(2).dropLast(2)
        guard !latex.contains("$$") else { return nil }
        var equation = AttributedString(String(latex))
        equation.presentationIntent = PresentationIntent(.codeBlock(languageHint: "math"), identity: paragraph.identity)
        return equation
    }

    @MainActor private func appendInlineMath(in block: AttributedSubstring, to result: inout AttributedString) {
        let parser = AttributedStringMarkdownParser.inlineMarkdown(syntaxExtensions: [.math])
        for run in block.runs {
            let piece = block[run.range]
            guard run.link == nil, run.imageURL == nil, run.inlinePresentationIntent?.contains(.code) != true,
                  piece.characters.contains("$"), let position = run.markdownSourcePosition,
                  let indices = Range(position, in: source), !source[indices].contains(#"\$"#) else {
                result.append(piece)
                continue
            }
            let text = String(piece.characters)
            var cursor = text.startIndex
            for match in text.matches(of: /\$(?![\s$])[^$\n]*?[^\s$]\$(?!\d)/) {
                guard var math = try? parser.attributedString(for: String(match.output)),
                      math.textual.attachment != nil else { continue }
                result.append(AttributedString(String(text[cursor..<match.range.lowerBound]), attributes: run.attributes))
                math.mergeAttributes(run.attributes, mergePolicy: .keepCurrent)
                result.append(math)
                cursor = match.range.upperBound
            }
            result.append(AttributedString(String(text[cursor...]), attributes: run.attributes))
        }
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
            return eraseAttachment(NoteImageAttachment(bitmap: bitmap, description: text, fileName: file.name))
        }
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { throw URLError(.unsupportedURL) }
        let remote: any AttachmentLoader = .image()
        return eraseAttachment(try await remote.attachment(for: url, text: text, environment: environment))
    }
}

private struct NoteImageAttachment: Textual.Attachment {
    let bitmap: CGImage
    let description: String
    let fileName: String

    private var captioned: Bool {
        !description.isEmpty && description != fileName
    }

    var body: some View {
        VStack(spacing: NoteTheme.captionGap) {
            Image(bitmap, scale: 1, label: Text(verbatim: description)).resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
            if captioned {
                Text(verbatim: description).font(ContentFont.record).foregroundStyle(Palette.muted)
                    .lineLimit(1).frame(height: NoteTheme.captionHeight)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, in environment: TextEnvironmentValues) -> CGSize {
        let width = CGFloat(bitmap.width)
        let height = CGFloat(bitmap.height)
        let scale = min(1, (proposal.width ?? width) / width, ControlMetrics.noteImageHeight / height)
        let caption = captioned ? NoteTheme.captionHeight + NoteTheme.captionGap : 0
        return CGSize(width: width * scale, height: height * scale + caption)
    }
}

private struct NoteHeadingStyle: StructuredText.HeadingStyle {
    func makeBody(configuration: Configuration) -> some View {
        let fonts = NoteTheme.headingFonts
        let level = min(max(configuration.headingLevel, 1), fonts.count)
        configuration.label
            .font(fonts[level - 1])
            .lineSpacing(NoteTheme.lineSpacing)
            .textual.blockSpacing(.init(top: NoteTheme.headingGap, bottom: NoteTheme.paragraphGap))
    }
}

private struct NoteParagraphStyle: StructuredText.ParagraphStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineSpacing(NoteTheme.lineSpacing)
            .textual.blockSpacing(.init(top: NoteTheme.paragraphGap, bottom: NoteTheme.paragraphGap))
    }
}

private struct NoteQuoteStyle: StructuredText.BlockQuoteStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Palette.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, NoteTheme.blockGap)
            .padding(.vertical, NoteTheme.quoteInset)
            .background(NoteTheme.quoteFill)
            .overlay(alignment: .leading) { Palette.focus.frame(width: NoteTheme.quoteRule) }
            .clipShape(UnevenRoundedRectangle(bottomTrailingRadius: NoteTheme.blockRadius,
                                              topTrailingRadius: NoteTheme.blockRadius))
            .textual.blockSpacing(.init(top: NoteTheme.blockGap, bottom: NoteTheme.blockGap))
    }
}

private struct NoteCodeStyle: StructuredText.CodeBlockStyle {
    func makeBody(configuration: Configuration) -> some View {
        NoteCodeBlock(configuration: configuration)
            .textual.blockSpacing(.init(top: NoteTheme.blockGap, bottom: NoteTheme.blockGap))
    }
}

private struct NoteCodeBlock: View {
    let configuration: StructuredText.CodeBlockStyleConfiguration
    @State private var collapsed = false
    @State private var copied = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NoteTheme.blockRadius)
        VStack(spacing: 0) {
            // Exclude the toolbar from Textual's AppKit selection overlay.
            Overflow { state in
                header.frame(width: state.containerWidth)
            }
            .textual.textSelection(.disabled)
            .frame(height: NoteTheme.codeHeader)
            if !collapsed {
                Palette.divider.frame(height: ControlMetrics.hairline)
                Overflow {
                    configuration.label
                        .font(NoteTheme.codeFont)
                        .lineSpacing(NoteTheme.lineSpacing)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(.leading, NoteTheme.codeGutter)
                        .padding(.trailing, NoteTheme.blockGap)
                        .padding(.vertical, NoteTheme.quoteInset)
                        .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                            if let text = layouts.first {
                                GeometryReader { geometry in
                                    let origin = geometry[text.origin]
                                    Canvas { context, _ in
                                        for (index, line) in text.layout.enumerated() {
                                            let number = Text(verbatim: String(index + 1))
                                                .font(ContentFont.codeCaption).foregroundStyle(Palette.muted)
                                            let point = CGPoint(x: origin.x - NoteTheme.codeGutterGap,
                                                                y: origin.y + line.typographicBounds.rect.midY)
                                            context.draw(number, at: point, anchor: .trailing)
                                        }
                                    }
                                }
                                .allowsHitTesting(false)
                            }
                        }
                }
            }
        }
        .background(Palette.section)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Palette.outline).allowsHitTesting(false) }
    }

    private var header: some View {
        HStack(spacing: ControlMetrics.noteItemGap) {
            IconButton(collapsed ? "chevron.right" : "chevron.down",
                       collapsed ? L10n.text("展开") : L10n.text("收起"),
                       size: 11, box: .compact, tint: Palette.muted) { collapsed.toggle() }
            Text(verbatim: configuration.languageHint ?? L10n.text("代码块"))
                .font(ContentFont.record).foregroundStyle(Palette.secondary).lineLimit(1)
            Spacer(minLength: 0)
            IconButton(copied ? "Check" : "Copy", copied ? L10n.text("已复制") : L10n.text("复制"),
                       size: 14, box: .compact, tint: copied ? Palette.focus : Palette.secondary) {
                configuration.codeBlock.copyToPasteboard()
                copied = true
            }
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                copied = false
            }
        }
        .padding(.horizontal, ControlMetrics.inset)
        .frame(height: NoteTheme.codeHeader)
    }
}

private struct NoteTableStyle: StructuredText.TableStyle {
    func makeBody(configuration: Configuration) -> some View {
        let rule = NoteTheme.gridLine
        Overflow { state in
            let width = state.containerWidth.map { max(0, $0 - 2 * rule) }
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: width, idealWidth: width, alignment: .leading)
                .textual.tableBackground { layout in
                    Canvas { context, size in
                        guard layout.numberOfRows > 0 else { return }
                        var header = layout.rowBounds(0)
                        header.size.width = size.width
                        context.fill(Path(header), with: .style(Palette.action))
                    }
                }
                .textual.tableOverlay { layout in
                    Canvas { context, _ in
                        for divider in layout.dividers() {
                            context.fill(Path(divider), with: .style(Palette.outline))
                        }
                    }
                }
                .padding(rule)
                .border(Palette.outline, width: rule)
        }
        .textual.tableCellSpacing(horizontal: rule, vertical: rule)
        .textual.blockSpacing(.init(top: NoteTheme.tableTop, bottom: NoteTheme.tableBottom))
    }
}

private struct NoteTableCellStyle: StructuredText.TableCellStyle {
    func makeBody(configuration: Configuration) -> some View {
        let cell = configuration.label
            .font(ContentFont.body).fontWeight(configuration.row == 0 ? .medium : .regular)
            .lineSpacing(NoteTheme.lineSpacing)
            .padding(NoteTheme.cellInset)
        // Stretch each column once, leaving the body cells' Markdown alignment to the grid.
        if configuration.row == 0 {
            cell.frame(minWidth: NoteTheme.cellWidth, maxWidth: .infinity, alignment: .leading)
        } else {
            cell
        }
    }
}

struct NoteMarkdownPreview: View {
    let document: NoteMarkdown
    let files: NoteFiles
    var selectable = true
    var setTask: ((NSRange, Bool) -> Void)?
    @Environment(\.openURL) private var openURL

    var body: some View {
        if selectable {
            content.textual.textSelection(.enabled)
        } else {
            content.textual.textSelection(.disabled)
        }
    }

    private var content: some View {
        StructuredText(document.source, parser: document)
            .textual.headingStyle(NoteHeadingStyle())
            .textual.paragraphStyle(NoteParagraphStyle())
            .textual.blockQuoteStyle(NoteQuoteStyle())
            .textual.codeBlockStyle(NoteCodeStyle())
            .textual.tableStyle(NoteTableStyle())
            .textual.tableCellStyle(NoteTableCellStyle())
            .textual.imageAttachmentLoader(NoteImageLoader(files: files))
            .font(ContentFont.lead).foregroundStyle(Palette.ink).tint(Palette.link)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.openURL, OpenURLAction { url in
                if let marker = document.tasks[url] {
                    setTask?(marker.range, !marker.done)
                    return .handled
                }
                openURL(url)
                return .handled
            })
    }
}

struct NoteDocumentView: View {
    let text: String
    let files: NoteFiles
    var selectable = true
    @State private var document: NoteMarkdown?

    var body: some View {
        Group {
            if let document, document.source == text {
                NoteMarkdownPreview(document: document, files: files, selectable: selectable)
                    .id(document.id)
            } else {
                RecallLoading(L10n.text("正在排版笔记")).controlSize(.small)
            }
        }.task(id: text) {
            let result = await Task.detached(priority: .userInitiated) { [text] in NoteMarkdown(text) }.value
            if !Task.isCancelled { document = result }
        }
    }
}
