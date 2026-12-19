#if os(macOS)
import AppKit

/// Fullscreen-safe floating side board.
///
/// A non-activating, borderless panel that joins every Space (including fullscreen video
/// Spaces) and never activates Translater. It refuses key status by default so the video
/// underneath keeps keyboard focus; it only becomes key when an editable interaction asks
/// for it (onboarding, manual lookup, context edit) or the user clicks into a text field.
final class SideBoardPanel: NSPanel {
    /// Model-driven: an editable mode is on screen and needs typing.
    var requiresKeyFocus = false

    /// Click-driven: the user clicked into a text field inside the board.
    var allowKeyFocus = false

    /// Called when a click lands in an editable field, so the model can track it.
    var onUserRequestedKeyFocus: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: SideBoardMetrics.width, height: 600),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
    }

    override var canBecomeKey: Bool { requiresKeyFocus || allowKeyFocus }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow {
            let clickedText = clickTargetsEditableText(event)
            if requiresKeyFocus || clickedText {
                if clickedText, !canBecomeKey {
                    allowKeyFocus = true
                    onUserRequestedKeyFocus?()
                }
                // Activate first, or the panel turns key while keystrokes still go to the app behind it.
                SideBoardController.activateApp()
                makeKey()
            }
        }
        super.sendEvent(event)
    }

    /// Hands keyboard focus back to whatever app is frontmost (e.g. the fullscreen player)
    /// without flashing: the panel is briefly ordered out and back in as a non-key window.
    func relinquishKeyFocus() {
        guard isKeyWindow, isVisible, !requiresKeyFocus, !allowKeyFocus else { return }
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        orderOut(nil)
        orderFrontRegardless()
        NSAnimationContext.endGrouping()
    }

    private func clickTargetsEditableText(_ event: NSEvent) -> Bool {
        guard let contentView else { return false }
        let point = contentView.convert(event.locationInWindow, from: nil)
        var view = contentView.hitTest(point)
        while let current = view {
            if let textView = current as? NSTextView, textView.isEditable { return true }
            if let field = current as? NSTextField, field.isEditable { return true }
            view = current.superview
        }
        return false
    }
}

enum SideBoardMetrics {
    static let width: CGFloat = 344
    static let edgeInset: CGFloat = 10
    static let cornerRadius: CGFloat = 18
}
#endif
