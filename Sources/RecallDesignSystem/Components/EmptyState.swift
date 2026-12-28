import SwiftUI

public enum EmptyStateSize { case page, panel }

public struct EmptyState<Actions: View>: View {
    let symbol: String
    let title: String
    let hint: String?
    let size: EmptyStateSize
    let actions: Actions

    public init(_ symbol: String, _ title: String, hint: String? = nil, size: EmptyStateSize = .panel,
         @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.symbol = symbol
        self.title = title
        self.hint = hint
        self.size = size
        self.actions = actions()
    }

    public var body: some View {
        if size == .page {
            // The conversation panel can leave less height than the actions need.
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var content: some View {
        VStack(spacing: size == .page ? 16 : 12) {
            Glyph(symbol, size == .page ? 32 : 23).foregroundStyle(Palette.muted)
            VStack(spacing: 6) {
                Text(title).font(size == .page ? ContentFont.panelTitle : ContentFont.title)
                    .foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                if let hint {
                    Text(hint).font(ContentFont.record).foregroundStyle(Palette.muted).lineSpacing(3)
                }
            }
            actions.buttonStyle(PrimaryButton())
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
        .padding(size == .page ? 24 : 16)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }
}
