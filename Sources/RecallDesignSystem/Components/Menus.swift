import AppKit
import SwiftUI

/// Keep native command tracking, keyboard navigation, submenus and roles.
struct RecallMenu<Content: View, Label: View>: View {
    enum Trigger { case action, compact, icon, chip }
    @State private var anchor = MenuAnchor.Reference()
    let trigger: Trigger
    let content: Content
    let label: Label

    init(_ trigger: Trigger = .action, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.trigger = trigger
        self.content = content()
        self.label = label()
    }

    @ViewBuilder private var triggerLabel: some View {
        switch trigger {
        case .icon: label.frame(width: ControlMetrics.height, height: ControlMetrics.height)
        case .action, .compact, .chip: DropdownLabel { label }
        }
    }

    @ViewBuilder private var menu: some View {
        if #available(macOS 14.4, *) {
            RecallButton {
                guard let view = anchor.view else { return }
                let menu = NSHostingMenu(rootView: content)
                menu.appearance = view.effectiveAppearance
                menu.update()
                guard let frame = view.dropdownFrame(for: menu.size) else { return }
                menu.popUp(positioning: nil, at: NSPoint(x: frame.minX, y: frame.maxY), in: nil)
            } label: { triggerLabel }
            .background(MenuAnchor(reference: anchor))
            .accessibilityHint(L10n.text("打开菜单"))
        } else {
            Menu { content } label: { triggerLabel }
                .menuStyle(.button).menuIndicator(.hidden)
        }
    }

    var body: some View {
        switch trigger {
        case .action: menu.buttonStyle(Pill())
        case .compact, .chip: menu.buttonStyle(Pill(compact: true))
        case .icon: menu.buttonStyle(FlatButton(.icon, radius: ControlMetrics.rowRadius))
        }
    }
}

extension RecallMenu where Label == MenuTitle {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { MenuTitle(title: title) }
    }
}

struct RecallIconMenu<Content: View>: View {
    let title: String
    var symbol = "Ellipsis"
    var tint = Palette.nav
    @ViewBuilder let content: () -> Content

    var body: some View {
        RecallMenu(.icon, content: content) {
            Glyph(symbol, 15).foregroundStyle(tint)
        }
        .fixedSize().accessibilityLabel(title).recallHelp(title)
    }
}

extension View {
    func recallContextMenu<Items: View>(@ViewBuilder items: () -> Items) -> some View {
        contextMenu(menuItems: items)
    }
}

private struct MenuAnchor: NSViewRepresentable {
    final class Reference {
        weak var view: NSView?
    }

    let reference: Reference

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        reference.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct DropdownLabel<Content: View>: View {
    var expanded = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: ControlMetrics.arrowSpacing) {
            content().lineLimit(1)
            Glyph("ChevronDown", ControlMetrics.arrowSize).foregroundStyle(Palette.secondary).fixedSize()
                .scaleEffect(x: 1, y: expanded ? -1 : 1)
                .recallAnimation(Motion.selection, value: expanded)
        }
    }
}

struct DropdownButton: View {
    let title: String
    @Binding var presented: Bool
    var symbol: String?
    var compact = false

    var body: some View {
        DropdownTrigger(presented: $presented, compact: compact) {
            MenuTitle(title: title, symbol: symbol)
        }
    }
}

struct DropdownTrigger<Label: View>: View {
    @Binding var presented: Bool
    var compact = false
    var active = false
    @ViewBuilder let label: () -> Label

    var body: some View {
        RecallButton { presented.toggle() } label: {
            DropdownLabel(expanded: presented, content: label)
        }
        .buttonStyle(Pill(selected: presented || active, compact: compact))
        .accessibilityHint(L10n.text("展开选项"))
    }
}

struct MenuTitle: View {
    let title: String
    var symbol: String?

    var body: some View {
        if let symbol {
            RecallLabel(title, symbol: symbol)
        } else {
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
        }
    }
}

struct RecallSubmenu<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        Menu(title) { content }
    }
}

struct RecallMenuOptions<Value: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: Value
    let content: Content

    init(_ title: String, selection: Binding<Value>, @ViewBuilder content: () -> Content) {
        self.title = title
        _selection = selection
        self.content = content()
    }

    var body: some View {
        Picker(title, selection: $selection) { content }.pickerStyle(.inline)
    }
}

struct RecallMenuToggle: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        Toggle(title, isOn: $isOn)
    }
}
