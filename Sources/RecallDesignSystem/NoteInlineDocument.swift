import AppKit
import SwiftUI
import RecallContracts

/// Keep source ranges stable while an active block is incomplete (for example an open fence).
/// Every replacement uses UTF-16 offsets from the original draft, including its line endings.
struct NoteBlocks {
    private(set) var source: String
    private(set) var ranges: [NSRange]
    private var appendedSpacing = 0

    init(_ document: NoteMarkdown) {
        source = document.source
        let text = document.source as NSString
        var starts = [0]
        var previous: Int?
        for run in document.content.runs {
            guard let block = run.presentationIntent?.components.last, block.identity != previous,
                  let position = run.markdownSourcePosition,
                  let indices = Range(position, in: document.source) else { continue }
            previous = block.identity
            let offset = NSRange(indices, in: document.source).location
            let start = text.lineRange(for: NSRange(location: offset, length: 0)).location
            if let last = starts.last, start > last { starts.append(start) }
        }
        ranges = zip(starts, starts.dropFirst() + [text.length]).map { start, end in
            var stop = end
            while stop > start && (text.character(at: stop - 1) == 10 || text.character(at: stop - 1) == 13) {
                stop -= 1
            }
            return NSRange(location: start, length: stop - start)
        }
        if text.length > 0 { ranges.append(NSRange(location: text.length, length: 0)) }
    }

    subscript(index: Int) -> String {
        (source as NSString).substring(with: ranges[index])
    }

    mutating func replace(_ index: Int, with value: String) {
        let range = ranges[index]
        if index == ranges.count - 1, value.isEmpty, appendedSpacing > 0 {
            let start = range.location - appendedSpacing
            source = (source as NSString).substring(to: start)
            ranges[index] = NSRange(location: start, length: 0)
            appendedSpacing = 0
            return
        }
        if index == ranges.count - 1, range.location == source.utf16.count, range.length == 0,
           !source.isEmpty, !value.isEmpty {
            let newline = source.contains("\r\n") ? "\r\n" : "\n"
            let lines = source.reversed().prefix(while: \.isNewline).count
            source += String(repeating: newline, count: max(0, 2 - lines))
            ranges[index].location = source.utf16.count
            appendedSpacing = ranges[index].location - range.location
        }
        let delta = value.utf16.count - range.length
        source = (source as NSString).replacingCharacters(in: ranges[index], with: value)
        ranges[index].length += delta
        if delta != 0 {
            for next in ranges.indices.dropFirst(index + 1) { ranges[next].location += delta }
        }
    }
}

struct NoteInlineDocument: View {
    @Binding var text: String
    let document: NoteMarkdown?
    let files: NoteFiles
    let commands: NoteCommands
    var focused: FocusState<String?>.Binding
    let inset: CGFloat
    let busy: Bool
    let paste: ([CollectionInput], NSRange) -> Void
    @State private var blocks: NoteBlocks?
    @State private var active: Int?
    @State private var hovered: Int?
    @State private var insertionPoint: CGPoint?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NoteTheme.blockGap) {
                if let blocks {
                    ForEach(blocks.ranges.indices, id: \.self) { index in
                        if active == index {
                            editor(at: index)
                        } else if blocks.ranges[index].length == 0 {
                            RecallButton { activate(index) } label: {
                                Text(L10n.text("输入 / 插入内容")).font(ContentFont.reading)
                                    .foregroundStyle(Palette.muted)
                                    .frame(maxWidth: .infinity, minHeight: NoteTheme.inlineMinHeight, alignment: .leading)
                            }
                            .buttonStyle(FlatButton(.fitted))
                        } else {
                            block(blocks[index], at: index)
                        }
                    }
                } else {
                    RecallLoading(L10n.text("正在排版笔记"))
                }
            }
            .frame(maxWidth: NoteTheme.columnWidth, alignment: .leading)
            .padding(.horizontal, inset)
            .padding(.vertical, ControlMetrics.contentTop)
            .frame(maxWidth: .infinity)
        }
        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, _ in
            if commands.tools.selection != nil { (commands.editor as? NoteSourceView)?.updateTools() }
        }
        .onChange(of: document?.id, initial: true) {
            guard let document, document.source == text, active == nil || blocks?.source != text else { return }
            commands.tools.dismiss()
            blocks = NoteBlocks(document)
            active = text.isEmpty ? 0 : nil
        }
    }

    private func block(_ source: String, at index: Int) -> some View {
        NoteDocumentView(text: source, files: files, selectable: false)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .highPriorityGesture(SpatialTapGesture().onEnded { activate(index, at: $0.location) })
            .accessibilityAction(named: Text(L10n.text("原地编辑"))) { activate(index) }
            .recallHover(Binding(get: { hovered == index }, set: { inside in
                if inside { hovered = index }
                else if hovered == index { hovered = nil }
            }), enabled: !busy)
            .overlay(alignment: .leading) {
                if hovered == index {
                    Glyph("Pencil", 12).foregroundStyle(Palette.muted)
                        .offset(x: -ControlMetrics.panelInset).allowsHitTesting(false)
                }
            }
    }

    private func activate(_ index: Int, at point: CGPoint? = nil) {
        guard !busy, commands.editor?.hasMarkedText() != true, blocks?.source == text else { return }
        commands.tools.dismiss()
        insertionPoint = point
        active = index
        focused.wrappedValue = "body"
    }

    private func editor(at index: Int) -> some View {
        let value = Binding<String>(get: {
            guard let blocks, blocks.ranges.indices.contains(index) else { return "" }
            return blocks[index]
        }, set: { value in
            guard active == index, blocks?.source == text, blocks?.ranges.indices.contains(index) == true else { return }
            blocks?.replace(index, with: value)
            if let blocks { text = blocks.source }
        })
        return NoteActiveBlock(text: value, commands: commands, focused: focused, insertionPoint: insertionPoint, paste: paste) {
            guard !busy else { return }
            commands.tools.dismiss()
            active = nil
            if let document, document.source == text { blocks = NoteBlocks(document) }
        }
    }
}

private struct NoteActiveBlock: View {
    @Binding var text: String
    let commands: NoteCommands
    var focused: FocusState<String?>.Binding
    let insertionPoint: CGPoint?
    let paste: ([CollectionInput], NSRange) -> Void
    let finish: () -> Void
    @State private var parsed: NoteMarkdown?

    var body: some View {
        NoteTextEditor(text: $text, document: parsed, commands: commands, focused: focused,
                       inset: 0, maximumHeight: NoteTheme.inlineLimit, finishBlock: finish, pasteFiles: paste)
            .frame(minHeight: NoteTheme.inlineMinHeight)
            .task {
                guard let insertionPoint else { return }
                await Task.yield()
                guard !Task.isCancelled, let editor = commands.editor, !editor.hasMarkedText() else { return }
                let index = editor.characterIndexForInsertion(at: insertionPoint)
                editor.setSelectedRange(NSRange(location: min(index, editor.string.utf16.count), length: 0))
            }
            .overlay(alignment: .leading) {
                Palette.focus.frame(width: ControlMetrics.noteVerticalInset)
                    .offset(x: -ControlMetrics.popoverInset).allowsHitTesting(false)
            }
            .task(id: text) { [text] in
                let document = await Task.detached(priority: .userInitiated) { NoteMarkdown(text) }.value
                if !Task.isCancelled { parsed = document }
            }
    }
}
