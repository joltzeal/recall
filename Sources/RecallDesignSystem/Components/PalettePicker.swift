import SwiftUI

struct RecallPalettePicker: View {
    let options: [ColorPreset]
    @Binding var selection: String
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let gap = ControlMetrics.fieldInset
        let column = GridItem(.adaptive(minimum: ControlMetrics.paletteCardMinimum), spacing: gap)
        LazyVGrid(columns: [column], spacing: gap) {
            ForEach(options) { preset in
                card(preset, selected: selection == preset.id)
            }
        }
    }

    private func card(_ preset: ColorPreset, selected: Bool) -> some View {
        let radius = ControlMetrics.dropdownRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let border = contrast == .increased ? Palette.muted : Palette.outline
        return RecallButton {
            selection = preset.id
        } label: {
            VStack(alignment: .leading, spacing: ControlMetrics.inset) {
                HStack(spacing: ControlMetrics.swatchGap) {
                    ForEach(Array(preset.swatches.enumerated()), id: \.offset) { _, color in
                        Circle().fill(color)
                            .overlay(Circle().strokeBorder(Palette.outline, lineWidth: ControlMetrics.hairline))
                            .frame(width: ControlMetrics.swatchSize, height: ControlMetrics.swatchSize)
                    }
                    Spacer(minLength: 0)
                    if selected {
                        Glyph("checkmark", ControlMetrics.arrowSize)
                            .foregroundStyle(Palette.glassSelectedInk)
                            .frame(width: ControlMetrics.checkSize, height: ControlMetrics.checkSize)
                            .background(Palette.focus, in: Circle())
                    }
                }
                .frame(height: ControlMetrics.checkSize)
                Text(verbatim: preset.name).font(ContentFont.heading)
                    .foregroundStyle(selected ? Palette.ink : Palette.secondary).lineLimit(1)
            }
            .padding(.horizontal, ControlMetrics.contentTop)
            .frame(maxWidth: .infinity, minHeight: ControlMetrics.paletteCardHeight, alignment: .leading)
            .overlay(shape.strokeBorder(selected ? Palette.focus : border, lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(FlatButton(.fitted, selected: selected, radius: radius))
        .accessibilityLabel(preset.name)
    }
}
