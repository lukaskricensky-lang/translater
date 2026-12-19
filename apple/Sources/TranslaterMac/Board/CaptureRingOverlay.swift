#if os(macOS)
import AppKit
import QuartzCore

/// A click-through, never-key ring flashed at the pointer when the capture shortcut fires.
/// Double hairline (dark outer, light inner) so it reads over dark video and light pages alike.
@MainActor
final class CaptureRingOverlay {
    private static let size: CGFloat = 48
    private static let duration: CFTimeInterval = 0.26

    private let panel: RingPanel
    private let ringLayer = CALayer()
    private var generation = 0

    init() {
        let frame = NSRect(x: 0, y: 0, width: Self.size, height: Self.size)
        panel = RingPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none

        let host = NSView(frame: frame)
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = host

        ringLayer.frame = host.bounds
        ringLayer.opacity = 0
        ringLayer.addSublayer(Self.ring(in: host.bounds, inset: 8, width: 2.5, color: NSColor(white: 0, alpha: 0.55)))
        ringLayer.addSublayer(Self.ring(in: host.bounds, inset: 9.25, width: 1, color: NSColor(white: 1, alpha: 0.92)))
        host.layer?.addSublayer(ringLayer)
    }

    /// The ring's window, so ScreenCaptureKit never OCRs it.
    var windowID: CGWindowID? {
        panel.windowNumber > 0 ? CGWindowID(panel.windowNumber) : nil
    }

    func flash(at cocoaPoint: NSPoint) {
        generation += 1
        let current = generation
        let half = Self.size / 2
        panel.setFrame(NSRect(x: cocoaPoint.x - half, y: cocoaPoint.y - half, width: Self.size, height: Self.size), display: false)
        panel.orderFrontRegardless()

        ringLayer.removeAllAnimations()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringLayer.opacity = 0
        ringLayer.transform = CATransform3DIdentity
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                self.panel.orderOut(nil)
            }
        }

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 0]
        fade.keyTimes = [0, 0.2, 1]

        let group = CAAnimationGroup()
        group.duration = Self.duration
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
        if reduceMotion {
            group.animations = [fade]
        } else {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.55
            scale.toValue = 1.0
            group.animations = [fade, scale]
        }
        ringLayer.add(group, forKey: "flash")
        CATransaction.commit()
    }

    private static func ring(in bounds: CGRect, inset: CGFloat, width: CGFloat, color: NSColor) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.frame = bounds
        layer.path = CGPath(ellipseIn: bounds.insetBy(dx: inset, dy: inset), transform: nil)
        layer.fillColor = nil
        layer.strokeColor = color.cgColor
        layer.lineWidth = width
        return layer
    }
}

private final class RingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
#endif
