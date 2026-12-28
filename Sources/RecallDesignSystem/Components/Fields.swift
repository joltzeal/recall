import SwiftUI

@MainActor func isComposingText(in window: NSWindow? = nil) -> Bool {
    ((window ?? NSApp?.keyWindow)?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
}

enum FieldSize {
    case standard, compact, inline, quick

    var height: CGFloat {
        switch self {
        case .standard: ControlMetrics.fieldHeight
        case .compact: ControlMetrics.toolbarHeight
        case .inline: ControlMetrics.compactHeight
        case .quick: ControlMetrics.quickHeight
        }
    }
}

// A composite input (for example a composer with attachments) owns a single focus ring.
private struct FieldSurface: ViewModifier {
    let highlighted: Bool
    let invalid: Bool
    let prominent: Bool
    var outlined = false
    @FocusState private var focused: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let radius = prominent ? ControlMetrics.floatingRadius - ControlMetrics.floatingInset : ControlMetrics.rowRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let active = enabled && (focused || highlighted)
        content
            .focused($focused)
            .background {
                if prominent { shape.fill(Palette.writingSurface) }
                else { shape.fill(Palette.input) }
            }
            .overlay {
                shape.strokeBorder(active ? Palette.focus : invalid ? Palette.warning : Palette.muted,
                                   lineWidth: active && (!prominent || contrast == .increased) ? 2 : 1)
                    .opacity(outlineOpacity(active: active))
                    .recallAnimation(Motion.hover, value: hovered)
                    .recallAnimation(Motion.hover, value: active)
                    .recallAnimation(Motion.selection, value: invalid)
                    .allowsHitTesting(false)
            }
            .opacity(enabled ? 1 : 0.5)
            .recallHover($hovered, enabled: enabled)
    }

    private func outlineOpacity(active: Bool) -> Double {
        if contrast == .increased || invalid { return 1 }
        if active { return prominent ? 0.48 : 1 }
        if hovered && enabled { return 0.28 }
        return prominent || outlined ? 0.18 : 0
    }
}

extension View {
    func recallSearchKeys(move: @escaping (Int) -> KeyPress.Result, submit: @escaping () -> Void) -> some View {
        onKeyPress(keys: [.upArrow, .downArrow]) { press in
            let modifiers: EventModifiers = [.command, .option, .control, .shift]
            guard !isComposingText(), press.modifiers.intersection(modifiers).isEmpty else { return .ignored }
            return move(press.key == .upArrow ? -1 : 1)
        }
        .onSubmit {
            if !isComposingText() { submit() }
        }
    }

    func recallInputGroup(highlighted: Bool = false, invalid: Bool = false, prominent: Bool = false) -> some View {
        modifier(FieldSurface(highlighted: highlighted, invalid: invalid, prominent: prominent))
    }

    fileprivate func fieldBody(_ size: FieldSize, multiline: Bool = false, error: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            self.padding(.horizontal, size == .inline ? ControlMetrics.inset : ControlMetrics.fieldInset)
                .padding(.vertical, multiline ? ControlMetrics.fieldVertical : 0)
                .frame(minHeight: size.height)
                .recallInputGroup(invalid: error != nil)
            if let error {
                Text(verbatim: error).font(ContentFont.caption).foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct RecallTextField: View {
    let title: String
    @Binding var text: String
    let axis: Axis
    let size: FieldSize
    let error: String?
    let prompt: Text?
    let embedded: Bool

    init(_ title: String, text: Binding<String>, prompt: Text? = nil, axis: Axis = .horizontal,
         size: FieldSize = .standard, error: String? = nil, embedded: Bool = false) {
        self.title = title
        _text = text
        self.axis = axis
        self.size = size
        self.error = error
        self.prompt = prompt
        self.embedded = embedded
    }

    var body: some View {
        let field = TextField(title, text: $text, prompt: prompt ?? Text(verbatim: title).foregroundStyle(Palette.muted),
                              axis: axis)
            .textFieldStyle(.plain)
            .foregroundStyle(Palette.ink)
            .accessibilityLabel(title)
        if axis == .vertical {
            let multiline = field.background(TracklessScrollMarker())
            if embedded { multiline } else { multiline.fieldBody(size, multiline: true, error: error) }
        } else if embedded {
            field
        } else {
            field.fieldBody(size, error: error)
        }
    }
}

struct RecallSecureField: View {
    let title: String
    @Binding var text: String
    let embedded: Bool

    init(_ title: String, text: Binding<String>, embedded: Bool = false) {
        self.title = title
        _text = text
        self.embedded = embedded
    }

    var body: some View {
        let field = SecureField(title, text: $text, prompt: Text(verbatim: title).foregroundStyle(Palette.muted))
            .textFieldStyle(.plain).foregroundStyle(Palette.ink).accessibilityLabel(title)
        if embedded { field } else { field.fieldBody(.standard) }
    }
}

struct RecallNumberField: View {
    let title: String
    @Binding var value: Int

    var body: some View {
        TextField(title, value: $value, format: .number.grouping(.never))
            .textFieldStyle(.plain).foregroundStyle(Palette.ink)
            .multilineTextAlignment(.trailing).monospacedDigit()
            .fieldBody(.standard)
    }
}

struct RecallTextArea: View {
    let title: String
    @Binding var text: String
    var code = false
    var noteFocus: Binding<Bool>?

    var body: some View {
        if let noteFocus {
            PlainNoteEditor(title: title, text: $text, focused: noteFocus)
                .padding(.horizontal, ControlMetrics.fieldInset)
                .padding(.vertical, ControlMetrics.fieldVertical)
                .modifier(FieldSurface(highlighted: noteFocus.wrappedValue, invalid: false,
                                       prominent: false, outlined: true))
        } else {
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .background(TracklessScrollMarker())
                .font(code ? ContentFont.code : ContentFont.record)
                .foregroundStyle(Palette.ink)
                .accessibilityLabel(title)
                .fieldBody(.standard, multiline: true)
        }
    }
}

// Keep the same native viewport throughout editing. SwiftUI's TextEditor can
// recreate its scrollers while the insertion point moves between lines.
private struct PlainNoteEditor: NSViewRepresentable {
    let title: String
    @Binding var text: String
    @Binding var focused: Bool
    @Environment(\.recallTheme) private var theme

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        let undo = UndoManager()

        init(text: Binding<String>) { self.text = text }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, !view.hasMarkedText() else { return }
            text.wrappedValue = view.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = PlainNoteView.scrollableTextView()
        ScrollStyle.configureTextArea(scroll)
        guard let editor = scroll.documentView as? PlainNoteView else { return scroll }
        editor.isRichText = false
        editor.drawsBackground = false
        editor.allowsUndo = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.font = ContentFont.nativeRecord
        editor.setAccessibilityLabel(title)
        editor.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? PlainNoteView else { return }
        context.coordinator.text = $text
        editor.focus = $focused
        if editor.isEditable != context.environment.isEnabled {
            editor.isEditable = context.environment.isEnabled
        }
        let ink = NSColor(theme.ink)
        if editor.textColor != ink {
            editor.textColor = ink
            editor.insertionPointColor = ink
        }
        if !editor.hasMarkedText(), editor.string != text {
            context.coordinator.undo.removeAllActions()
            editor.string = text
        }
        if focused, editor.window?.firstResponder !== editor {
            DispatchQueue.main.async { [weak editor] in
                guard let editor, editor.focus?.wrappedValue == true, editor.isEditable else { return }
                editor.window?.makeFirstResponder(editor)
            }
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        (scroll.documentView as? PlainNoteView)?.focus = nil
    }
}

final class PlainNoteView: NSTextView {
    var focus: Binding<Bool>?

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        focus?.wrappedValue = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        focus?.wrappedValue = false
        return true
    }
}

struct RecallSearchField: View {
    let title: String
    @Binding var text: String
    let size: FieldSize
    let loading: Bool
    let focus: FocusState<Bool>.Binding?
    let onClear: () -> Void
    @FocusState private var localFocus: Bool

    init(_ title: String, text: Binding<String>, size: FieldSize = .standard, loading: Bool = false,
         focus: FocusState<Bool>.Binding? = nil, onClear: @escaping () -> Void = {}) {
        self.title = title
        _text = text
        self.size = size
        self.loading = loading
        self.focus = focus
        self.onClear = onClear
    }

    var body: some View {
        let target = focus ?? $localFocus
        HStack(spacing: 7) {
            if loading {
                RecallLoading(L10n.text("正在%@", title)).controlSize(.mini).frame(width: 14)
            } else {
                Glyph("Search", 14).foregroundStyle(Palette.muted)
            }
            RecallTextField(title, text: $text, embedded: true).focused(target)
            if !text.isEmpty {
                IconButton("xmark.circle.fill", L10n.text("清空搜索"), size: 13, box: .compact) {
                    text = ""
                    target.wrappedValue = true
                    onClear()
                }
            }
        }
        .font(size == .quick ? ContentFont.title : ContentFont.record)
        .padding(.leading, ControlMetrics.fieldInset)
        .padding(.trailing, 4)
        .frame(minHeight: size.height)
        .recallInputGroup()
    }
}

struct RecallTagField: View {
    let title: String
    @Binding var text: String
    var size: FieldSize = .standard

    var body: some View {
        RecallTextField(title, text: $text, size: size)
            .recallHelp(L10n.text("多个标签用空格或逗号分隔"))
    }
}

struct PopoverField: View {
    let placeholder: String
    @Binding var text: String
    var search = false

    var body: some View {
        if search {
            RecallSearchField(placeholder, text: $text, size: .compact)
        } else {
            RecallTextField(placeholder, text: $text, size: .compact)
        }
    }
}
