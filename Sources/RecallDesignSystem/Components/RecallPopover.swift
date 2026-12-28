import SwiftUI

struct RecallPopover<Actions: View, Content: View>: View {
    @State private var activity: String?
    let symbol: String
    let title: String
    var back: (() -> Void)?
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                if let back {
                    IconButton("chevron.left", L10n.text("返回"), size: 12, box: .compact, action: back)
                } else {
                    Glyph(symbol, 14).foregroundStyle(Palette.muted)
                        .padding(.leading, ControlMetrics.inset)
                }
                Text(title).font(ContentFont.heading)
                Spacer(minLength: 6)
                if let activity { RecallLoading(activity) }
                actions().font(ContentFont.caption).foregroundStyle(Palette.secondary)
            }.frame(height: ControlMetrics.compactHeight)
            content()
        }
        .padding(ControlMetrics.popoverInset)
        .frame(width: ControlMetrics.popoverWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onPreferenceChange(LoadingActivity.self) { activity = $0 }
    }
}

struct PopoverList<Content: View>: View {
    let count: Int
    var visibleRows = 7
    @ViewBuilder let content: () -> Content

    var body: some View {
        let rows = CGFloat(min(count, visibleRows))
        ScrollView {
            LazyVStack(spacing: 2) { content() }
        }
        .frame(height: rows * ControlMetrics.toolbarHeight + max(0, rows - 1) * 2)
        .scrollBounceBehavior(.basedOnSize)
    }
}

struct PopoverEmpty: View {
    let symbol: String
    let message: String

    var body: some View {
        HStack(spacing: 7) {
            Glyph(symbol, 14)
            Text(message).font(ContentFont.caption)
        }
        .foregroundStyle(Palette.muted)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
    }
}

struct PopoverChoice: View {
    let title: String
    let selected: Bool
    var symbol: String?
    var note: String?
    var stars: Int?
    var detail: String?
    var multiple = false
    var help: String?
    let action: () -> Void

    var body: some View {
        RecallButton(action: action) {
            HStack(spacing: 8) {
                if multiple { RecallCheckmark(isOn: selected) }
                if let symbol { Glyph(symbol, 13).foregroundStyle(Palette.muted) }
                if let stars {
                    HStack(spacing: 3) {
                        ForEach(1...5, id: \.self) { index in
                            Glyph(index <= stars ? "star.fill" : "star", 12)
                                .foregroundStyle(index <= stars ? Palette.gold : Palette.dim)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                    if let detail {
                        Text(verbatim: detail).font(ContentFont.caption).foregroundStyle(Palette.muted).lineLimit(2)
                    }
                }
                .padding(.vertical, detail == nil ? 0 : 5)
                Spacer(minLength: 0)
                if let note {
                    Text(note).font(ContentFont.caption).foregroundStyle(Palette.muted).fixedSize()
                }
                if selected && !multiple { Glyph("Check", 14) }
            }
            .frame(minHeight: ControlMetrics.toolbarHeight)
            .foregroundStyle(selected ? Palette.ink : Palette.secondary)
        }
        .buttonStyle(FlatButton(selected: selected))
        .recallHelp(help ?? title)
    }
}
