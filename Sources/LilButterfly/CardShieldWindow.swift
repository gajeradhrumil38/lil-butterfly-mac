import AppKit

/// Sits under an interactive card's buttons and absorbs clicks that miss
/// them, so aiming at an option can't select something in the app behind.
/// Plain messages get no shield and stay click-through. Never takes focus.
final class CardShieldWindow: NSPanel {

    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        // Setting this explicitly, even to false, makes see-through pixels
        // receive clicks instead of passing them to the window behind.
        ignoresMouseEvents = false
        orderFrontRegardless()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
