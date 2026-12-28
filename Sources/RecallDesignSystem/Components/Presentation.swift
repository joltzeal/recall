import SwiftUI

extension EnvironmentValues {
    @Entry var isFloatingPanel = false
}

// The window server owns the shadow. Keep every pixel outside this shape transparent.
private struct FloatingPanelSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.recallTheme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ControlMetrics.floatingRadius, style: .continuous)
        content
            .environment(\.isFloatingPanel, true)
            .background(Palette.floatingPanel(theme))
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(contrast == .increased ? AnyShapeStyle(Palette.nav) : AnyShapeStyle(Palette.floatingRim))
                    .allowsHitTesting(false)
            }
    }
}

private extension View {
    func panelAppearance() -> some View {
        background(Palette.modal)
            .recallAppearance()
    }

    func popoverAppearance() -> some View {
        buttonStyle(FlatButton(.compact))
            .scrollBounceBehavior(.basedOnSize)
            .panelAppearance()
    }
}

extension View {
    func floatingPanelSurface() -> some View {
        modifier(FloatingPanelSurface())
    }

    func workspaceHeader(_ metrics: Metrics) -> some View {
        padding(.horizontal, metrics.inset)
            .frame(height: ControlMetrics.titleBar)
            .overlay(alignment: .bottom) {
                Palette.divider.frame(height: ControlMetrics.hairline).allowsHitTesting(false)
            }
    }

    func panelHeader(floating: Bool = false) -> some View {
        padding(.horizontal, ControlMetrics.panelInset)
            .frame(height: floating ? ControlMetrics.floatingBar : ControlMetrics.panelHeader)
            .overlay(alignment: .bottom) {
                if !floating { Palette.divider.frame(height: ControlMetrics.hairline).allowsHitTesting(false) }
            }
    }

    func scrollableFields(failure: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Palette.divider.frame(height: ControlMetrics.hairline)
                .padding(.horizontal, ControlMetrics.fieldGroupInset)
            if let failure {
                Text(verbatim: failure).foregroundStyle(Palette.warning)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true).recallHelp(failure)
                    .padding(.horizontal, ControlMetrics.fieldGroupInset).padding(.top, ControlMetrics.contentTop)
            }
            ScrollView { self.padding(.vertical, ControlMetrics.panelInset) }
                .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxHeight: ControlMetrics.formHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    func recallPopover<Panel: View>(isPresented: Binding<Bool>, attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
                                    arrowEdge: Edge = .bottom, @ViewBuilder content: @escaping () -> Panel) -> some View {
        popover(isPresented: isPresented, attachmentAnchor: attachmentAnchor, arrowEdge: arrowEdge) {
            content().popoverAppearance()
        }
    }

    func recallPopover<Item: Identifiable, Panel: View>(
        item: Binding<Item?>, attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
        arrowEdge: Edge = .bottom, @ViewBuilder content: @escaping (Item) -> Panel
    ) -> some View {
        popover(item: item, attachmentAnchor: attachmentAnchor, arrowEdge: arrowEdge) { value in
            content(value).popoverAppearance()
        }
    }

    func recallSheet<Panel: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Panel) -> some View {
        sheet(isPresented: isPresented) { content().panelAppearance() }
    }

    func recallSheet<Item: Identifiable, Panel: View>(item: Binding<Item?>,
                                                      @ViewBuilder content: @escaping (Item) -> Panel) -> some View {
        sheet(item: item) { value in content(value).panelAppearance() }
    }

    func recallAlert(_ title: String, isPresented: Binding<Bool>, message: String) -> some View {
        recallConfirmation(title, isPresented: isPresented) {
            RecallButton(L10n.text("好")) {}
        } message: { Text(verbatim: message) }
    }

    public func recallAlert(_ title: String, message: Binding<String?>) -> some View {
        let presented = Binding(get: { message.wrappedValue != nil }, set: { shown in
            if !shown { message.wrappedValue = nil }
        })
        return recallAlert(title, isPresented: presented, message: message.wrappedValue ?? "")
    }

    public func recallConfirmation<Actions: View, Message: View>(
        _ title: String, isPresented: Binding<Bool>, @ViewBuilder actions: () -> Actions,
        @ViewBuilder message: () -> Message = { EmptyView() }
    ) -> some View {
        alert(title, isPresented: isPresented, actions: actions, message: message)
    }

    func recallConfirmation<Item, Actions: View, Message: View>(
        _ title: String, isPresented: Binding<Bool>, presenting item: Item?,
        @ViewBuilder actions: (Item) -> Actions, @ViewBuilder message: (Item) -> Message
    ) -> some View {
        alert(title, isPresented: isPresented, presenting: item, actions: actions, message: message)
    }

    func recallActionDialog<Actions: View>(_ title: String, isPresented: Binding<Bool>,
                                           @ViewBuilder actions: () -> Actions) -> some View {
        confirmationDialog(title, isPresented: isPresented, titleVisibility: .visible, actions: actions)
    }
}
