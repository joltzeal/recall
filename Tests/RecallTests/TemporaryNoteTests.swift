import AppKit
import Testing
@testable import RecallDesignSystem
@testable import RecallShell

@Test func temporaryNoteShortcutIsDistinctFromCapture() {
    let shortcut = GlobalShortcut.Command.temporaryNote
    #expect(shortcut.key == GlobalShortcut.Command.capture.key)
    #expect(shortcut.modifiers != GlobalShortcut.Command.capture.modifiers)
}

@Test @MainActor func temporaryNoteFollowsVisualLinesAndScrollsAtItsLimit() async throws {
    _ = NSApplication.shared
    let panel = TemporaryNotePanel {}
    defer { panel.discard() }
    panel.center()
    let host = try #require(panel.contentView)
    host.layoutSubtreeIfNeeded()
    let editor = try #require(panel.note.commands.editor)
    let scroll = try #require(editor.enclosingScrollView)
    panel.makeFirstResponder(editor)

    func layout() async throws {
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    func replace(_ text: String) async throws {
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try await layout()
    }

    try await layout()
    let top = panel.frame.maxY
    let initial = panel.frame.height
    #expect(panel.frame.width == ControlMetrics.temporaryNoteWidth)
    #expect(scroll.contentSize.height > 0)
    try await replace("甲")
    let one = panel.frame.height
    #expect(one == initial)
    try await replace("甲\n乙")
    let two = panel.frame.height
    #expect(two > one)
    try await replace("甲\n乙\n丙")
    let three = panel.frame.height
    #expect(abs((three - two) - (two - one)) <= 1)
    #expect(panel.frame.maxY == top)
    #expect(abs(editor.bounds.height - scroll.contentSize.height) <= 1)
    try await replace("甲\n乙\n")
    #expect(panel.frame.height == three)
    try await replace(String(repeating: "中文", count: 24))
    #expect(panel.frame.height > one)
    try await replace(String(repeating: "长段落\n", count: 100))
    #expect(panel.frame.height == ControlMetrics.temporaryNoteMaxHeight)
    #expect(editor.frame.height > scroll.contentSize.height)
    editor.scrollToEndOfDocument(nil)
    #expect(scroll.contentView.bounds.minY > 0)
    try await replace("甲")
    #expect(panel.frame.height == one)
    #expect(scroll.contentView.bounds.minY == 0)
    #expect(panel.frame.maxY == top)
}

@Test @MainActor func temporaryNoteConfirmsCloseAndDiscardsTheUndoStack() throws {
    _ = NSApplication.shared
    var closed = 0
    let panel = TemporaryNotePanel { closed += 1 }
    panel.contentView?.layoutSubtreeIfNeeded()
    let note = panel.note
    let editor = try #require(note.commands.editor)
    #expect(!panel.hidesOnDeactivate && !panel.isRestorable && panel.level == .floating)
    panel.performClose(nil)
    #expect(note.confirming && closed == 0)
    note.confirming = false
    panel.makeFirstResponder(editor)
    editor.insertText("中文📎", replacementRange: editor.selectedRange())
    let undo = try #require(editor.undoManager)
    #expect(undo.canUndo)
    let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    panel.sendEvent(escape)
    #expect(note.confirming && closed == 0)
    note.confirming = false
    note.focus()
    #expect(note.text == "中文📎" && editor.string == note.text && undo.canUndo)
    panel.close()
    #expect(note.confirming && closed == 0)
    panel.discard()
    #expect(closed == 1 && panel.contentView == nil)
    #expect(note.text.isEmpty && editor.string.isEmpty && !undo.canUndo && !undo.canRedo)
}
