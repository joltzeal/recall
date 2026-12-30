import AppKit
import SwiftUI
import RecallContracts
import RecallDesignSystem

@MainActor
final class IslandController: NSObject {
    private let center: ConversationCenter
    private var panel: IslandPanel?

    init(center: ConversationCenter) {
        self.center = center
        super.init()
        center.panelChanged = { [weak self] enabled in self?.setEnabled(enabled) }
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(approval(_:)),
                                                              name: .recallApprovalRequested, object: nil,
                                                              suspensionBehavior: .deliverImmediately)
    }

    isolated deinit {
        panel?.stopTracking()
        panel?.orderOut(nil)
    }

    @objc private nonisolated func approval(_ notification: Notification) {
        guard let session = notification.object as? String, let key = UUID(uuidString: session),
              let raw = notification.userInfo?["turn"] as? String, let turn = UUID(uuidString: raw) else { return }
        Task { @MainActor [weak self] in self?.center.requestedApproval(key: key, turn: turn) }
    }

    @objc private func screenChanged() {
        if panel != nil { configurePanel() }
    }

    private func setEnabled(_ enabled: Bool) {
        if enabled {
            if panel == nil { configurePanel() }
        } else {
            panel?.stopTracking()
            panel?.orderOut(nil)
            panel = nil
        }
    }

    private func configurePanel() {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first
        else { return }
        let frame = screen.frame
        let notch: CGRect
        let height = screen.safeAreaInsets.top
        if height > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
           right.minX > left.maxX {
            notch = CGRect(x: left.maxX, y: frame.maxY - height, width: right.minX - left.maxX, height: height)
        } else {
            notch = CGRect(x: frame.midX, y: frame.maxY, width: 0, height: 0)
        }
        let island = ConversationIsland(center: center, notch: notch.size, available: frame.size)
        let size = island.panelSize
        let panel = self.panel ?? IslandPanel(title: L10n.text("会话"), size: size)
        let bounds = CGRect(x: notch.midX - size.width / 2, y: frame.maxY - size.height,
                            width: size.width, height: size.height)
        guard panel.notchFrame != notch || panel.frame != bounds || !panel.isVisible else { return }
        panel.notchFrame = notch
        panel.setFrame(bounds, display: false)
        // Only the painted island receives clicks. The transparent host stays fixed during the transition.
        let root = island.fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak panel] size in
                panel?.updateSurface(size)
            }
            .frame(width: size.width, height: size.height, alignment: .top)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        // A non-activating panel must also track movement when another app owns keyboard focus.
        host.addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved,
                                                                  .mouseEnteredAndExited], owner: host, userInfo: nil))
        panel.contentView = host
        panel.orderFrontRegardless()
        self.panel = panel
        panel.trackPointer(hover: { [weak center] inside in center?.hover(inside) },
                           click: { [weak center] in center?.clickIdleIsland() })
    }
}

private final class IslandPanel: FloatingPanel {
    var notchFrame = CGRect.zero
    private var surface = CGRect.zero
    private var pointer = NSEvent.mouseLocation
    private var inside = false
    private var hover: ((Bool) -> Void)?
    private var localMonitor: Any?
    private var globalMonitor: Any?

    override init(title: String, size: CGSize) {
        super.init(title: title, size: size)
        level = .statusBar
        hasShadow = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        isMovable = false
    }

    override var canBecomeKey: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func updateSurface(_ size: CGSize) {
        // On displays without a cutout the idle surface is transparent and has zero width.
        let width = size.width == 0 ? ConversationIsland.idleHoverWidth : size.width
        surface = CGRect(x: frame.midX - width / 2, y: frame.maxY - size.height,
                         width: width, height: size.height)
        checkPointer(at: pointer)
    }

    func trackPointer(hover: @escaping (Bool) -> Void, click: @escaping () -> Void) {
        self.hover = hover
        guard localMonitor == nil else { return }
        // Idle pixels are transparent, so clicks there can reach the app underneath.
        let events: NSEvent.EventTypeMask = [.mouseMoved, .mouseEntered, .mouseExited, .leftMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            if event.type == .leftMouseDown {
                if let self, event.window !== self, self.containsPointer(NSEvent.mouseLocation) { click() }
            } else if event.type == .mouseMoved, let window = event.window {
                self?.checkPointer(at: window.convertPoint(toScreen: event.locationInWindow))
            } else {
                self?.checkPointer(at: NSEvent.mouseLocation)
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown]) { [weak self] event in
            if event.type == .leftMouseDown {
                if self?.containsPointer(NSEvent.mouseLocation) == true { click() }
            } else {
                self?.checkPointer(at: NSEvent.mouseLocation)
            }
        }
        checkPointer(at: NSEvent.mouseLocation)
    }

    func stopTracking() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        hover = nil
    }

    private func containsPointer(_ point: CGPoint) -> Bool {
        NSMouseInRect(point, surface, false) || NSMouseInRect(point, notchFrame, false)
    }

    private func checkPointer(at point: CGPoint) {
        guard let hover else { return }
        pointer = point
        let hit = containsPointer(point)
        guard hit != inside else { return }
        inside = hit
        hover(hit)
    }
}
