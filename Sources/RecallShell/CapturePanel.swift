import AppKit
import SwiftUI
import RecallContracts
import RecallDesignSystem

@MainActor
class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(title: String, size: CGSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications, .transient]
        self.title = title
    }

    func host(_ content: some View, anchoredAtTop: Bool = false) {
        let root = content.fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                self?.fit(size, anchoredAtTop: anchoredAtTop)
            }
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        contentView = host
        fit(host.fittingSize, anchoredAtTop: anchoredAtTop)
    }

    private func fit(_ size: CGSize, anchoredAtTop: Bool) {
        guard size.width > 0, size.height > 0, size != frame.size else { return }
        var y = anchoredAtTop ? frame.maxY - size.height : frame.midY - size.height / 2
        if anchoredAtTop, let screen { y = max(y, screen.visibleFrame.minY) }
        let rect = NSRect(x: frame.midX - size.width / 2, y: y,
                          width: size.width, height: size.height)
        setFrame(constrainFrameRect(rect, to: screen), display: true)
        invalidateShadow()
    }

    func present() {
        if !isVisible {
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            if let screen {
                let area = screen.visibleFrame
                setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2))
            }
        }
        makeKeyAndOrderFront(nil)
        // SwiftUI can request initial focus before a non-activating panel becomes key.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isKeyWindow, self.firstResponder === self else { return }
            self.contentView?.layoutSubtreeIfNeeded()
            self.selectNextKeyView(nil)
        }
    }
}

@MainActor
final class CapturePanel: FloatingPanel {
    init(workspace: Workspace, screenshot: Data, finish: @escaping (Bool) -> Void) {
        super.init(title: L10n.text("截图"), size: CGSize(width: 480, height: 320))
        host(ScreenshotCapture(workspace: workspace, image: screenshot, finish: finish))
    }

    init(desk: AssistantDesk, dismiss: @escaping () -> Void) {
        super.init(title: L10n.text("Recall · 快捷交办"), size: CGSize(width: 620, height: 190))
        host(QuickAssistant(desk: desk, dismiss: dismiss))
    }

    init(workspace: Workspace, initial: Draft? = nil, message: String? = nil, compact: Bool = false,
         capture: CredentialCapture? = nil, dismiss: @escaping () -> Void, saved: @escaping () -> Void) {
        super.init(title: L10n.text("Recall · 快速记录"), size: CGSize(width: 640, height: 244))
        host(QuickCaptureView(workspace: workspace, initial: initial, message: message, compact: compact,
                              capture: capture, dismiss: dismiss, saved: saved))
    }
}
