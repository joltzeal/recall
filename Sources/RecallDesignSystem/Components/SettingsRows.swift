import SwiftUI

struct SettingsGroup<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(ContentFont.heading).foregroundStyle(Palette.secondary)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0.5) { content }
                .background(Palette.divider)
                .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.navRadius, style: .continuous))
        }
    }
}

struct SettingRow<Control: View>: View {
    let title: String
    let detail: String?
    let control: Control

    init(_ title: String, _ detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(spacing: ControlMetrics.sectionGap) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(ContentFont.record)
                if let detail {
                    Text(detail).font(ContentFont.caption).foregroundStyle(Palette.muted).lineSpacing(2)
                }
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            control.controlSize(.small)
        }
        .padding(.horizontal, ControlMetrics.popoverInset).padding(.vertical, ControlMetrics.fieldInset)
        .frame(maxWidth: .infinity, minHeight: ControlMetrics.toolbarHeight + 2 * ControlMetrics.fieldInset)
        .background(Palette.input)
    }
}

struct SettingToggle: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool

    init(_ title: String, _ detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        SettingRow(title, detail) {
            RecallToggle(title, isOn: $isOn).labelsHidden()
        }
    }
}
