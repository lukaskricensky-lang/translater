#if os(macOS)
import AppKit
import Observation
import SwiftUI
import TranslaterCore

/// Owns the side board panel: docking, slide animation, key-focus policy, Esc and outside-click
/// dismissal. The SwiftUI content inside never talks to AppKit directly; it goes through `AppModel`.
@MainActor
final class SideBoardController: BoardPresenting {
    private let model: AppModel
    private let panel = SideBoardPanel()
    private let captureRing = CaptureRingOverlay()
    private var escapeInterceptor: EscapeKeyInterceptor?
    private var outsideClickMonitor: Any?
    private var animationGeneration = 0
    private(set) var isBoardVisible = false

    init(model: AppModel) {
        self.model = model
        panel.contentView = makeContentView()
        panel.onUserRequestedKeyFocus = { [weak model] in model?.userRequestedKeyFocus = true }
        escapeInterceptor = EscapeKeyInterceptor { [weak model] in
            Task { @MainActor in model?.handleEscape() }
        }
        model.onShortcutRecordingChanged = { [weak self] _ in self?.applyKeyFocusPolicy() }
        observeModel()
    }

    // MARK: BoardPresenting

    var boardWindowIDs: Set<CGWindowID> {
        var ids: Set<CGWindowID> = panel.windowNumber > 0 ? [CGWindowID(panel.windowNumber)] : []
        if let ringID = captureRing.windowID { ids.insert(ringID) }
        return ids
    }

    func flashCaptureRing() {
        captureRing.flash(at: NSEvent.mouseLocation)
    }

    /// Whether the board currently claims the bare Esc key system-wide.
    var isEscapeInterceptorActive: Bool { escapeInterceptor?.isActive ?? false }

    /// Whether the panel is allowed (and expected) to take keyboard focus right now.
    var panelRequiresKeyFocus: Bool { panel.requiresKeyFocus }

    #if DEBUG
    var isPanelEffectivelyVisible: Bool { panel.isVisible && panel.alphaValue > 0.5 }
    #endif

    private var shouldClaimGlobalEscape: Bool {
        isBoardVisible
            && !model.isRecordingShortcut
            && !model.showsOnboarding
            && model.settings != nil
            && (!model.isPinned || model.hasOpenOverlay)
    }

    func isPointerInsideBoard() -> Bool {
        isBoardVisible && NSMouseInRect(NSEvent.mouseLocation, panel.frame, false)
    }

    func showBoard() {
        guard let screen = Self.screenContainingPointer() else { return }
        let target = dockedFrame(on: screen)
        applyPanelFocusFlags()

        if isBoardVisible {
            animationGeneration += 1
            if model.needsKeyFocus {
                Self.activateApp()
                panel.makeKeyAndOrderFront(nil)
            } else {
                panel.orderFrontRegardless()
            }
            syncEscapeInterceptor()
            if panel.frame != target || panel.alphaValue < 0.99 {
                animate(to: target, alpha: 1)
            }
            return
        }

        isBoardVisible = true
        animationGeneration += 1
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.setFrame(reduceMotion ? target : offscreenFrame(for: target, on: screen), display: false)
        panel.alphaValue = 0
        if model.needsKeyFocus {
            Self.activateApp()
            panel.makeKeyAndOrderFront(nil)
        } else {
            // Passive lookup (e.g. over fullscreen video): never activate, never take focus.
            panel.orderFrontRegardless()
        }
        panel.invalidateShadow()
        animate(to: target, alpha: 1)

        syncEscapeInterceptor()
        installOutsideClickMonitor()
        model.boardDidShow()
    }

    func hideBoard() {
        guard isBoardVisible else { return }
        isBoardVisible = false
        animationGeneration += 1
        let generation = animationGeneration

        escapeInterceptor?.deactivate()
        removeOutsideClickMonitor()
        model.boardDidHide()
        panel.allowKeyFocus = false
        yieldActivationIfIdle()

        let screen = panel.screen ?? Self.screenContainingPointer()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let destination = (screen.map { offscreenFrame(for: panel.frame, on: $0) } ?? panel.frame)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            if !reduceMotion { panel.animator().setFrame(destination, display: true) }
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animationGeneration == generation else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    func boardLayoutDidChange() {
        guard isBoardVisible, let screen = panel.screen ?? Self.screenContainingPointer() else { return }
        animate(to: dockedFrame(on: screen), alpha: 1)
    }

    #if DEBUG
    /// Snapshot runner only: renders the panel's live view hierarchy (no screen capture needed).
    func snapshotContent() -> NSBitmapImageRep? {
        guard let view = panel.contentView else { return nil }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }
    #endif

    // MARK: Layout

    private func dockedFrame(on screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        let inset = SideBoardMetrics.edgeInset
        let width = SideBoardMetrics.width
        let x = model.boardSide == .right ? visible.maxX - width - inset : visible.minX + inset
        return NSRect(x: x, y: visible.minY + inset, width: width, height: visible.height - inset * 2)
    }

    private func offscreenFrame(for frame: NSRect, on screen: NSScreen) -> NSRect {
        let shift = SideBoardMetrics.width * 0.35
        var result = frame
        result.origin.x += model.boardSide == .right ? shift : -shift
        return result
    }

    private func animate(to frame: NSRect, alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.26
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = alpha
        }
    }

    private static func screenContainingPointer() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    // MARK: Key focus

    private func observeModel() {
        withObservationTracking {
            _ = model.needsKeyFocus
            _ = model.isRecordingShortcut
            _ = model.isPinned
            _ = model.showsOnboarding
            _ = model.settings != nil
            _ = model.hasOpenOverlay
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.applyKeyFocusPolicy()
                self?.observeModel()
            }
        }
    }

    private func applyPanelFocusFlags() {
        let wantsFocus = model.needsKeyFocus
        panel.allowKeyFocus = model.userRequestedKeyFocus
        panel.requiresKeyFocus = wantsFocus
        panel.becomesKeyOnlyIfNeeded = !wantsFocus
    }

    private func syncEscapeInterceptor() {
        if shouldClaimGlobalEscape {
            escapeInterceptor?.activate()
        } else {
            escapeInterceptor?.deactivate()
        }
    }

    private func applyKeyFocusPolicy() {
        applyPanelFocusFlags()
        guard isBoardVisible else { return }

        // Bare Esc must reach the shortcut recorder (to cancel) and never dismiss onboarding or an un-overlaid pinned board.
        syncEscapeInterceptor()

        if model.needsKeyFocus {
            // Recording from the Settings window: leave its key focus alone.
            if model.isRecordingShortcut, let keyWindow = NSApp.keyWindow, keyWindow !== panel { return }
            // A non-activating panel in an accessory app only receives keystrokes once the app
            // is active; without this, typing lands in whatever app sits behind the board.
            Self.activateApp()
            if !panel.isKeyWindow { panel.makeKey() }
        } else {
            panel.relinquishKeyFocus()
            yieldActivationIfIdle()
        }
    }

    /// Only ever called for editable interactions, never for passive lookups.
    static func activateApp() {
        guard !NSApp.isActive else { return }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// After an editable interaction ends, hand activation back to the app the user came from
    /// (e.g. the fullscreen player) unless one of our own windows (Settings) is still open.
    private func yieldActivationIfIdle() {
        guard NSApp.isActive else { return }
        let ownWindowOpen = NSApp.windows.contains { window in
            window !== panel && window.isVisible && window.styleMask.contains(.titled)
        }
        if !ownWindowOpen { NSApp.deactivate() }
    }

    // MARK: Outside-click dismissal

    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      self.isBoardVisible,
                      !self.model.isPinned,
                      !self.model.showsOnboarding,
                      self.model.settings != nil,
                      !self.model.isRecordingShortcut else { return }
                if !NSMouseInRect(NSEvent.mouseLocation, self.panel.frame, false) {
                    self.hideBoard()
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    // MARK: Content

    private func makeContentView() -> NSView {
        let effect = AdaptiveMaterialView()
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: SideBoardMetrics.cornerRadius)

        let hosting = FirstMouseHostingView(rootView: BoardRootView(model: model))
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: effect.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return effect
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// `.hudWindow` in dark appearance, `.sidebar` in light: both blur what's behind the board.
final class AdaptiveMaterialView: NSVisualEffectView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateMaterial()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateMaterial()
    }

    private func updateMaterial() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        material = isDark ? .hudWindow : .sidebar
    }
}

/// Lets the first click on a button act immediately even though the panel isn't key.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
#endif
