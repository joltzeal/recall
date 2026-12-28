import AppKit
import SwiftUI
import RecallContracts

@MainActor
public final class RecallApplicationDelegate: NSObject, NSApplicationDelegate {
    private weak var mainWindow: NSWindow?
    weak var menuWindow: NSWindow?
    var openWindow: (() -> Void)?
    private var pendingSelections = [String]()
    var receiveSelection: ((String) -> Void)? {
        didSet {
            guard let receiveSelection else { return }
            pendingSelections.forEach(receiveSelection)
            pendingSelections.removeAll()
        }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
    }

    @objc(addSelectionToRecall:userData:error:)
    func addSelectionToRecall(_ pasteboard: NSPasteboard, userData: String?,
                              error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pasteboard.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error.pointee = L10n.text("请输入内容。") as NSString
            return
        }
        if let receiveSelection { receiveSelection(text) }
        else { pendingSelections.append(text) }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard openWindow != nil else { return true }
        showWorkspace()
        return false
    }

    func attachMainWindow(_ window: NSWindow) {
        guard mainWindow !== window else { return }
        let center = NotificationCenter.default
        if let mainWindow {
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: mainWindow)
        }
        mainWindow = window
        center.addObserver(self, selector: #selector(mainWindowClosing),
                           name: NSWindow.willCloseNotification, object: window)
        showDockIcon()
    }

    // Observe the confirmed close so the editor can cancel it or request
    // confirmation through its own window delegate.
    @objc private func mainWindowClosing() {
        NSApp.setActivationPolicy(.accessory)
    }

    private func showDockIcon() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    func showWorkspace() {
        if let menuWindow, menuWindow.isVisible { menuWindow.close() }
        showDockIcon()
        if let mainWindow, mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
        openWindow?()
        // SwiftUI creates the replacement window after openWindow returns.
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.mainWindow, window.isVisible else { return }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }
}

// Track only the window hosting this scene. A capture panel, a sheet or a
// desktop notification can be key while the workspace is closed.
struct WindowAttachment: NSViewRepresentable {
    let attach: (NSWindow) -> Void

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.attach = attach
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) { view.attach = attach }

    final class Anchor: NSView {
        var attach: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { attach?(window) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
