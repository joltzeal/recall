import AppKit
import SwiftUI

struct NoteInsertion: Equatable {
    let title: String
    let symbol: String
    let keywords: String
    let start: String
    var end = ""

    static var items: [Self] {
        let title = L10n.text("标题")
        let detail = L10n.text("说明")
        return [
            .init(title: L10n.text("一级标题"), symbol: "textformat.size.larger", keywords: "heading1 h1 bt1", start: "# "),
            .init(title: L10n.text("二级标题"), symbol: "textformat.size", keywords: "heading2 h2 bt2", start: "## "),
            .init(title: L10n.text("三级标题"), symbol: "textformat.size.smaller", keywords: "heading3 h3 bt3", start: "### "),
            .init(title: L10n.text("任务清单"), symbol: "checklist", keywords: "task todo check rw", start: "- [ ] "),
            .init(title: L10n.text("列表"), symbol: "list.bullet", keywords: "bullet list lb", start: "- "),
            .init(title: L10n.text("有序列表"), symbol: "list.number", keywords: "ordered number list yxlb", start: "1. "),
            .init(title: L10n.text("引用"), symbol: "text.quote", keywords: "quote yinyong yy", start: "> "),
            .init(title: L10n.text("代码块"), symbol: "chevron.left.forwardslash.chevron.right",
                  keywords: "code daima dmk", start: "```\n", end: "\n```"),
            .init(title: L10n.text("表格"), symbol: "tablecells", keywords: "table biaoge bg",
                  start: "| \(title) | \(detail) |\n| --- | --- |\n| ", end: " |  |"),
            .init(title: L10n.text("公式"), symbol: "function", keywords: "math latex formula gs", start: "$$\n", end: "\n$$"),
            .init(title: L10n.text("分隔线"), symbol: "minus", keywords: "divider hr fgx", start: "---\n"),
            .init(title: L10n.text("插入链接"), symbol: "Link2", keywords: "link url lj", start: "[", end: "](https://)")
        ]
    }

    struct Request: Equatable {
        let range: NSRange
        let choices: [NoteInsertion]
    }

    static func request(in text: String, selection: NSRange) -> Request? {
        guard selection.length == 0, selection.location > 0 else { return nil }
        let source = text as NSString
        guard selection.location <= source.length else { return nil }
        let start = source.lineRange(for: selection).location
        let range = NSRange(location: start, length: selection.location - start)
        guard range.length > 0, range.length <= 32, source.character(at: start) == 47,
              let indices = Range(range, in: text) else { return nil }
        let query = String(text[indices].dropFirst())
        guard query.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        let choices = items.filter {
            query.isEmpty || $0.title.localizedStandardContains(query) || $0.keywords.localizedStandardContains(query)
        }
        guard !choices.isEmpty else { return nil }

        // Only parse when the caret follows a possible command. A slash in a code fence is literal.
        let prefix = String(text[..<indices.upperBound])
        if let kind = NoteMarkdown(prefix).content.runs.last?.presentationIntent?.components.first?.kind,
           case .codeBlock = kind { return nil }
        return Request(range: range, choices: choices)
    }
}

@MainActor @Observable
final class NoteEditingTools {
    @ObservationIgnored weak var anchor: NSView?
    private(set) var selection: NSRange?
    private(set) var request: NoteInsertion.Request?
    private(set) var index = 0
    private(set) var rect = CGRect.zero

    func dismiss() {
        selection = nil
        request = nil
        index = 0
    }

    func update(for editor: NoteSourceView) {
        guard let anchor, let window = editor.window, anchor.window === window,
              editor.isEditable, window.firstResponder === editor, !editor.hasMarkedText(),
              editor.selectedRanges.count == 1 else { dismiss(); return }
        let range = editor.selectedRange()
        let insertion = NoteInsertion.request(in: editor.string, selection: range)
        guard insertion != nil || range.length > 0 else { dismiss(); return }
        let screen = editor.firstRect(forCharacterRange: range, actualRange: nil)
        var point = anchor.convert(window.convertFromScreen(screen), from: nil)
        if !anchor.isFlipped { point.origin.y = anchor.bounds.height - point.maxY }
        guard point.height > 0, anchor.bounds.intersects(point) else { dismiss(); return }
        if insertion != request { index = 0 }
        selection = range
        request = insertion
        rect = point
    }

    func handle(_ event: NSEvent, in editor: NoteSourceView) -> Bool {
        guard selection != nil, !editor.hasMarkedText(),
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        if event.keyCode == 53 { dismiss(); return true }
        guard let request else { return false }
        switch event.keyCode {
        case 125: index = (index + 1) % request.choices.count
        case 126: index = (index + request.choices.count - 1) % request.choices.count
        case 36, 76, 48: apply(request.choices[index], to: editor)
        default: return false
        }
        return true
    }

    func apply(_ item: NoteInsertion, to editor: NSTextView?) {
        guard let editor, editor.isEditable, !editor.hasMarkedText(), let request,
              request == NoteInsertion.request(in: editor.string, selection: editor.selectedRange()) else {
            dismiss()
            return
        }
        dismiss()
        editor.window?.makeFirstResponder(editor)
        let newline = editor.string.contains("\r\n") ? "\r\n" : "\n"
        let start = item.start.replacingOccurrences(of: "\n", with: newline)
        let end = item.end.replacingOccurrences(of: "\n", with: newline)
        editor.breakUndoCoalescing()
        editor.insertText(start + end, replacementRange: request.range)
        editor.breakUndoCoalescing()
        editor.setSelectedRange(NSRange(location: request.range.location + start.utf16.count, length: 0))
    }
}

private struct NoteToolAnchor: NSViewRepresentable {
    let tools: NoteEditingTools

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        tools.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { tools.anchor = view }
}

struct NoteToolOverlay: View {
    let commands: NoteCommands
    private var tools: NoteEditingTools { commands.tools }
    @State private var size = CGSize.zero

    var body: some View {
        GeometryReader { geometry in
            NoteToolAnchor(tools: tools).allowsHitTesting(false)
            if let range = tools.selection {
                Group {
                    if let request = tools.request {
                        choices(request.choices)
                    } else {
                        formatting(range)
                    }
                }
                .padding(NoteTheme.commandGap)
                .floatingPanelSurface()
                .fixedSize()
                .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
                .offset(placement(in: geometry.size))
            }
        }
        .onDisappear { tools.dismiss() }
    }

    private func placement(in bounds: CGSize) -> CGSize {
        let anchor = tools.rect
        let gap = NoteTheme.commandGap
        let above = anchor.minY - size.height - gap
        let below = anchor.maxY + gap
        let menu = tools.request != nil
        let top = above >= 0 && (!menu || below + size.height > bounds.height)
        let x = menu ? anchor.minX : anchor.midX - size.width / 2
        return CGSize(width: max(0, min(bounds.width - size.width, x)),
                      height: max(0, min(bounds.height - size.height, top ? above : below)))
    }

    private func choices(_ items: [NoteInsertion]) -> some View {
        ScrollViewReader { reader in
            PopoverList(count: items.count, visibleRows: NoteTheme.commandRows) {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    PopoverChoice(title: item.title, selected: tools.index == index, symbol: item.symbol) {
                        tools.apply(item, to: commands.editor)
                    }
                }
            }
            .frame(width: NoteTheme.commandWidth)
            .onChange(of: tools.index) { _, index in reader.scrollTo(index) }
        }
    }

    private func formatting(_ range: NSRange) -> some View {
        HStack(spacing: ControlMetrics.noteItemGap) {
            IconButton("bold", L10n.text("加粗"), box: .compact, action: commands.bold)
            IconButton("italic", L10n.text("斜体"), box: .compact, action: commands.italic)
            IconButton("strikethrough", L10n.text("删除线"), box: .compact) { commands.insert("~~", suffix: "~~") }
            IconButton("chevron.left.forwardslash.chevron.right", L10n.text("行内代码"), box: .compact) {
                commands.insert("`", suffix: "`")
            }
            IconButton("Link2", L10n.text("插入链接"), box: .compact) { commands.insert("[", suffix: "](https://)") }
            IconButton("text.quote", L10n.text("引用"), box: .compact) { commands.insert("> ") }
        }
        .disabled(commands.editor?.selectedRange() != range)
    }
}
