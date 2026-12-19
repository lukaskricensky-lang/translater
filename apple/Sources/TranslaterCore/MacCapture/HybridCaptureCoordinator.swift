#if os(macOS)
import CoreGraphics
import Foundation

public enum HybridCaptureCoordinator {
    public static func permissionStatus() -> PermissionStatus {
        PermissionStatus(
            accessibilityGranted: AccessibilityCapture.isTrusted(prompt: false),
            screenRecordingGranted: ScreenCaptureService.hasPermission()
        )
    }

    /// Captures the word and surrounding context sentence under the user's pointer with structured
    /// failure diagnostics:
    /// 1. Tier 1: Accessibility API (`AXUIElement`) at cursor
    /// 2. Tier 2: ScreenCaptureKit crop around cursor + multi-stage Apple Vision OCR
    /// 3. Tier 3: Focused Accessibility selected text fallback
    public static func captureDetailed(excludingWindowIDs: Set<CGWindowID> = []) async -> CaptureOutcome {
        if let axResult = await MainActor.run(body: { AccessibilityCapture.captureAtCursor() }) {
            return .captured(axResult)
        }

        var screenRecordingMissing = false
        var captureFailureMessage: String?
        var nearbyCandidates: [NearbyWordCandidate] = []

        if ScreenCaptureService.hasPermission() {
            do {
                let wideCrop = try await ScreenCaptureService.captureAroundCursor(
                    bandWidth: 960,
                    bandHeight: 280,
                    excludingWindowIDs: excludingWindowIDs
                )
                let ocr = try VisionOCRCapture.recognizeDetailed(
                    in: wideCrop.image,
                    cursorNormalizedTopLeft: wideCrop.cursorNormalizedTopLeft,
                    canvasSizePoints: wideCrop.cropRectPoints.size,
                    contextType: .ocr,
                    enableTightUpscaleFallback: true
                )
                if let result = ocr.result {
                    return .captured(result)
                }
                nearbyCandidates = ocr.nearbyCandidates
            } catch let error as CaptureError {
                if error == .screenRecordingDenied {
                    screenRecordingMissing = true
                } else {
                    captureFailureMessage = error.localizedDescription
                }
            } catch {
                captureFailureMessage = error.localizedDescription
            }
        } else {
            screenRecordingMissing = true
        }

        if let selectionResult = await MainActor.run(body: { AccessibilityCapture.captureSelectedText() }) {
            return .captured(selectionResult)
        }

        if let msg = captureFailureMessage {
            return .missed(.screenCaptureFailed(msg))
        }
        if screenRecordingMissing {
            return .missed(.screenRecordingRequired)
        }
        if !nearbyCandidates.isEmpty {
            return .missed(.nearMiss(candidates: nearbyCandidates))
        }
        return .missed(.noTextFound)
    }

    /// Convenience wrapper returning only the captured result, if any.
    public static func capture(excludingWindowIDs: Set<CGWindowID> = []) async -> CaptureResult? {
        if case .captured(let result) = await captureDetailed(excludingWindowIDs: excludingWindowIDs) {
            return result
        }
        return nil
    }
}
#endif
