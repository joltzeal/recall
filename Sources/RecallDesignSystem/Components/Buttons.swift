import SwiftUI

/// Keep the native button type so command menus and dialogs can read roles and shortcuts.
/// Page buttons inherit FlatButton from recallAppearance or a surrounding group style.
@MainActor
public func RecallButton(_ title: String, role: ButtonRole? = nil,
                         action: @escaping () -> Void) -> Button<Text> {
    Button(role: role, action: action) { Text(verbatim: title) }
}

@MainActor
func RecallButton<Label: View>(action: @escaping () -> Void,
                               @ViewBuilder label: () -> Label) -> Button<Label> {
    Button(action: action, label: label)
}

@MainActor
func RecallButton(_ title: String, systemImage: String, role: ButtonRole? = nil,
                  action: @escaping () -> Void) -> Button<Label<Text, Image>> {
    Button(title, systemImage: systemImage, role: role, action: action)
}

struct RecallLabel: View {
    let title: String
    let symbol: String
    let size: CGFloat

    init(_ title: String, symbol: String, size: CGFloat = 14) {
        self.title = title
        self.symbol = symbol
        self.size = size
    }

    var body: some View {
        HStack(spacing: ControlMetrics.labelSpacing) {
            Glyph(symbol, size)
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
        }
    }
}

struct RecallLink<Label: View>: View {
    let destination: URL
    @ViewBuilder let label: () -> Label

    var body: some View {
        Link(destination: destination, label: label)
            .foregroundStyle(Palette.link)
    }
}

extension RecallLink where Label == Text {
    init(_ title: String, destination: URL) {
        self.init(destination: destination) { Text(verbatim: title) }
    }
}

struct RecallTagChip: View {
    let title: String
    var note: String?
    var openTitle: String?
    var open: (() -> Void)?
    var removeTitle: String?
    var canRemove = true
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            if let open {
                Button(action: open) { label }
                    .buttonStyle(FlatButton(.inline))
                    .accessibilityLabel(openTitle ?? title)
            } else {
                label
            }
            if let remove {
                let name = removeTitle ?? L10n.text("移除 ") + title
                Button(action: remove) {
                    Glyph("X", 10)
                        .frame(width: ControlMetrics.chipRemoveWidth, height: ControlMetrics.compactHeight)
                }
                .buttonStyle(FlatButton(.inline))
                .foregroundStyle(Palette.secondary)
                .accessibilityLabel(name).recallHelp(name)
                .disabled(!canRemove)
            }
        }
        .font(ContentFont.caption)
        .background(Palette.section, in: RoundedRectangle(cornerRadius: ControlMetrics.radius))
    }

    private var label: some View {
        HStack(spacing: 4) {
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
            if let note {
                Text(verbatim: note).monospacedDigit().foregroundStyle(Palette.muted).fixedSize()
            }
        }
        .padding(.leading, ControlMetrics.chipInset)
        .padding(.trailing, remove == nil ? ControlMetrics.chipInset : 0)
        .frame(height: ControlMetrics.compactHeight)
        .recallHelp(title)
    }
}

struct RecallChoiceChip: View {
    let title: String
    let selected: Bool
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if !selected { Glyph("Plus", 11) }
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                if selected { Glyph("X", 11) }
            }
            .padding(.horizontal, ControlMetrics.inset).frame(height: ControlMetrics.compactHeight)
            .font(ContentFont.caption).foregroundStyle(selected ? Palette.ink : Palette.nav)
        }
        .buttonStyle(FlatButton(.chip, selected: selected))
        .accessibilityLabel(actionTitle).recallHelp(actionTitle)
    }
}

struct KeyHint: View {
    let text: String
    var onLight = false

    var body: some View {
        Text(verbatim: text).font(ContentFont.small.weight(.medium)).monospacedDigit()
            .foregroundStyle(onLight ? Palette.glassSelectedInk : Palette.ink)
            .padding(.horizontal, 5).frame(height: 18)
            .background(onLight ? Palette.keyOnLight : Palette.section, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.outline))
            .fixedSize().accessibilityHidden(true)
    }
}

struct DisclosureGlyph: View {
    let open: Bool
    var body: some View {
        Glyph("ChevronRight", 12).rotationEffect(.degrees(open ? 90 : 0))
            .recallAnimation(value: open)
    }
}

private struct RailHelp: ViewModifier {
    let title: String
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .recallHover($hovered, enabled: enabled)
            .overlay(alignment: .leading) {
                if hovered {
                    Text(verbatim: title).font(ContentFont.caption).foregroundStyle(Palette.ink)
                        .padding(.horizontal, ControlMetrics.inset).padding(.vertical, ControlMetrics.fieldVertical)
                        .background(Palette.modal, in: RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
                        .overlay(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius).strokeBorder(Palette.outline))
                        .fixedSize().offset(x: ControlMetrics.railButton + ControlMetrics.inset)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .recallAnimation(Motion.hover, value: hovered)
    }
}

extension View {
    func recallRailHelp(_ title: String) -> some View { modifier(RailHelp(title: title)) }

    func recallHoverPosition(_ update: @escaping (CGPoint?) -> Void) -> some View {
        onContinuousHover { phase in
            switch phase {
            case .active(let point): update(point)
            case .ended: update(nil)
            }
        }
    }

    func recallHover(_ hovered: Binding<Bool>, enabled: Bool) -> some View {
        onHover { hovered.wrappedValue = enabled && $0 }
            .onChange(of: enabled) { if !enabled { hovered.wrappedValue = false } }
    }
}

private struct RowHoverKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var rowHovered: Bool {
        get { self[RowHoverKey.self] }
        set { self[RowHoverKey.self] = newValue }
    }
}

struct HoverActions<Content: View, Actions: View>: View {
    var alignment: Alignment = .trailing
    var highlightsRow = true
    @ViewBuilder let content: (_ visible: Bool) -> Content
    @ViewBuilder let actions: () -> Actions
    @State private var hovered = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool

    var body: some View {
        let visible = enabled && (hovered || focused || voiceOver)
        content(visible)
            .environment(\.rowHovered, highlightsRow && hovered)
            .overlay(alignment: alignment) {
                actions().opacity(visible ? 1 : 0)
                    .allowsHitTesting(visible)
                    .recallAnimation(Motion.hover, value: visible)
            }
            .contentShape(Rectangle())
            .focused($focused)
            .recallHover($hovered, enabled: enabled)
    }
}

// The title, disclosure and inline actions share a single hover surface.
struct SidebarSurface: ViewModifier {
    let active: Bool
    let selection: Namespace.ID
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ControlMetrics.navRadius, style: .continuous)
        content
            .foregroundStyle(active ? Palette.glassSelectedInk : Palette.glassInk)
            .background {
                if active {
                    shape.fill(Palette.glassSelection)
                        .matchedGeometryEffect(id: "selection", in: selection)
                } else {
                    shape.fill(hovered && enabled ? Palette.sidebarHighlight : .clear)
                        .recallAnimation(Motion.hover, value: hovered)
                }
            }
            .contentShape(shape)
            .recallHover($hovered, enabled: enabled)
    }
}

// State changes only affect paint. Layout, pointer and keyboard focus share
// the final label bounds, including the control's own padding.
private struct ControlFeedback<S: InsettableShape>: ViewModifier {
    let shape: S
    let pressed: Bool
    var selected = false
    var quiet = false
    var row = false
    var inline = false
    var hoverFill: ThemeColor?
    enum Surface { case transparent, chip, action, primary, icon }
    var surface: Surface = .transparent
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.rowHovered) private var rowHovered
    @State private var hovered = false

    private var highlighted: Bool { enabled && (hovered || (row && rowHovered)) }

    private var brightness: Double {
        if surface == .primary && enabled && pressed { return -0.12 }
        if surface == .primary && highlighted { return 0.05 }
        return inline && highlighted ? 0.18 : 0
    }

    private var fill: ThemeColor {
        if quiet || inline { return .clear }
        if surface == .primary { return Palette.primary }
        if enabled && pressed { return Palette.pressed }
        if selected { return Palette.selected }
        if highlighted { return hoverFill ?? (surface == .transparent || surface == .icon ? Palette.hover : Palette.selected) }
        switch surface {
        case .action: return Palette.action
        case .chip: return Palette.section
        default: return .clear
        }
    }

    func body(content: Content) -> some View {
        let compress = enabled && pressed && (surface == .primary || surface == .action || surface == .icon)
        content
            .scaleEffect(Motion.pressScale(pressed: compress, reduceMotion: reduceMotion))
            .recallAnimation(Motion.press, value: compress)
            .background {
                shape.fill(fill)
                    .recallAnimation(Motion.hover, value: highlighted)
                    .recallAnimation(Motion.selection, value: selected)
            }
            .brightness(brightness)
            .overlay {
                if focused && enabled { shape.strokeBorder(Palette.focus, lineWidth: 2).allowsHitTesting(false) }
            }
            .contentShape(shape)
            .opacity(enabled ? ((quiet || inline) && pressed ? 0.62 : 1) : 0.5)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .recallHover($hovered, enabled: enabled)
    }
}

struct FlatButton: ButtonStyle {
    enum Size { case standard, compact, fitted, row, quiet, inline, chip, icon }

    let size: Size
    let selected: Bool
    let radius: CGFloat
    let hoverFill: ThemeColor?

    init(_ size: Size = .standard, selected: Bool = false, radius: CGFloat = ControlMetrics.radius,
         hoverFill: ThemeColor? = nil) {
        self.size = size
        self.selected = selected
        self.radius = radius
        self.hoverFill = hoverFill
    }

    func makeBody(configuration: Configuration) -> some View {
        let padded = size == .standard || size == .compact
        let height = size == .compact ? ControlMetrics.compactHeight : ControlMetrics.height
        let shape = RoundedRectangle(cornerRadius: size == .row || size == .chip ? ControlMetrics.rowRadius : radius,
                                     style: .continuous)
        configuration.label
            .padding(.horizontal, padded ? ControlMetrics.inset : 0)
            .frame(minHeight: padded ? height : nil)
            .modifier(ControlFeedback(shape: shape, pressed: configuration.isPressed, selected: selected,
                                      quiet: size == .quiet, row: size == .row, inline: size == .inline,
                                      hoverFill: hoverFill,
                                      surface: size == .chip ? .chip : size == .icon ? .icon : .transparent))
    }
}

struct AddAction: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RecallLabel(title, symbol: "Plus", size: 15)
        }
        .buttonStyle(FlatButton())
        .foregroundStyle(Palette.nav)
    }
}

struct IconButton: View {
    let symbol: String
    let title: String
    let size: CGFloat
    enum Box {
        case compact, standard, sidebar, inline

        var side: CGFloat {
            switch self {
            case .compact, .inline: ControlMetrics.compactHeight
            case .standard: ControlMetrics.height
            case .sidebar: 33
            }
        }
    }

    let box: Box
    let shortcut: String?
    let tint: ThemeColor
    let selected: Bool
    let action: () -> Void

    init(_ symbol: String, _ title: String, size: CGFloat = 16, box: Box = .standard, shortcut: String? = nil,
         tint: ThemeColor = Palette.nav, selected: Bool = false,
         action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.size = size
        self.box = box
        self.shortcut = shortcut
        self.selected = selected
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Glyph(symbol, size).frame(width: box.side, height: box.side)
        }.buttonStyle(FlatButton(box == .inline ? .inline : .icon, selected: selected,
                                 radius: box == .sidebar ? 9 : ControlMetrics.radius))
            .foregroundStyle(tint).recallHelp(title, shortcut: shortcut).accessibilityLabel(title)
    }
}

struct RecallTab: View {
    let title: String
    let selected: Bool
    var symbol: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if let symbol { RecallLabel(title, symbol: symbol) }
            else { Text(verbatim: title) }
        }
        .buttonStyle(Pill(selected: selected, tab: true))
    }
}

struct Pill: ButtonStyle {
    @Environment(\.isFloatingPanel) private var floating
    var selected = false
    var tab = false
    var iconOnly = false
    var compact = false
    var fillsWidth = false

    private var horizontalInset: CGFloat {
        if fillsWidth { return ControlMetrics.labelSpacing }
        if compact { return ControlMetrics.compactPillInset }
        if iconOnly { return ControlMetrics.inset }
        return tab ? ControlMetrics.tabInset : 12
    }

    func makeBody(configuration: Configuration) -> some View {
        let floatingTab = floating && tab
        let selectedInk = floatingTab ? Palette.focus : Palette.ink
        configuration.label.font(floatingTab ? ContentFont.heading : ContentFont.caption)
            .foregroundStyle(selected ? selectedInk : Palette.secondary)
            .lineLimit(1)
            .padding(.horizontal, horizontalInset)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: compact ? ControlMetrics.height : ControlMetrics.toolbarHeight)
            .modifier(ControlFeedback(shape: RoundedRectangle(cornerRadius: ControlMetrics.rowRadius, style: .continuous),
                                      pressed: configuration.isPressed, selected: selected,
                                      hoverFill: fillsWidth ? Palette.conversationHover : nil,
                                      surface: tab ? .transparent : .action))
            .recallAnimation(Motion.selection, value: selected)
            .transaction(value: selected) { transaction in
                // A tab change resizes the floating window. Keep the label and its fill on the same baseline.
                if floatingTab { transaction.disablesAnimations = true }
            }
    }
}

struct PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: ControlMetrics.rowRadius, style: .continuous)
        configuration.label.font(ContentFont.caption)
            .foregroundStyle(Palette.glassSelectedInk).lineLimit(1)
            .padding(.horizontal, 12).frame(height: ControlMetrics.toolbarHeight)
            .modifier(ControlFeedback(shape: shape, pressed: configuration.isPressed,
                                      surface: .primary))
    }
}

struct RecallSubmitButton: View {
    @Environment(\.recallShortcuts) private var shortcuts
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(verbatim: title)
                KeyHint(text: shortcuts[.submit].hint, onLight: true)
            }
        }
        .buttonStyle(PrimaryButton())
        .recallShortcut(.submit)
    }
}
