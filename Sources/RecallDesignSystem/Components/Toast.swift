import SwiftUI

enum RecallToastDuration {
    case brief, actionable, persistent

    var delay: Duration? {
        switch self {
        case .brief: .seconds(2)
        case .actionable: .seconds(8)
        case .persistent: nil
        }
    }

    @MainActor
    func expire(_ dismiss: () -> Void) async {
        guard let delay else { return }
        do { try await Task.sleep(for: delay) } catch { return }
        if !Task.isCancelled { dismiss() }
    }
}

/// An occurrence has its own identity even when two consecutive messages are identical.
struct RecallToast: Identifiable {
    let id = UUID()
    let message: String
    let undo: (@MainActor () -> Void)?

    init(_ message: String, undo: (@MainActor () -> Void)? = nil) {
        self.message = message
        self.undo = undo
    }

    var duration: RecallToastDuration { undo == nil ? .brief : .actionable }

    @MainActor
    func dismiss(from current: Binding<RecallToast?>, performingUndo: Bool = false) {
        guard current.wrappedValue?.id == id else { return }
        current.wrappedValue = nil
        if performingUndo { undo?() }
    }
}

extension View {
    func recallToast(_ current: Binding<RecallToast?>, suggestion: WebNotice? = nil, undoDisabled: Bool = false) -> some View {
        overlay(alignment: .bottomTrailing) {
            VStack(alignment: .trailing, spacing: ControlMetrics.inset) {
                if let suggestion {
                    suggestion.id(suggestion.id)
                }
                if let toast = current.wrappedValue {
                    HStack(spacing: ControlMetrics.inset) {
                        ToastMessage(text: toast.message).multilineTextAlignment(.center)
                        if toast.undo != nil {
                            RecallButton(L10n.text("撤销")) { toast.dismiss(from: current, performingUndo: true) }
                                .buttonStyle(Pill()).fixedSize().disabled(undoDisabled)
                        }
                        IconButton("X", L10n.text("关闭提示"), size: 12, box: .compact) { toast.dismiss(from: current) }
                    }
                    .padding(ControlMetrics.inset)
                    .padding(.leading, ControlMetrics.inset)
                    .toastSurface()
                    .frame(maxWidth: ControlMetrics.toastMaxWidth, alignment: .trailing)
                    .transition(Motion.toast)
                    .task(id: toast.id) {
                        await toast.duration.expire { toast.dismiss(from: current) }
                    }
                }
            }
            .padding(ControlMetrics.toastMargin)
            .recallAnimation(Motion.reveal, value: current.wrappedValue?.id)
        }
    }

    fileprivate func toastSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: ControlMetrics.toastRadius, style: .continuous)
        return font(ContentFont.record)
            .foregroundStyle(Palette.ink)
            .background(Palette.toast, in: shape)
            .overlay(shape.strokeBorder(Palette.outline).allowsHitTesting(false))
    }
}

private struct ToastMessage: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .contentTransition(.opacity)
            .lineLimit(6)
            .fixedSize(horizontal: false, vertical: true)
            .recallHelp(text)
    }
}

struct RecallActionToast<Actions: View>: View {
    let symbol: String
    var context: String?
    var detail: String?
    let message: String
    let duration: RecallToastDuration
    let dismiss: () -> Void
    let expire: () -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.fieldInset) {
            HStack(alignment: .top) {
                Glyph(symbol, ControlMetrics.navIcon)
                    .foregroundStyle(context == nil ? Palette.secondary : Palette.focus)
                    .frame(width: 32, height: 32)
                    .background(Palette.focus.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 5) {
                    if let context {
                        Text(verbatim: context).font(ContentFont.caption).foregroundStyle(Palette.secondary)
                            .lineLimit(1).truncationMode(.middle).recallHelp(context)
                    }
                    ToastMessage(text: message).font(ContentFont.title)
                    if let detail {
                        Text(verbatim: detail).lineLimit(3).foregroundStyle(Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true).recallHelp(detail)
                    }
                }
                Spacer(minLength: 0)
                IconButton("X", L10n.text("收起"), size: 12, box: .compact, action: dismiss)
            }
            actions().padding(.leading, 40)
        }
        .padding(ControlMetrics.sectionGap)
        .frame(width: ControlMetrics.actionToastWidth)
        .toastSurface()
        .recallPanelEntrance()
        .task { await duration.expire(expire) }
    }
}
