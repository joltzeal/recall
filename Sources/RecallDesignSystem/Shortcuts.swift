import SwiftUI

package enum ShortcutAction: UInt32, CaseIterable, Sendable {
    case capture = 1, clip, quick, delegate, browser, credentials, newCredential, workspace, temporaryNote
    case search, sidebar, submit, settings, cancel
    case screenshot

    var global: Bool { rawValue <= Self.temporaryNote.rawValue || self == .screenshot }

    package var standard: ShortcutCombo {
        switch self {
        case .workspace: .init("⌥⌘", "R")
        case .capture: .init("⌥⌘", "N")
        case .temporaryNote: .init("⌥⇧⌘", "N")
        case .screenshot: .init("⌥⌘", "4")
        case .clip: .init("⌥⌘", "V")
        case .quick: .init("⌥", "Space")
        case .delegate: .init("⌥⌘", "J")
        case .browser: .init("⌥⌘", "B")
        case .credentials: .init("⌥⌘", "K")
        case .newCredential: .init("⌥⌘", "Y")
        case .search: .init("⌘", "K")
        case .sidebar: .init("⌘", "1–9")
        case .submit: .init("⌘", "↵")
        case .settings: .init("⌘", ",")
        case .cancel: .init("", "Esc")
        }
    }

    var modifierOptions: [String] {
        let common = ["⌥⌘", "⌥⇧⌘", "⌃⌘", "⌃⇧⌘", "⌃⌥"]
        if global { return self == .quick ? ["⌥"] + common : common }
        return ["⌘", "⇧⌘"] + common
    }

    var keys: [String] {
        let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".map(String.init)
        return global ? ["", "Space"] + letters : ["↵", ","] + letters
    }

    static let cancelOptions = [Self.cancel.standard, ShortcutCombo("⌘", "."), ShortcutCombo("⇧⌘", "W"),
                                ShortcutCombo("⌥⌘", "W"), ShortcutCombo("⌃⌘", "W")]
}

package struct ShortcutCombo: Codable, Hashable, Sendable {
    package let symbols: String
    package let key: String

    package init(_ symbols: String, _ key: String) {
        self.symbols = symbols
        self.key = key
    }

    package var hint: String { symbols + key }
    package var enabled: Bool { !key.isEmpty }

    package var flags: NSEvent.ModifierFlags {
        var flags = NSEvent.ModifierFlags()
        if symbols.contains("⌘") { flags.insert(.command) }
        if symbols.contains("⌥") { flags.insert(.option) }
        if symbols.contains("⇧") { flags.insert(.shift) }
        if symbols.contains("⌃") { flags.insert(.control) }
        return flags
    }

    func shortcut(number: Int? = nil) -> KeyboardShortcut? {
        if key == "Esc" { return .cancelAction }
        var modifiers = EventModifiers()
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if key == "↵" { return KeyboardShortcut(.return, modifiers: modifiers) }
        let character = number.map(String.init) ?? key.lowercased()
        guard character.count == 1, let value = character.first else { return nil }
        return KeyboardShortcut(KeyEquivalent(value), modifiers: modifiers)
    }

    func overlaps(_ other: Self) -> Bool {
        guard enabled, other.enabled, symbols == other.symbols else { return false }
        if key == other.key { return true }
        let digit = key == "1–9" ? other.key : key
        return (key == "1–9" || other.key == "1–9") && (1...9).contains(Int(digit) ?? 0)
    }
}

package struct ShortcutMap: RawRepresentable, Equatable, Sendable {
    package static let preference = "recall.shortcuts.v1"
    private var overrides = [String: ShortcutCombo]()

    package init() {}

    package init(legacy defaults: UserDefaults) {
        let open = defaults.string(forKey: "recall.credentials.shortcut") ?? "K"
        let create = defaults.string(forKey: "recall.credentials.createShortcut") ?? (open == "Y" ? "K" : "Y")
        let browser = defaults.string(forKey: "recall.browser.key") ?? "B"
        for (action, letter) in [(ShortcutAction.credentials, open), (.newCredential, create), (.browser, browser)] {
            let combo = ShortcutCombo("⌥⌘", letter)
            if combo != action.standard { overrides[String(action.rawValue)] = combo }
        }
    }

    package init?(rawValue: String) {
        guard let values = try? JSONDecoder().decode([String: ShortcutCombo].self, from: Data(rawValue.utf8)) else { return nil }
        overrides = values
        let key = String(ShortcutAction.screenshot.rawValue)
        if values[key] == nil && values.values.contains(ShortcutAction.screenshot.standard) {
            overrides[key] = ShortcutCombo(ShortcutAction.screenshot.standard.symbols, "")
        }
    }

    package var rawValue: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(overrides) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    package subscript(action: ShortcutAction) -> ShortcutCombo {
        overrides[String(action.rawValue)] ?? action.standard
    }

    func available(_ combo: ShortcutCombo, for action: ShortcutAction) -> Bool {
        if action == .cancel {
            guard ShortcutAction.cancelOptions.contains(combo) else { return false }
        } else {
            guard action.modifierOptions.contains(combo.symbols) else { return false }
            if action == .sidebar {
                guard combo.key == "1–9" else { return false }
            } else if !action.keys.contains(combo.key) { return false }
        }
        if !combo.enabled { return true }
        if combo.symbols == "⌥", combo.key != "Space" { return false }
        // Protect native editing and window commands as well as the note and plugin menus.
        if combo.symbols == "⌘", ["A","B","C","E","F","H","I","M","N","O","P","Q","S","V","W","X","Z"].contains(combo.key) {
            return false
        }
        if ["⇧⌘P", "⇧⌘Z", "⇧⌘S", "⌃⌘F", "⌃⌘Q", "⌥⌘H", "⌥⌘M"].contains(combo.hint) { return false }
        return !ShortcutAction.allCases.contains { $0 != action && self[$0].overlaps(combo) }
    }

    @discardableResult
    mutating func set(_ combo: ShortcutCombo, for action: ShortcutAction) -> Bool {
        guard available(combo, for: action) else { return false }
        overrides[String(action.rawValue)] = combo == action.standard ? nil : combo
        return true
    }
}

@propertyWrapper
package struct ShortcutPreference: DynamicProperty {
    @AppStorage(ShortcutMap.preference) package var wrappedValue = ShortcutMap(legacy: .standard)
    package init() {}
}

extension EnvironmentValues {
    @Entry var recallShortcuts = ShortcutMap()
    @Entry package var unavailableShortcuts: Set<ShortcutAction> = []
}

private struct ConfiguredShortcut: ViewModifier {
    @Environment(\.recallShortcuts) private var shortcuts
    let action: ShortcutAction
    let enabled: Bool

    func body(content: Content) -> some View {
        content.keyboardShortcut(enabled ? shortcuts[action].shortcut() : nil)
    }
}

extension View {
    func recallShortcut(_ action: ShortcutAction, enabled: Bool = true) -> some View {
        modifier(ConfiguredShortcut(action: action, enabled: enabled))
    }
}
