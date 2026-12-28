import SwiftUI

struct RecallToggle: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        Toggle(title, isOn: $isOn).toggleStyle(.switch).controlSize(.small)
    }
}

struct RecallCheckmark: View {
    let isOn: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let box = RoundedRectangle(cornerRadius: 4, style: .continuous)
        box.fill(isOn ? Palette.focus : Palette.input)
            .overlay {
                if isOn {
                    Glyph("checkmark", 10).foregroundStyle(Palette.glassSelectedInk)
                        .transition(Motion.check)
                } else {
                    box.strokeBorder(contrast == .increased ? Palette.secondary : Palette.dim.opacity(0.72))
                }
            }
            .frame(width: ControlMetrics.checkSize, height: ControlMetrics.checkSize)
            .recallAnimation(Motion.selection, value: isOn)
            .accessibilityHidden(true)
    }
}

struct RecallTaskMark: View {
    let done: Bool

    var body: some View {
        RecallCheckmark(isOn: done)
            .accessibilityRepresentation { Text(done ? L10n.text("已完成") : L10n.text("未完成")) }
    }
}

struct RecallCheckbox: View {
    let title: String
    @Binding var isOn: Bool
    let showsLabel: Bool

    init(_ title: String, isOn: Binding<Bool>, showsLabel: Bool = true) {
        self.title = title
        _isOn = isOn
        self.showsLabel = showsLabel
    }

    var body: some View {
        RecallButton { isOn.toggle() } label: {
            HStack(spacing: 7) {
                RecallCheckmark(isOn: isOn)
                if showsLabel {
                    Text(verbatim: title).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 3)
            .frame(minWidth: ControlMetrics.compactHeight, minHeight: ControlMetrics.compactHeight)
        }
        .buttonStyle(FlatButton(.fitted))
        .accessibilityRepresentation { Toggle(title, isOn: $isOn) }
    }
}

struct RecallStepper<Value: Strideable>: View {
    let title: String
    @Binding var value: Value
    let bounds: ClosedRange<Value>
    let step: Value.Stride

    init(_ title: String, value: Binding<Value>, in bounds: ClosedRange<Value>, step: Value.Stride = 1) {
        self.title = title
        _value = value
        self.bounds = bounds
        self.step = step
    }

    func next(increasing: Bool) -> Value {
        let current = min(bounds.upperBound, max(bounds.lowerBound, value))
        guard current == value, step > 0 else { return current }
        if increasing {
            return current.distance(to: bounds.upperBound) <= step ? bounds.upperBound : current.advanced(by: step)
        }
        return bounds.lowerBound.distance(to: current) <= step ? bounds.lowerBound : current.advanced(by: -step)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: title).monospacedDigit()
                .contentTransition(.numericText())
                .recallAnimation(Motion.selection, value: value)
            HStack(spacing: 1) {
                adjustment(increasing: false)
                Palette.outline.frame(width: 1, height: 14)
                adjustment(increasing: true)
            }
            .padding(2)
            .background(Palette.action, in: RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(String(describing: value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = next(increasing: true)
            case .decrement: value = next(increasing: false)
            @unknown default: break
            }
        }
    }

    private func adjustment(increasing: Bool) -> some View {
        RecallButton { value = next(increasing: increasing) } label: {
            Glyph(increasing ? "plus" : "minus", 11)
                .frame(width: ControlMetrics.height, height: ControlMetrics.compactHeight)
        }
        .buttonStyle(FlatButton(.icon))
        .buttonRepeatBehavior(.enabled)
        .disabled(step <= 0 || (increasing ? value >= bounds.upperBound : value <= bounds.lowerBound))
        .accessibilityLabel(increasing ? L10n.text("增加") : L10n.text("减少"))
    }
}

struct RecallDisclosure<Content: View>: View {
    let title: String
    let expanded: Binding<Bool>?
    let content: Content
    @State private var open = false

    init(_ title: String, isExpanded: Binding<Bool>? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        expanded = isExpanded
        self.content = content()
    }

    var body: some View {
        DisclosureGroup(title, isExpanded: expanded ?? $open) { content }
            .tint(Palette.focus)
    }
}
