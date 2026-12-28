import SwiftUI

@MainActor @Observable
package final class TemporaryNote {
    var text = ""
    let commands = NoteCommands()
    package var confirming = false
    package var pinned = true

    package init() {}

    package func focus() {
        if !confirming { commands.focus() }
    }

    package func clear() {
        if let editor = commands.editor {
            editor.string = ""
            editor.undoManager?.removeAllActions()
        }
        text = ""
    }
}

package struct TemporaryNoteView: View {
    @ShortcutPreference private var shortcuts
    @Bindable private var note: TemporaryNote
    @FocusState private var focused: String?
    private let setPinned: (Bool) -> Void
    private let discard: () -> Void

    package init(note: TemporaryNote, setPinned: @escaping (Bool) -> Void, discard: @escaping () -> Void) {
        self.note = note
        self.setPinned = setPinned
        self.discard = discard
    }

    package var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: ControlMetrics.labelSpacing) {
                Text(L10n.text("临时笔记")).font(ContentFont.heading)
                Text(L10n.text("关闭后销毁")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                Spacer(minLength: 0)
                IconButton(note.pinned ? "pin.fill" : "pin", note.pinned ? L10n.text("取消窗口置顶") : L10n.text("置顶窗口"),
                           size: 14, tint: note.pinned ? Palette.focus : Palette.nav, selected: note.pinned) {
                    note.pinned.toggle()
                    note.focus()
                }
                IconButton("X", L10n.text("关闭临时笔记"), size: 14, shortcut: shortcuts[.cancel].hint) { note.confirming = true }
                    .recallShortcut(.cancel, enabled: !note.confirming)
            }
            .padding(.leading, ControlMetrics.inset)
            .frame(height: ControlMetrics.tabBar)
            .background(WindowDragArea())

            NoteTextEditor(text: $note.text, document: nil, commands: note.commands, focused: $focused,
                           inset: ControlMetrics.fieldInset, maximumHeight: ControlMetrics.temporaryNoteEditorLimit,
                           pasteFiles: nil)
                .padding(.vertical, ControlMetrics.fieldVertical)
                .recallInputGroup(prominent: true)
        }
        .padding([.horizontal, .bottom], ControlMetrics.floatingInset)
        .frame(width: ControlMetrics.temporaryNoteWidth)
        .floatingPanelSurface()
        .recallAppearance()
        .onChange(of: note.pinned) { _, pinned in setPinned(pinned) }
        .recallConfirmation(L10n.text("关闭临时笔记？"), isPresented: $note.confirming) {
            RecallButton(L10n.text("继续编辑"), role: .cancel) { note.commands.focus() }
            RecallButton(L10n.text("关闭并销毁"), role: .destructive, action: discard)
        } message: {
            Text(L10n.text("关闭后将永久销毁这张笔记的内容，无法恢复。"))
        }
    }
}
