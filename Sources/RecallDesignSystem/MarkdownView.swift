import SwiftUI
import RecallContracts

struct MarkdownView: View {
    let text: String
    var textColor = Palette.secondary
    var compact = false
    var assistant = false
    var streaming = false
    var picture: ((String, String) -> AnyView)?
    @State private var expanded = false
    @State private var blocks = [MarkdownBlock]()

    var body: some View {
        let collapsed = compact && !expanded
        LazyVStack(alignment: .leading, spacing: compact ? 5 : 9) {
            ForEach(blocks.indices.prefix(collapsed ? 4 : blocks.count), id: \.self) { index in
                block(blocks[index])
                    .lineLimit(collapsed ? 4 : nil)
            }
            if compact && (blocks.count > 4 || text.count > 100) {
                RecallButton(expanded ? L10n.text("收起描述") : L10n.text("展开描述")) { expanded.toggle() }
                    .buttonStyle(FlatButton(.quiet)).font(ContentFont.caption).foregroundStyle(Palette.nav)
            }
        }
        .font(compact ? ContentFont.record : (assistant ? ContentFont.reading : ContentFont.body)).foregroundStyle(textColor)
        .lineSpacing(assistant ? 6 : 4).textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            ["https", "http"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
        })
        .task(id: text) {
            expanded = false
            let parsed = await Task.detached(priority: .userInitiated) { [text] in
                MarkdownBlock.parse(text)
            }.value
            guard !Task.isCancelled else { return }
            blocks = parsed
        }
    }

    nonisolated private static func inlineContent(_ string: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: string, options: options)) ?? AttributedString(string)
    }

    @ViewBuilder private func inline(_ string: String) -> some View {
        let content = Self.inlineContent(string)
        if let picture, string.contains("!["), content.runs.contains(where: { $0.imageURL != nil }) {
            let pieces = Self.splitImages(content)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(pieces.indices, id: \.self) { index in
                    let piece = pieces[index]
                    if let url = piece.runs.first?.imageURL {
                        picture(url.absoluteString, String(piece.characters))
                    } else {
                        Text(piece)
                    }
                }
            }
        } else {
            Text(content)
        }
    }

    // Keep adjacent emphasis and links in one text view, splitting only at image runs.
    static func splitImages(_ value: AttributedString) -> [AttributedString] {
        var parts = [AttributedString]()
        var start = value.startIndex
        for run in value.runs where run.imageURL != nil {
            if start < run.range.lowerBound { parts.append(AttributedString(value[start..<run.range.lowerBound])) }
            parts.append(AttributedString(value[run.range]))
            start = run.range.upperBound
        }
        if start < value.endIndex { parts.append(AttributedString(value[start...])) }
        return parts
    }

    @ViewBuilder private func block(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let title):
            inline(title).font(ContentFont.markdownHeading(level, compact: true))
                .foregroundStyle(Palette.ink).padding(.top, 7)
        case .text(let value):
            inline(value)
        case .task(let done, let title):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                RecallTaskMark(done: done)
                inline(title).strikethrough(done)
            }
        case .quote(let value):
            inline(value).padding(.leading, 12).overlay(alignment: .leading) { Palette.accent.frame(width: 2) }
        case .rule:
            Palette.divider.frame(height: 1).padding(.vertical, 4)
        case .code(let language, let code):
            if assistant {
                RecallAICode(language: language, code: code, streaming: streaming)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    if !language.isEmpty { Text(language).font(ContentFont.caption).foregroundStyle(Palette.muted) }
                    ScrollView(.horizontal) {
                        Text(verbatim: code).font(ContentFont.code).fixedSize()
                    }
                }.padding(12).background(Palette.canvas, in: RoundedRectangle(cornerRadius: 7))
            }
        case .table(let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 1, verticalSpacing: 1) {
                    ForEach(rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(rows[row].indices, id: \.self) { column in
                                inline(rows[row][column]).fontWeight(row == 0 ? .semibold : .regular)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                            }
                        }.background(row == 0 ? Palette.input : Palette.modal)
                    }
                }.background(Palette.divider).clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}
