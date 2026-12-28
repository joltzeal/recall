import AppKit
import SwiftUI

public extension View {
    @ViewBuilder func recallWindowChrome() -> some View {
        let content = background(alignment: .topLeading) {
            WindowChrome()
                .frame(width: ControlMetrics.windowButtons, height: ControlMetrics.windowButtonHeight)
        }
        .ignoresSafeArea(.container, edges: .top)
        if #available(macOS 15, *) {
            content.containerBackground(.clear, for: .window)
                .windowFullScreenBehavior(.enabled)
        } else {
            content
        }
    }
}

struct WindowBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    let rail: CGFloat

    var body: some View {
        ZStack(alignment: .leading) {
            if opaque {
                Palette.input
            } else {
                SidebarMaterial()
                Palette.glassShade
                FrostedLight()
                if contrast == .increased { Palette.sidebarContrastShade }
            }
            Palette.railShade.frame(width: rail)
                .overlay(alignment: .trailing) { Palette.outline.frame(width: ControlMetrics.hairline) }
        }
        .overlay(alignment: .top) { Palette.outline.frame(height: ControlMetrics.hairline) }
        .allowsHitTesting(false)
    }

    private struct SidebarMaterial: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.blendingMode = .behindWindow
            view.material = .underWindowBackground
            view.state = .active
            return view
        }

        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
}

// The live backdrop supplies the blur. These translucent highlights keep the
// glass legible when the window is above a uniform surface or in full screen.
private struct FrostedLight: View {
    @Environment(\.recallTheme) private var theme

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [theme.surface.opacity(0.28), theme.canvas.opacity(0.42)],
                           startPoint: .top, endPoint: .bottom)
            EllipticalGradient(colors: [theme.focus.opacity(0.12), .clear],
                               center: UnitPoint(x: 0.92, y: 0.26), endRadiusFraction: 0.5)
            EllipticalGradient(colors: [theme.link.opacity(0.09), .clear],
                               center: UnitPoint(x: 0.28, y: 0.92), endRadiusFraction: 0.42)
            LinearGradient(colors: [theme.primary.opacity(0.15), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: ControlMetrics.sidebarLightHeight)
            Image(nsImage: Self.grain).resizable(resizingMode: .tile).opacity(0.014)
        }
    }

    // One small tile breaks up banding without a per-frame render pass.
    private static let grain: NSImage = {
        let side = 96
        let tile = NSImage(size: NSSize(width: side, height: side))
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                            bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false,
                                            isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: side,
                                            bitsPerPixel: 8), let bytes = bitmap.bitmapData else { return tile }
        for index in 0..<(side * side) { bytes[index] = UInt8.random(in: 0...255) }
        tile.addRepresentation(bitmap)
        return tile
    }()
}

struct WindowChrome: NSViewRepresentable {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        // A hosting view can report the entire window as visible even inside this fixed frame.
        let rect = CGRect(x: 0, y: 0, width: ControlMetrics.windowButtons, height: ControlMetrics.windowButtonHeight)
        anchor.addTrackingArea(NSTrackingArea(rect: rect, options: [.activeAlways, .mouseEnteredAndExited],
                                              owner: anchor, userInfo: nil))
        return anchor
    }

    func updateNSView(_ anchor: Anchor, context: Context) {
        anchor.voiceOver = voiceOver
    }

    final class Anchor: NSView {
        var voiceOver = false {
            didSet { if oldValue != voiceOver { updateButtons() } }
        }
        private var hovered = false

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window {
                NotificationCenter.default.removeObserver(self, name: nil, object: window)
                setButtonsHidden(false)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            if #unavailable(macOS 15) {
                window.collectionBehavior = window.collectionBehavior
                    .subtracting([.fullScreenNone, .fullScreenAuxiliary])
                    .union(.fullScreenPrimary)
            }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            // Let AppKit take over the controls while the full-screen title bar slides in and out.
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(enterFullScreen), name: NSWindow.willEnterFullScreenNotification, object: window)
            center.addObserver(self, selector: #selector(updateButtons), name: NSWindow.didExitFullScreenNotification, object: window)
            updateButtons()
        }

        override func mouseEntered(with event: NSEvent) {
            hovered = true
            updateButtons()
        }

        override func mouseExited(with event: NSEvent) {
            hovered = false
            updateButtons()
        }

        @objc private func enterFullScreen() {
            setButtonsHidden(false)
        }

        @objc private func updateButtons() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            setButtonsHidden(!hovered && !voiceOver)
        }

        private func setButtonsHidden(_ hidden: Bool) {
            for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                window?.standardWindowButton(type)?.isHidden = hidden
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}
