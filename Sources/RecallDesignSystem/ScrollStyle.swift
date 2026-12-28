import AppKit
import SwiftUI

// AppKit owns scrolling, accessibility, drag tracking and the overlay fade.
private final class RecallScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    var ink = NSColor(ColorPreset.graphite.ink) {
        didSet { if oldValue != ink { needsDisplay = true } }
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        let vertical = bounds.height > bounds.width
        let thickness = min(isHighlighted ? 6.0 : 4.0, vertical ? knob.width : knob.height)
        let thumb = vertical
            ? knob.insetBy(dx: (knob.width - thickness) / 2, dy: 0)
            : knob.insetBy(dx: 0, dy: (knob.height - thickness) / 2)
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        ink.withAlphaComponent(contrast || isHighlighted ? 0.65 : 0.34).setFill()
        NSBezierPath(roundedRect: thumb, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }
}

// SwiftUI can put a scroll view and its background in different hosting wrappers.
// Match the full viewport so a small editor cannot hide its parent's scrollbars.
struct TracklessScrollMarker: NSViewRepresentable {
    final class Marker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}

    private static func matches(_ view: NSView, scroll: NSScrollView) -> Bool {
        if view is NSScrollView { return false }
        let rect = view.convert(scroll.bounds, from: scroll)
        guard view.bounds.intersects(rect) else { return false }
        if view is Marker {
            return view.bounds.insetBy(dx: -2, dy: -2).contains(rect)
        }
        return view.subviews.contains { matches($0, scroll: scroll) }
    }

    static func contains(_ scroll: NSScrollView) -> Bool {
        var child: NSView = scroll
        while let container = child.superview, !(container is NSClipView) {
            if container.subviews.contains(where: { $0 !== child && matches($0, scroll: scroll) }) { return true }
            child = container
        }
        return false
    }
}

// Install once per Recall window, including scroll views created later by
// SwiftUI sheets, nested Markdown blocks and native text editors.
struct ScrollStyle: NSViewRepresentable {
    @Environment(\.recallTheme) private var theme

    // AppKit can pass a mouse-down through an idle overlay to a document
    // selection surface. Return the painted knob to its native drag tracker.
    @MainActor static func thumb(in scroll: NSScrollView?, at windowPoint: NSPoint) -> NSView? {
        guard let scroll else { return nil }
        for case let bar as RecallScroller in [scroll.verticalScroller, scroll.horizontalScroller] {
            if bar.isEnabled, !bar.isHidden, bar.testPart(windowPoint) == .knob { return bar }
        }
        return nil
    }

    @MainActor static func configureTextArea(_ scroll: NSScrollView) {
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        if scroll.hasVerticalScroller { scroll.hasVerticalScroller = false }
        if scroll.hasHorizontalScroller { scroll.hasHorizontalScroller = false }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        view.ink = NSColor(theme.ink)
    }

    final class Anchor: NSView {
        var ink = NSColor(ColorPreset.graphite.ink) {
            didSet { if oldValue != ink, window != nil { refresh() } }
        }
        private let pending = NSHashTable<NSScrollView>.weakObjects()
        private var needsInstall = false
        private(set) var updateScheduled = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            pending.removeAllObjects()
            needsInstall = false
            guard window != nil else { return }
            center.addObserver(self, selector: #selector(frameChanged), name: NSView.frameDidChangeNotification, object: nil)
            center.addObserver(self, selector: #selector(refresh), name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
            // Set the overlay policy before the first layout pass when the host
            // already exists. Newly attached document views are picked up below.
            if let root = window?.contentView { install(in: root) }
            refresh()
        }

        @objc private func refresh() {
            needsInstall = true
            scheduleUpdate()
        }

        private func install(in view: NSView) {
            if let scroll = view as? NSScrollView { configure(scroll) }
            for child in view.subviews { install(in: child) }
        }

        @objc private func frameChanged(_ note: Notification) {
            guard Thread.isMainThread, let view = note.object as? NSView else { return }
            let scroll = (view as? NSScrollView) ?? (view.superview as? NSScrollView)
                ?? (view.superview as? NSClipView)?.enclosingScrollView
            // Ignore frames from detached previews and unrelated windows.
            guard let scroll, let window, scroll.window === window else { return }
            pending.add(scroll)
            scheduleUpdate()
        }

        // SwiftUI can reset the indicators during a later layout pass. Coalesce
        // installation and frame changes, then measure the laid-out documents.
        private func scheduleUpdate() {
            guard !updateScheduled else { return }
            updateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard let window, let root = window.contentView else {
                    updateScheduled = false
                    return
                }
                // Normal frame notifications already carry the new scroll geometry.
                if needsInstall { root.layoutSubtreeIfNeeded() }
                updateScheduled = false
                let views = pending.allObjects
                pending.removeAllObjects()
                if needsInstall {
                    needsInstall = false
                    install(in: root)
                } else {
                    for view in views where view.window === window { configure(view) }
                }
            }
        }

        private func configure(_ scroll: NSScrollView) {
            guard let document = scroll.documentView else { return }
            // PlainNoteEditor owns a fixed, indicator-free scroll view from creation.
            if document is PlainNoteView { return }
            if document is NoteSourceView || TracklessScrollMarker.contains(scroll) {
                ScrollStyle.configureTextArea(scroll)
                return
            }
            // Explicitly opt out of AppKit's automatic style changes even when
            // the first layout already inherited the overlay appearance.
            scroll.scrollerStyle = .overlay
            let size = scroll.contentSize
            let insets = scroll.contentInsets
            let vertical = document.frame.height + insets.top + insets.bottom > size.height + 0.5
            let horizontal = document.frame.width + insets.left + insets.right > size.width + 0.5
            // AppKit infers orientation from the initial aspect ratio and
            // then sizes the scroller to its actual hit area.
            if vertical, !(scroll.verticalScroller is RecallScroller) {
                scroll.verticalScroller = RecallScroller(frame: NSRect(x: 0, y: 0, width: 12, height: 100))
            }
            if horizontal, !(scroll.horizontalScroller is RecallScroller) {
                scroll.horizontalScroller = RecallScroller(frame: NSRect(x: 0, y: 0, width: 100, height: 12))
            }
            (scroll.verticalScroller as? RecallScroller)?.ink = ink
            (scroll.horizontalScroller as? RecallScroller)?.ink = ink
            if scroll.hasVerticalScroller != vertical { scroll.hasVerticalScroller = vertical }
            if scroll.hasHorizontalScroller != horizontal { scroll.hasHorizontalScroller = horizontal }
            // A scroller installed after SwiftUI's layout can still have its
            // initial disabled state until the first wheel event.
            if (vertical && scroll.verticalScroller?.isEnabled == false) ||
                (horizontal && scroll.horizontalScroller?.isEnabled == false) {
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
    }
}
