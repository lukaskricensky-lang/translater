#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

public struct ScreenCropCapture: Sendable {
    public let image: CGImage
    public let cursorNormalizedTopLeft: NormalizedPoint
    public let cropRectPoints: CGRect

    public init(
        image: CGImage,
        cursorNormalizedTopLeft: NormalizedPoint,
        cropRectPoints: CGRect
    ) {
        self.image = image
        self.cursorNormalizedTopLeft = cursorNormalizedTopLeft
        self.cropRectPoints = cropRectPoints
    }
}

public enum ScreenCaptureService {
    public static func hasPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public static func requestPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    /// Pure coordinate conversion from AppKit global bottom-left mouse coordinates to
    /// display-local top-left `SCStreamConfiguration.sourceRect` and normalized cursor coordinates.
    public static func computeCropRect(
        mouseCocoa: CGPoint,
        primaryScreenHeight: CGFloat,
        displayFrameCG: CGRect,
        bandWidth: CGFloat = 960,
        bandHeight: CGFloat = 280
    ) -> (localSourceRect: CGRect, cursorNormalizedTopLeft: NormalizedPoint) {
        let mouseCG = CGPoint(
            x: mouseCocoa.x,
            y: primaryScreenHeight - mouseCocoa.y
        )

        let clampedBandW = min(max(1, bandWidth), max(1, displayFrameCG.width))
        let clampedBandH = min(max(1, bandHeight), max(1, displayFrameCG.height))

        let localCursorX = mouseCG.x - displayFrameCG.origin.x
        let localCursorY = mouseCG.y - displayFrameCG.origin.y

        let rawMinX = localCursorX - clampedBandW * 0.5
        let rawMinY = localCursorY - clampedBandH * 0.5

        let maxOriginX = max(0, displayFrameCG.width - clampedBandW)
        let maxOriginY = max(0, displayFrameCG.height - clampedBandH)

        let originX = min(max(0, rawMinX), maxOriginX)
        let originY = min(max(0, rawMinY), maxOriginY)

        let sourceRect = CGRect(
            x: originX,
            y: originY,
            width: clampedBandW,
            height: clampedBandH
        )

        let normX = min(max(0.0, Double((localCursorX - originX) / clampedBandW)), 1.0)
        let normY = min(max(0.0, Double((localCursorY - originY) / clampedBandH)), 1.0)

        return (sourceRect, NormalizedPoint(x: normX, y: normY))
    }

    /// Captures a screen band around the current mouse cursor using ScreenCaptureKit.
    public static func captureAroundCursor(
        bandWidth: CGFloat = 960,
        bandHeight: CGFloat = 280,
        excludingWindowIDs: Set<CGWindowID> = []
    ) async throws -> ScreenCropCapture {
        guard hasPermission() else {
            throw CaptureError.screenRecordingDenied
        }

        let (mouseCocoa, primaryScreenHeight, backingScaleFactor) = await MainActor.run {
            let mouse = NSEvent.mouseLocation
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let hoveredScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
            let scale = hoveredScreen?.backingScaleFactor ?? 2.0
            return (mouse, primaryHeight, scale)
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }

        let mouseCG = CGPoint(x: mouseCocoa.x, y: primaryScreenHeight - mouseCocoa.y)
        guard let display = content.displays.first(where: { $0.frame.contains(mouseCG) }) ?? content.displays.first else {
            throw CaptureError.noDisplayAtCursor
        }

        let (sourceRect, cursorNorm) = computeCropRect(
            mouseCocoa: mouseCocoa,
            primaryScreenHeight: primaryScreenHeight,
            displayFrameCG: display.frame,
            bandWidth: bandWidth,
            bandHeight: bandHeight
        )

        let excludedWindows = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)

        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = max(1, Int((sourceRect.width * backingScaleFactor).rounded()))
        config.height = max(1, Int((sourceRect.height * backingScaleFactor).rounded()))
        config.scalesToFit = true
        config.showsCursor = false
        config.captureResolution = .best

        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return ScreenCropCapture(
                image: image,
                cursorNormalizedTopLeft: cursorNorm,
                cropRectPoints: sourceRect
            )
        } catch {
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }
}
#endif
