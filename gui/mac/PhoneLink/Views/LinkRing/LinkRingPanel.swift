import AppKit
import SwiftUI

/// The ring's fixed dimensions: a square ring with an optional card attached on its trailing side.
enum LinkRingLayout {
    static let ringSize: CGFloat = 320
    static let detailWidth: CGFloat = 340

    static func panelSize(hasDetail: Bool) -> NSSize {
        NSSize(width: ringSize + (hasDetail ? detailWidth : 0), height: ringSize)
    }
}

/// The Link Ring's panel: a non-activating floating panel that takes keys for Escape and the inline
/// reply fields without bringing the app to the front.
final class LinkRingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Builds and places the Link Ring's panel.
@MainActor
enum LinkRingWindow {
    static func make<Content: View>(rootView: Content) -> LinkRingPanel {
        let size = LinkRingLayout.panelSize(hasDetail: false)
        let panel = LinkRingPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.title = String(localized: "Link Ring")
        panel.contentViewController = NSHostingController(rootView: rootView)
        return panel
    }

    /// Keeps the ring (the leading square) centered on `anchor`, clamped so the whole panel stays
    /// inside the main screen's visible frame.
    static func place(_ panel: LinkRingPanel, ringCenter anchor: NSPoint, screen: NSScreen?) {
        guard let visible = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let size = panel.frame.size
        let desiredX = anchor.x - LinkRingLayout.ringSize / 2
        let desiredY = anchor.y - LinkRingLayout.ringSize / 2
        let x = min(max(desiredX, visible.minX), max(visible.minX, visible.maxX - size.width))
        let y = min(max(desiredY, visible.minY), max(visible.minY, visible.maxY - size.height))
        panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    }
}
