import AppKit
import SwiftUI

/// The clipboard shelf's panel: a non-activating floating panel that can take keys for its search
/// field and keyboard navigation without bringing the app to the front.
final class ClipboardShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Builds the clipboard shelf's panel with the floating, all-Spaces behavior the shelf uses.
@MainActor
enum ClipboardShelfWindow {
    static func make<Content: View>(rootView: Content) -> ClipboardShelfPanel {
        let panel = ClipboardShelfPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 540),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        panel.title = String(localized: "Clipboard Shelf")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.contentViewController = NSHostingController(rootView: rootView)
        panel.center()
        return panel
    }
}
