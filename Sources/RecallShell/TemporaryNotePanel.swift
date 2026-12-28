import RecallContracts
import AppKit
import RecallDesignSystem

@MainActor
final class TemporaryNotePanel: FloatingPanel {
    let note = TemporaryNote()
    private let didClose: () -> Void

    init(didClose: @escaping () -> Void) {
        self.didClose = didClose
        super.init(title: L10n.text("Recall · 临时笔记"), size: .zero)
        isRestorable = false
        host(TemporaryNoteView(note: note, setPinned: { [weak self] pinned in
            self?.level = pinned ? .floating : .normal
        }, discard: { [weak self] in
            self?.discard()
        }), anchoredAtTop: true)
    }

    override func present() {
        super.present()
        if let attachedSheet { attachedSheet.makeKeyAndOrderFront(nil) }
        else { note.focus() }
    }

    override func sendEvent(_ event: NSEvent) {
        // Let the input method consume Escape while it owns a marked range.
        if event.type == .keyDown, event.keyCode == 53, attachedSheet == nil,
           (firstResponder as? NSTextInputClient)?.hasMarkedText() != true {
            if !event.isARepeat { cancelOperation(nil) }
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if modifiers == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { close() }
    override func performClose(_ sender: Any?) { close() }
    override func close() { note.confirming = true }

    func discard() {
        guard contentView != nil else { return }
        note.clear()
        super.close()
        contentView = nil
        didClose()
    }
}
