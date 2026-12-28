import AppKit
import SwiftUI

/// Positions are relative to the original surface, even when a resize moves it
/// to another row. Scrolling contributes to the position of a move.
struct RecallDragArea: NSViewRepresentable {
    enum Mode { case move, resize }
    enum Event {
        case changed(CGPoint, CGSize)
        case ended(CGPoint, CGSize)
        case cancelled
    }

    let mode: Mode
    var click: ((NSEvent) -> Void)?
    let action: (Event) -> Void

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.mode = mode
        view.click = click
        view.action = context.environment.isEnabled ? action : nil
    }

    final class Surface: NSView {
        var mode = Mode.move
        var click: ((NSEvent) -> Void)?
        var action: ((Event) -> Void)?
        private var start: CGPoint?
        private var anchor = CGPoint.zero
        private var pointer = CGPoint.zero
        private var tracking: ((Event) -> Void)?
        private var scrollTimer: Timer?

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { action != nil }
        override var mouseDownCanMoveWindow: Bool { false }

        override func resetCursorRects() {
            guard action != nil else { return }
            addCursorRect(visibleRect, cursor: mode == .resize ? .resizeLeftRight : .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            guard action != nil else { return }
            start = event.locationInWindow
            anchor = convert(event.locationInWindow, from: nil)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let window, let action else { return }
            pointer = event.locationInWindow
            if tracking == nil {
                let dx = abs(pointer.x - start.x)
                let dy = mode == .move ? abs(pointer.y - start.y) : 0
                guard max(dx, dy) >= ControlMetrics.dragThreshold else { return }
                tracking = action
                window.makeFirstResponder(self)
                NotificationCenter.default.addObserver(self, selector: #selector(cancelDrag),
                    name: NSWindow.didResignKeyNotification, object: window)
                if mode == .move {
                    let timer = Timer(timeInterval: 1 / 60, target: self, selector: #selector(scrollAtEdge),
                                      userInfo: nil, repeats: true)
                    RunLoop.main.add(timer, forMode: .common)
                    scrollTimer = timer
                }
            }
            if mode == .move { NSCursor.closedHand.set() }
            else { NSCursor.resizeLeftRight.set() }
            sendPosition(finished: false)
        }

        private func sendPosition(finished: Bool) {
            guard let start, let tracking else { return }
            let delta = CGSize(width: pointer.x - start.x, height: start.y - pointer.y)
            let location = convert(pointer, from: nil)
            let translation = mode == .resize ? delta :
                CGSize(width: location.x - anchor.x, height: location.y - anchor.y)
            tracking(finished ? .ended(anchor, translation) : .changed(anchor, translation))
        }

        @objc private func scrollAtEdge() {
            guard let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            let clip = scroll.contentView
            let y = clip.convert(pointer, from: nil).y - clip.bounds.minY
            let edge = ControlMetrics.dragScrollEdge
            let distance = min(0, y - edge) + max(0, y - clip.bounds.height + edge)
            guard distance != 0 else { return }
            let limit = max(0, document.frame.height - clip.bounds.height)
            let next = min(limit, max(0, clip.bounds.minY + min(12, max(-12, distance / 3))))
            guard next != clip.bounds.minY else { return }
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: next))
            scroll.reflectScrolledClipView(clip)
            sendPosition(finished: false)
        }

        override func mouseUp(with event: NSEvent) {
            pointer = event.locationInWindow
            if start != nil, tracking == nil, bounds.contains(convert(pointer, from: nil)) {
                click?(event)
            }
            sendPosition(finished: true)
            finish()
        }

        override func cancelOperation(_ sender: Any?) {
            if tracking != nil { cancelDrag() }
            else { super.cancelOperation(sender) }
        }

        override func keyDown(with event: NSEvent) {
            if tracking != nil && event.keyCode == 53 { cancelDrag() }
            else { super.keyDown(with: event) }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { cancelDrag() }
            super.viewWillMove(toWindow: newWindow)
        }

        @objc private func cancelDrag() {
            tracking?(.cancelled)
            finish()
        }

        private func finish() {
            start = nil
            guard tracking != nil else { return }
            tracking = nil
            scrollTimer?.invalidate()
            scrollTimer = nil
            NotificationCenter.default.removeObserver(self)
            NSCursor.arrow.set()
            window?.invalidateCursorRects(for: self)
        }
    }
}

struct RecallWidthHandle: View {
    let active: Bool
    var highlighted = true
    var hitWidth = ControlMetrics.resizeHitWidth
    let action: (RecallDragArea.Event) -> Void

    var body: some View {
        RecallDragArea(mode: .resize, action: action)
            .frame(width: hitWidth)
            .overlay {
                Capsule().fill(active ? Palette.focus : Palette.muted)
                    .frame(width: ControlMetrics.resizeGrip.width, height: ControlMetrics.resizeGrip.height)
                    .opacity(active || highlighted ? 1 : 0)
                    .recallAnimation(Motion.hover, value: highlighted)
                    .allowsHitTesting(false)
            }
            .recallHelp(L10n.text("左右拖动调整宽度"))
    }
}
