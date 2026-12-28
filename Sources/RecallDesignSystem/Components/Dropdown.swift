import AppKit
import SwiftUI

enum DropdownPlacement {
    // AppKit screen coordinates grow upwards, including on secondary displays.
    static func frame(trigger: CGRect, size: CGSize, screen: CGRect) -> CGRect {
        let width = min(size.width, screen.width)
        let height = min(size.height, screen.height)
        let x = min(screen.maxX - width, max(screen.minX, trigger.maxX - width))
        let below = trigger.minY - ControlMetrics.dropdownGap - height
        let above = trigger.maxY + ControlMetrics.dropdownGap
        let flip = below < screen.minY && screen.maxY - trigger.maxY > trigger.minY - screen.minY
        let y = min(screen.maxY - height, max(screen.minY, flip ? above : below))
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

extension NSView {
    func dropdownFrame(for size: CGSize) -> CGRect? {
        guard let window, !bounds.isEmpty else { return nil }
        let trigger = window.convertToScreen(convert(bounds, to: nil))
        let center = CGPoint(x: trigger.midX, y: trigger.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? window.screen else {
            return nil
        }
        return DropdownPlacement.frame(trigger: trigger, size: size, screen: screen.visibleFrame)
    }
}

extension View {
    func recallDropdown<Item: Identifiable, Content: View>(item: Binding<Item?>,
                                                           @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        recallDropdown(isPresented: Binding(
            get: { item.wrappedValue != nil },
            set: { if !$0 { item.wrappedValue = nil } }
        )) {
            if let value = item.wrappedValue { content(value).id(value.id) }
        }
    }

    func recallDropdown<Content: View>(isPresented: Binding<Bool>,
                                       @ViewBuilder content: @escaping () -> Content) -> some View {
        background {
            if isPresented.wrappedValue {
                DropdownAnchor(presented: isPresented, content: content())
            }
        }
    }
}

private struct DropdownAnchor<Content: View>: NSViewRepresentable {
    @Binding var presented: Bool
    let content: Content

    func makeNSView(context: Context) -> DropdownSource { DropdownSource() }

    func updateNSView(_ source: DropdownSource, context: Context) {
        let shape = RoundedRectangle(cornerRadius: ControlMetrics.dropdownRadius, style: .continuous)
        let binding = $presented
        source.dismiss = { binding.wrappedValue = false }
        let root = content
            .buttonStyle(FlatButton(.compact))
            .background(Palette.modal, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Palette.outline).allowsHitTesting(false))
            .recallAppearance()
            .fixedSize()
            .recallPanelEntrance()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak source] size in
                source?.position(size)
            }
        source.update(AnyView(root))
        if !context.environment.isEnabled {
            DispatchQueue.main.async { [weak source] in source?.dismiss?() }
        }
    }

    static func dismantleNSView(_ source: DropdownSource, coordinator: ()) {
        source.closePanel()
    }
}

private final class DropdownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class DropdownSource: NSView {
    var dismiss: (() -> Void)?
    private var panel: DropdownPanel?
    private var host: NSHostingView<AnyView>?
    private var monitor: Any?
    private var contentSize = CGSize.zero

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            closePanel()
        } else {
            scheduleOpen()
        }
    }

    func update(_ root: AnyView) {
        if let host {
            host.rootView = root
        } else {
            host = NSHostingView(rootView: root)
            host?.sizingOptions = []
            scheduleOpen()
        }
    }

    private func scheduleOpen() {
        DispatchQueue.main.async { [weak self] in self?.open() }
    }

    private func open() {
        guard panel == nil, let window, let host, let frame = dropdownFrame(for: host.fittingSize) else { return }
        let panel = DropdownPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        self.panel = panel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.level = window.level
        panel.contentView = host
        position(contentSize)
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(cancel), name: NSWindow.didResignKeyNotification, object: panel)
        center.addObserver(self, selector: #selector(cancel), name: NSWindow.willCloseNotification, object: window)
        center.addObserver(self, selector: #selector(cancel), name: NSWindow.willStartLiveResizeNotification, object: window)
        center.addObserver(self, selector: #selector(cancel), name: NSApplication.didResignActiveNotification, object: nil)
        if let clip = enclosingScrollView?.contentView {
            center.addObserver(self, selector: #selector(cancel), name: NSView.boundsDidChangeNotification, object: clip)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) {
            [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.type == .keyDown {
                guard event.window === panel, event.keyCode == 53, !isComposingText(in: panel) else { return event }
                self.cancel()
                return nil
            }
            guard event.window !== panel else { return event }
            let onTrigger = event.window === self.window && self.bounds.contains(self.convert(event.locationInWindow, from: nil))
            self.cancel()
            return onTrigger && event.type == .leftMouseDown ? nil : event
        }
    }

    override func layout() {
        super.layout()
        position(contentSize)
    }

    func position(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        contentSize = size
        guard let panel, let frame = dropdownFrame(for: size), panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    @objc private func cancel() {
        dismiss?()
    }

    func closePanel() {
        NotificationCenter.default.removeObserver(self)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        dismiss = nil
        if let panel {
            let parent = panel.parent
            let restoreFocus = panel.isKeyWindow
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.contentView = nil
            if restoreFocus && parent?.isVisible == true { parent?.makeKey() }
        }
        panel = nil
        host = nil
    }
}
