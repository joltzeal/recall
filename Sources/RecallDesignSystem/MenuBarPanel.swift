import SwiftUI

package struct MenuBarPanel: View {
    @ShortcutPreference private var shortcuts
    package static let statusIcon: Image = {
        // MenuBarExtra uses the image's intrinsic size. Keep the sidebar's copy at full resolution.
        guard let image = Glyph.recallImage.copy() as? NSImage else { return Glyph.recallLogo }
        image.size = ControlMetrics.menuBarIconSize
        return Image(nsImage: image).renderingMode(.original)
    }()

    package struct Item {
        let title: String
        let symbol: String
        let hint: String?
        let perform: () -> Void

        package init(_ title: String, _ symbol: String, hint: String? = nil, perform: @escaping () -> Void) {
            self.title = title
            self.symbol = symbol
            self.hint = hint
            self.perform = perform
        }
    }

    @Environment(\.workspaceShortcutAvailable) private var workspaceShortcutAvailable
    let groups: [[Item]]
    let open: () -> Void
    let settings: (() -> Void)?
    let quit: () -> Void
    let dismiss: () -> Void

    package init(groups: [[Item]], open: @escaping () -> Void, settings: (() -> Void)?,
                 quit: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.groups = groups
        self.open = open
        self.settings = settings
        self.quit = quit
        self.dismiss = dismiss
    }

    package var body: some View {
        VStack(spacing: ControlMetrics.menuInset) {
            RecallButton(action: open) {
                HStack(spacing: ControlMetrics.labelSpacing) {
                    Glyph.recallLogo.resizable().interpolation(.high)
                        .frame(width: ControlMetrics.railButton, height: ControlMetrics.railButton)
                        .accessibilityHidden(true)
                    Text(L10n.text("打开 Recall")).font(ContentFont.title)
                    Spacer()
                    if workspaceShortcutAvailable { KeyHint(text: shortcuts[.workspace].hint) }
                }
                .padding(.trailing, ControlMetrics.inset)
            }
            .buttonStyle(FlatButton(.fitted))
            ForEach(groups.indices, id: \.self) { index in
                Divider()
                let items = groups[index]
                let rows = ForEach(items.indices, id: \.self) { row in
                    let item = items[row]
                    PopoverChoice(title: item.title, selected: false, symbol: item.symbol, note: item.hint) {
                        dismiss()
                        item.perform()
                    }
                }
                if items.count > 5 {
                    PopoverList(count: items.count, visibleRows: 5) { rows }
                } else {
                    VStack(spacing: 0) { rows }
                }
            }
            Divider()
            HStack {
                if let settings {
                    RecallButton(action: settings) { RecallLabel(L10n.text("设置"), symbol: "gearshape") }
                }
                Spacer()
                RecallButton(action: quit) { RecallLabel(L10n.text("退出 Recall"), symbol: "power") }
            }
            .foregroundStyle(Palette.secondary)
        }
        .padding(.horizontal, ControlMetrics.popoverInset)
        .padding(.vertical, ControlMetrics.menuInset)
        .frame(width: ControlMetrics.popoverWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.modal)
        .recallAppearance()
    }
}
