import Carbon.HIToolbox
import RecallDesignSystem

extension ShortcutCombo {
    private static let codes: [String: Int] = [
        "A": kVK_ANSI_A, "B": kVK_ANSI_B, "C": kVK_ANSI_C, "D": kVK_ANSI_D, "E": kVK_ANSI_E,
        "F": kVK_ANSI_F, "G": kVK_ANSI_G, "H": kVK_ANSI_H, "I": kVK_ANSI_I, "J": kVK_ANSI_J,
        "K": kVK_ANSI_K, "L": kVK_ANSI_L, "M": kVK_ANSI_M, "N": kVK_ANSI_N, "O": kVK_ANSI_O,
        "P": kVK_ANSI_P, "Q": kVK_ANSI_Q, "R": kVK_ANSI_R, "S": kVK_ANSI_S, "T": kVK_ANSI_T,
        "U": kVK_ANSI_U, "V": kVK_ANSI_V, "W": kVK_ANSI_W, "X": kVK_ANSI_X, "Y": kVK_ANSI_Y, "Z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "Space": kVK_Space
    ]

    var carbonKey: UInt32? { Self.codes[key].map(UInt32.init) }

    var carbonModifiers: UInt32 {
        var mask = 0
        if flags.contains(.command) { mask |= cmdKey }
        if flags.contains(.option) { mask |= optionKey }
        if flags.contains(.control) { mask |= controlKey }
        if flags.contains(.shift) { mask |= shiftKey }
        return UInt32(mask)
    }
}

extension ShortcutAction {
    var key: UInt32? { standard.carbonKey }
    var modifiers: UInt32 { standard.carbonModifiers }
}

/// Register one shortcut with the window server. The application event target runs on the main thread.
@MainActor
final class GlobalShortcut {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    typealias Command = ShortcutAction

    static func credentialsKey(_ letter: String) -> UInt32? {
        ["K", "Y", "U"].contains(letter) ? ShortcutCombo("⌥⌘", letter).carbonKey : nil
    }

    static func browserKey(_ letter: String) -> UInt32? {
        ["B", "L", "S"].contains(letter) ? ShortcutCombo("⌥⌘", letter).carbonKey : nil
    }

    let command: Command
    private let action: @MainActor () -> Void

    init(_ command: Command = .capture, action: @escaping @MainActor () -> Void) {
        self.command = command
        self.action = action
    }

    func register(_ shortcuts: ShortcutMap) -> Bool {
        if hotKey != nil { return true }
        let combo = shortcuts[command]
        guard let keyCode = combo.carbonKey, combo.carbonModifiers != 0 else { return false }
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard result == noErr, key.signature == 0x52434C4C else {
                return OSStatus(eventNotHandledErr)
            }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            return MainActor.assumeIsolated {
                guard key.id == shortcut.command.rawValue else { return OSStatus(eventNotHandledErr) }
                shortcut.action()
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return false }
        let id = EventHotKeyID(signature: 0x52434C4C, id: command.rawValue)
        guard RegisterEventHotKey(keyCode, combo.carbonModifiers, id,
                                  target, 0, &hotKey) == noErr else {
            unregister()
            return false
        }
        return true
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }

    isolated deinit { unregister() }
}
