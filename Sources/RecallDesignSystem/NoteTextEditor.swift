import AppKit
import SwiftUI
import RecallContracts
import UniformTypeIdentifiers

final class NoteSourceView: NSTextView {
    weak var commands: NoteCommands?
    var pasteFiles: (([CollectionInput], NSRange) -> Void)?
    var openFile: ((URL) -> Void)?
    var finishBlock: (() -> Void)?
    private var toolsScheduled = false

    func updateTools() {
        guard commands?.tools.anchor != nil, !toolsScheduled else { return }
        toolsScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.toolsScheduled = false
            guard let commands = self.commands, commands.editor === self else { return }
            commands.tools.update(for: self)
        }
    }

    override func keyDown(with event: NSEvent) {
        if isEditable, !hasMarkedText() {
            if commands?.tools.handle(event, in: self) == true { return }
            if event.keyCode == 53, let finishBlock { finishBlock(); return }
        }
        super.keyDown(with: event)
    }

    private static let fileTypes: [NSPasteboard.PasteboardType] = [
        .fileURL, .init("NSFilenamesPboardType"), .png, .tiff, .init(UTType.jpeg.identifier),
        .init(UTType.gif.identifier), .init(UTType.heic.identifier), .init(UTType.webP.identifier), .pdf
    ]

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        pasteFiles == nil ? super.readablePasteboardTypes : Self.fileTypes + super.readablePasteboardTypes
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53, window?.firstResponder === self, !hasMarkedText(),
           commands?.tools.selection != nil || finishBlock != nil {
            keyDown(with: event)
            return true
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers == .command, window?.firstResponder === self, isEditable,
              !hasMarkedText(), let commands else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "b": commands.bold()
        case "i": commands.italic()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard Self.fileTypes.contains(type) else { return super.readSelection(from: board, type: type) }
        guard isEditable, !hasMarkedText(), let pasteFiles else { return false }
        let inputs = CollectionIntake.clipboard(board)
        guard !inputs.isEmpty else { return false }
        pasteFiles(inputs, selectedRange())
        return true
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        if let url = link as? URL, NoteFile.key(for: url) != nil {
            openFile?(url)
        } else {
            super.clicked(onLink: link, at: charIndex)
        }
    }
}

/// Keep editing, selection, IME, undo and find/replace in a single native TextKit view.
struct NoteTextEditor: NSViewRepresentable {
    @Binding var text: String
    let document: NoteMarkdown?
    let commands: NoteCommands
    var focused: FocusState<String?>.Binding
    let inset: CGFloat
    var maximumHeight: CGFloat?
    var finishBlock: (() -> Void)?
    let pasteFiles: (([CollectionInput], NSRange) -> Void)?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.openURL) private var openURL
    @Environment(\.recallTheme) private var theme

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.text = nil
        guard let editor = coordinator.editor else { return }
        if editor.commands?.editor === editor { editor.commands?.editor = nil }
        editor.finishBlock = nil
        editor.pasteFiles = nil
        editor.openFile = nil
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NoteSourceView.scrollableTextView()
        ScrollStyle.configureTextArea(scroll)
        guard let editor = scroll.documentView as? NoteSourceView else { return scroll }
        editor.isRichText = false
        editor.importsGraphics = false
        editor.drawsBackground = false
        editor.allowsUndo = true
        editor.usesFindBar = maximumHeight == nil
        editor.isIncrementalSearchingEnabled = maximumHeight == nil
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: inset, height: ControlMetrics.noteVerticalInset)
        editor.setAccessibilityLabel(L10n.text("笔记正文"))
        editor.delegate = context.coordinator
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        context.coordinator.editor = editor
        editor.textStorage?.delegate = context.coordinator
        commands.editor = editor
        DispatchQueue.main.async { [weak editor] in
            guard let editor, editor.isEditable else { return }
            editor.window?.makeFirstResponder(editor)
        }
        return scroll
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let maximumHeight, let width = proposal.width, width.isFinite,
              let editor = scroll.documentView as? NoteSourceView, let layout = editor.textLayoutManager else {
            return nil
        }
        let padding = 2 * editor.textContainerInset.height
        let bounds = CGRect(x: 0, y: 0, width: width - 2 * inset, height: maximumHeight)
        layout.ensureLayout(for: bounds)
        let height = ceil(layout.usageBoundsForTextContainer.maxY) + padding
        return CGSize(width: width, height: min(height, maximumHeight))
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NoteSourceView else { return }
        if editor.textContainerInset.width != inset {
            editor.textContainerInset = NSSize(width: inset, height: ControlMetrics.noteVerticalInset)
        }
        editor.commands = commands
        editor.finishBlock = finishBlock
        editor.pasteFiles = pasteFiles
        editor.openFile = { openURL($0) }
        let coordinator = context.coordinator
        coordinator.text = nil
        if editor.isEditable != enabled { editor.isEditable = enabled }
        if !editor.hasMarkedText() {
            if editor.string != text {
                coordinator.undo.removeAllActions()
                editor.string = text
                editor.setSelectedRange(NSRange(location: 0, length: 0))
                editor.scrollRangeToVisible(editor.selectedRange())
                coordinator.styledPreset = nil
            }
            if coordinator.styledPreset != theme.id || coordinator.lastSource != document?.source {
                coordinator.style(editor, document: document, theme: theme)
            }
        }
        coordinator.text = $text
        let wantsFocus = enabled && focused.wrappedValue == "body"
        if wantsFocus && !coordinator.focusRequested {
            DispatchQueue.main.async { [weak editor] in
                guard let editor, editor.isEditable, focused.wrappedValue == "body" else { return }
                editor.window?.makeFirstResponder(editor)
            }
        }
        coordinator.focusRequested = wantsFocus
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate, @preconcurrency NSTextStorageDelegate {
        var text: Binding<String>?
        weak var editor: NoteSourceView?
        let undo = UndoManager()
        var focusRequested = false
        var lastSource: String?
        var styledPreset: String?

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textViewDidChangeSelection(_ notification: Notification) { editor?.updateTools() }
        func textDidChange(_ notification: Notification) { editor?.updateTools() }
        func textDidEndEditing(_ notification: Notification) { editor?.updateTools() }
        @objc func scrolled() {
            if editor?.commands?.tools.selection != nil { editor?.updateTools() }
        }

        // Undo and redo can edit the storage without a textDidChange notification.
        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                         range: NSRange, changeInLength delta: Int) {
            guard mask.contains(.editedCharacters) else { return }
            text?.wrappedValue = storage.string
        }

        // Only attributes change here. The Markdown source and insertion point stay intact.
        func style(_ editor: NSTextView, document: NoteMarkdown?, theme: ColorPreset) {
            guard let storage = editor.textStorage else { return }
            if styledPreset != theme.id {
                editor.linkTextAttributes = [.foregroundColor: NSColor(theme.focus),
                                             .underlineStyle: NSUnderlineStyle.single.rawValue]
                editor.insertionPointColor = NSColor(theme.focus)
            }
            let selection = editor.selectedRange()
            let followEnd = editor.window?.firstResponder === editor && selection.location == storage.length &&
                editor.visibleRect.maxY >= editor.bounds.maxY - 1
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = NoteTheme.lineSpacing
            let editingBlock = (editor as? NoteSourceView)?.finishBlock != nil
            let base: [NSAttributedString.Key: Any] = [
                .font: editingBlock ? NoteTheme.inlineBody : ContentFont.editorBody, .foregroundColor: NSColor(theme.ink),
                .paragraphStyle: paragraph
            ]
            editor.defaultParagraphStyle = paragraph
            storage.beginEditing()
            storage.setAttributes(base, range: NSRange(location: 0, length: storage.length))
            if let document, document.source == editor.string {
                for run in document.content.runs {
                    guard let position = run.markdownSourcePosition,
                          let indices = Range(position, in: document.source) else { continue }
                    let range = NSRange(indices, in: document.source)
                    let components = run.presentationIntent?.components ?? []
                    let inline = run.inlinePresentationIntent ?? []
                    var attributes = [NSAttributedString.Key: Any]()
                    if let url = run.imageURL ?? run.link, NoteFile.key(for: url) != nil {
                        attributes[.link] = url
                        attributes[.toolTip] = L10n.text("按住 ⌘ 点击另存文件")
                    }
                    if case .header(let level) = components.first?.kind {
                        attributes[.font] = ContentFont.editorHeading(level)
                    } else if inline.contains(.code) || components.contains(where: {
                        if case .codeBlock = $0.kind { true } else { false }
                    }) {
                        attributes[.font] = ContentFont.editorCode
                    } else if inline.contains(.stronglyEmphasized) {
                        attributes[.font] = ContentFont.editorBold
                    } else if components.contains(where: { $0.kind == .blockQuote }) {
                        attributes[.foregroundColor] = NSColor(theme.secondary)
                    }
                    if run.link != nil { attributes[.foregroundColor] = NSColor(theme.focus) }
                    if inline.contains(.emphasized) { attributes[.obliqueness] = 0.16 }
                    if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                    if !attributes.isEmpty { storage.addAttributes(attributes, range: range) }
                }
            }
            storage.endEditing()
            editor.typingAttributes = base
            // A multiline paste can scroll before Markdown restyling invalidates the visible lines.
            if editor.visibleRect.minY > 0 {
                editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
                if followEnd {
                    // The clip view receives its new document height on the next layout pass.
                    DispatchQueue.main.async { [weak editor] in
                        guard let editor, editor.window?.firstResponder === editor,
                              editor.selectedRange() == selection, !editor.hasMarkedText() else { return }
                        editor.scrollRangeToVisible(selection)
                    }
                }
            }
            lastSource = document?.source
            styledPreset = theme.id
        }
    }
}

@MainActor final class NoteCommands {
    weak var editor: NSTextView?
    let tools = NoteEditingTools()

    func focus() {
        guard let editor, editor.isEditable else { return }
        editor.window?.makeFirstResponder(editor)
    }

    func bold() { insert("**", suffix: "**") }
    func italic() { insert("*", suffix: "*") }

    func setTask(in source: String, marker: NSRange, done: Bool) {
        guard let editor, !editor.hasMarkedText(), editor.string.utf8.elementsEqual(source.utf8),
              let range = Range(marker, in: source), [" ", "x", "X"].contains(String(source[range])) else { return }
        // Keep the hidden source editor's native undo stack in preview mode.
        let editable = editor.isEditable
        let selection = editor.selectedRange()
        editor.isEditable = true
        editor.insertText(done ? "x" : " ", replacementRange: marker)
        editor.setSelectedRange(selection)
        editor.isEditable = editable
    }

    func insert(_ prefix: String, suffix: String = "") {
        guard let editor, editor.isEditable, !editor.hasMarkedText() else { return }
        focus()
        let source = editor.string as NSString
        var range = editor.selectedRange()
        if suffix.isEmpty {
            range = source.lineRange(for: range)
            range.length = 0
        }
        let selection = source.substring(with: range)
        editor.insertText(prefix + selection + suffix, replacementRange: range)
        editor.setSelectedRange(NSRange(location: range.location + prefix.utf16.count, length: range.length))
    }
}
