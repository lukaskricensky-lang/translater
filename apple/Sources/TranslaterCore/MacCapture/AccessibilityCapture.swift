#if os(macOS)
import AppKit
@preconcurrency import ApplicationServices
import Foundation

public enum AccessibilityCapture {
    private static let browserBundlePrefixes: [String] = [
        "com.apple.Safari",
        "com.google.Chrome",
        "org.mozilla.firefox",
        "company.thebrowser.Browser", // Arc
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi",
        "org.chromium.Chromium",
        "com.kagi.kagimacOS",
    ]

    private static let videoAppBundleIDs: Set<String> = [
        "com.apple.QuickTimePlayerX",
        "com.apple.TV",
        "org.videolan.vlc",
        "com.colliderli.iina",
        "io.mpv",
        "com.elmedia.player",
    ]

    private static let emptyContainerRolesForAXOptIn: Set<String> = [
        "AXApplication",
        "AXWindow",
        "AXWebArea",
        "AXGroup",
        "AXScrollArea",
        "AXUnknown",
    ]

    @MainActor
    private static var enhancedPids: Set<pid_t> = []

    public static func isTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            // Avoid Swift 6 concurrency error on global `kAXTrustedCheckOptionPrompt` C symbol.
            let options = ["AXTrustedCheckOptionPrompt" as CFString: kCFBooleanTrue as Any] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    public static func detectContextType(
        bundleIdentifier: String?,
        role: String?,
        subrole: String?
    ) -> ContextType {
        let lowerRole = (role ?? "").lowercased()
        let lowerSubrole = (subrole ?? "").lowercased()

        if lowerRole.contains("video")
            || lowerSubrole.contains("video")
            || lowerRole.contains("media")
            || lowerSubrole.contains("media")
        {
            return .video
        }

        if let bundleIdentifier {
            if videoAppBundleIDs.contains(bundleIdentifier) {
                return .video
            }
            if browserBundlePrefixes.contains(where: { bundleIdentifier.hasPrefix($0) }) {
                return .browser
            }
        }

        return .app
    }

    /// Returns the global Quartz (top-left origin) cursor position, using `CGEvent` directly
    /// and falling back to AppKit primary-screen Y-inversion if `CGEvent` is unavailable.
    @MainActor
    public static func currentCursorCGPoint() -> CGPoint? {
        if let cgPoint = CGEvent(source: nil)?.location {
            return cgPoint
        }
        guard let primaryScreen = NSScreen.screens.first else { return nil }
        let mouseCocoa = NSEvent.mouseLocation
        return CGPoint(
            x: mouseCocoa.x,
            y: primaryScreen.frame.height - mouseCocoa.y
        )
    }

    /// Tier 1: Attempts instant Accessibility text extraction at the current mouse pointer.
    /// Returns `nil` when AX access is missing or the pointer is over a video/canvas/empty element
    /// so Tier 2 (ScreenCaptureKit + Vision OCR) takes over cleanly.
    @MainActor
    public static func captureAtCursor() -> CaptureResult? {
        guard isTrusted(prompt: false) else { return nil }
        guard let globalCGPoint = currentCursorCGPoint() else { return nil }

        let systemWide = AXUIElementCreateSystemWide()
        var hitElement: AXUIElement?
        var hitError = AXUIElementCopyElementAtPosition(
            systemWide,
            Float(globalCGPoint.x),
            Float(globalCGPoint.y),
            &hitElement
        )
        guard hitError == .success, var element = hitElement else {
            return nil
        }

        if enableManualAccessibilityIfNeeded(for: element) {
            var retriedElement: AXUIElement?
            hitError = AXUIElementCopyElementAtPosition(
                systemWide,
                Float(globalCGPoint.x),
                Float(globalCGPoint.y),
                &retriedElement
            )
            if hitError == .success, let retriedElement {
                element = retriedElement
            }
        }

        guard let targetElement = resolveTextElement(startingAt: element, point: globalCGPoint) else {
            return nil
        }

        let role = copyStringAttribute(targetElement, attribute: kAXRoleAttribute as CFString)
        let subrole = copyStringAttribute(targetElement, attribute: kAXSubroleAttribute as CFString)

        if shouldSkipElementForOCR(role: role, subrole: subrole) {
            return nil
        }

        let bundleID = owningBundleIdentifier(for: targetElement)
        let contextType = detectContextType(bundleIdentifier: bundleID, role: role, subrole: subrole)

        guard let fullText = copyElementText(targetElement),
              !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }

        // 1. Exact parameterized range lookup (`AXRangeForPosition`)
        if let range = copyRangeForPosition(targetElement, point: globalCGPoint),
           let extracted = TextGeometry.extractWordAndSentence(in: fullText, at: range.location)
        {
            return CaptureResult(
                word: extracted.word,
                contextSentence: extracted.sentence,
                contextType: contextType,
                tier: .accessibility,
                confidence: 1.0
            )
        }

        // 2. Per-word bounds hit-testing (`AXBoundsForRange`)
        if let extracted = extractWordViaBoundsForRange(targetElement, text: fullText, point: globalCGPoint) {
            return CaptureResult(
                word: extracted.word,
                contextSentence: extracted.sentence,
                contextType: contextType,
                tier: .accessibility,
                confidence: 0.95
            )
        }

        // 3. Static label fallback (single-word or frame-proportional multi-word label)
        let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 160, !trimmed.contains("\n") else {
            return nil
        }

        let ranges = TextGeometry.wordRanges(in: trimmed)
        if ranges.count == 1 {
            let word = TextGeometry.cleanWord(String(trimmed[ranges[0]]))
            guard !word.isEmpty else { return nil }
            return CaptureResult(
                word: word,
                contextSentence: trimmed,
                contextType: contextType,
                tier: .accessibility,
                confidence: 0.9
            )
        }

        if ranges.count > 1,
           let frame = copyFrame(targetElement),
           frame.width > 4,
           frame.insetBy(dx: -8, dy: -12).contains(globalCGPoint)
        {
            let estimatedWidth = CGFloat(trimmed.count) * max(7.0, min(14.0, frame.height * 0.52))
            if frame.width <= estimatedWidth * 1.5 {
                let fraction = Double((globalCGPoint.x - frame.minX) / frame.width)
                if let extracted = TextGeometry.extractWordByHorizontalFraction(in: trimmed, fraction: fraction) {
                    return CaptureResult(
                        word: extracted.word,
                        contextSentence: extracted.sentence,
                        contextType: contextType,
                        tier: .accessibility,
                        confidence: 0.78
                    )
                }
            } else {
                // Stretched row label: reject blank space past the estimated text end.
                guard globalCGPoint.x <= frame.minX + estimatedWidth * 1.35 else {
                    return nil
                }
                if !ScreenCaptureService.hasPermission() {
                    let effectiveWidth = max(16.0, min(frame.width, estimatedWidth))
                    let fraction = Double((globalCGPoint.x - frame.minX) / effectiveWidth)
                    if let extracted = TextGeometry.extractWordByHorizontalFraction(in: trimmed, fraction: fraction) {
                        return CaptureResult(
                            word: extracted.word,
                            contextSentence: extracted.sentence,
                            contextType: contextType,
                            tier: .accessibility,
                            confidence: 0.72
                        )
                    }
                }
                // When OCR permission is available, let Tier 2 resolve pixel-exact word coordinates.
                return nil
            }
        }

        return nil
    }

    /// Tier 3: Fallback using the currently focused UI element's selected text (`AXSelectedTextAttribute`).
    @MainActor
    public static func captureSelectedText() -> CaptureResult? {
        guard isTrusted(prompt: false) else { return nil }

        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let focusErr = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard focusErr == .success, let focusedRaw = focusedRef else {
            return nil
        }
        guard CFGetTypeID(focusedRaw) == AXUIElementGetTypeID() else {
            return nil
        }
        let focused = unsafeDowncast(focusedRaw, to: AXUIElement.self)

        guard let selected = copyStringAttribute(focused, attribute: kAXSelectedTextAttribute as CFString)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !selected.isEmpty
        else {
            return nil
        }

        let cleanedWord = TextGeometry.cleanWord(selected)
        guard !cleanedWord.isEmpty else { return nil }

        let role = copyStringAttribute(focused, attribute: kAXRoleAttribute as CFString)
        let subrole = copyStringAttribute(focused, attribute: kAXSubroleAttribute as CFString)
        let bundleID = owningBundleIdentifier(for: focused)
        let contextType = detectContextType(bundleIdentifier: bundleID, role: role, subrole: subrole)

        var sentence = selected
        if let fullText = copyElementText(focused),
           let selectedRange = copyCFRangeAttribute(focused, attribute: kAXSelectedTextRangeAttribute as CFString),
           let extracted = TextGeometry.extractWordAndSentence(in: fullText, at: selectedRange.location)
        {
            sentence = extracted.sentence
        }

        return CaptureResult(
            word: cleanedWord,
            contextSentence: sentence,
            contextType: contextType,
            tier: .selection,
            confidence: 1.0
        )
    }

    // MARK: - Private AX Helpers

    private static func shouldSkipElementForOCR(role: String?, subrole: String?) -> Bool {
        let lowerRole = (role ?? "").lowercased()
        let lowerSubrole = (subrole ?? "").lowercased()
        let skippedKeywords = ["video", "canvas", "image", "avplayer", "media"]
        return skippedKeywords.contains { lowerRole.contains($0) || lowerSubrole.contains($0) }
    }

    private static func owningBundleIdentifier(for element: AXUIElement) -> String? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid != 0 else {
            return nil
        }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    private static func copyStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let str = value as? String
        else {
            return nil
        }
        return str
    }

    private static func copyElementText(_ element: AXUIElement) -> String? {
        if let value = copyStringAttribute(element, attribute: kAXValueAttribute as CFString), !value.isEmpty {
            return value
        }
        if let title = copyStringAttribute(element, attribute: kAXTitleAttribute as CFString), !title.isEmpty {
            return title
        }
        if let desc = copyStringAttribute(element, attribute: kAXDescriptionAttribute as CFString), !desc.isEmpty {
            return desc
        }
        return nil
    }

    private static func copyCFRangeAttribute(_ element: AXUIElement, attribute: CFString) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let raw = value,
              CFGetTypeID(raw) == AXValueGetTypeID()
        else {
            return nil
        }
        let axValue = unsafeDowncast(raw, to: AXValue.self)
        guard AXValueGetType(axValue) == .cfRange else {
            return nil
        }
        var range = CFRange()
        guard AXValueGetValue(axValue, .cfRange, &range) else {
            return nil
        }
        return range
    }

    private static func copyRangeForPosition(_ element: AXUIElement, point: CGPoint) -> CFRange? {
        var mutablePoint = point
        guard let pointAXValue = AXValueCreate(.cgPoint, &mutablePoint) else {
            return nil
        }
        var result: CFTypeRef?
        let err = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXRangeForPositionParameterizedAttribute as CFString,
            pointAXValue,
            &result
        )
        guard err == .success,
              let raw = result,
              CFGetTypeID(raw) == AXValueGetTypeID()
        else {
            return nil
        }
        let axValue = unsafeDowncast(raw, to: AXValue.self)
        guard AXValueGetType(axValue) == .cfRange else {
            return nil
        }
        var range = CFRange()
        guard AXValueGetValue(axValue, .cfRange, &range) else {
            return nil
        }
        return range
    }

    @MainActor
    private static func enableManualAccessibilityIfNeeded(for element: AXUIElement) -> Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid != 0, !enhancedPids.contains(pid) else {
            return false
        }

        let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        let isBrowser = bundleID.map { id in browserBundlePrefixes.contains(where: { id.hasPrefix($0) }) } ?? false
        let role = copyStringAttribute(element, attribute: kAXRoleAttribute as CFString) ?? ""
        let hasText = !(copyElementText(element)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let isEmptyContainer = !hasText && emptyContainerRolesForAXOptIn.contains(role)

        guard isBrowser || isEmptyContainer else {
            return false
        }

        enhancedPids.insert(pid)
        let appElement = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        return true
    }

    private static func copyFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
           AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let rawPos = posRef, CFGetTypeID(rawPos) == AXValueGetTypeID(),
           let rawSize = sizeRef, CFGetTypeID(rawSize) == AXValueGetTypeID()
        {
            let posAX = unsafeDowncast(rawPos, to: AXValue.self)
            let sizeAX = unsafeDowncast(rawSize, to: AXValue.self)
            if AXValueGetType(posAX) == .cgPoint, AXValueGetType(sizeAX) == .cgSize {
                var origin = CGPoint.zero
                var size = CGSize.zero
                if AXValueGetValue(posAX, .cgPoint, &origin),
                   AXValueGetValue(sizeAX, .cgSize, &size),
                   size.width > 0, size.height > 0
                {
                    return CGRect(origin: origin, size: size)
                }
            }
        }

        var frameRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXFrame" as CFString, &frameRef) == .success,
              let rawFrame = frameRef,
              CFGetTypeID(rawFrame) == AXValueGetTypeID()
        else {
            return nil
        }
        let frameAX = unsafeDowncast(rawFrame, to: AXValue.self)
        guard AXValueGetType(frameAX) == .cgRect else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(frameAX, .cgRect, &rect) && rect.width > 0 && rect.height > 0 ? rect : nil
    }

    private static func copyChildren(_ element: AXUIElement, limit: Int = 40) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let array = value as? [AnyObject]
        else {
            return []
        }
        var result: [AXUIElement] = []
        result.reserveCapacity(min(limit, array.count))
        for item in array {
            if result.count >= limit { break }
            if CFGetTypeID(item) == AXUIElementGetTypeID() {
                result.append(unsafeDowncast(item, to: AXUIElement.self))
            }
        }
        return result
    }

    private static func resolveTextElement(
        startingAt element: AXUIElement,
        point: CGPoint,
        depth: Int = 0
    ) -> AXUIElement? {
        let role = copyStringAttribute(element, attribute: kAXRoleAttribute as CFString)
        let subrole = copyStringAttribute(element, attribute: kAXSubroleAttribute as CFString)
        if shouldSkipElementForOCR(role: role, subrole: subrole) {
            return nil
        }

        if depth < 4 {
            let children = copyChildren(element, limit: 40)

            // Pass 1: deepest descendant whose frame (padded 4pt) contains `point` and holds text.
            for child in children {
                guard let frame = copyFrame(child),
                      frame.insetBy(dx: -4, dy: -4).contains(point),
                      let resolved = resolveTextElement(startingAt: child, point: point, depth: depth + 1)
                else {
                    continue
                }
                return resolved
            }

            // Pass 2: text-bearing child overlapping `point.y ± 6` and within 12pt horizontally.
            var bestChild: AXUIElement?
            var bestHorizontalDist = CGFloat.infinity
            for child in children {
                let childRole = copyStringAttribute(child, attribute: kAXRoleAttribute as CFString)
                let childSubrole = copyStringAttribute(child, attribute: kAXSubroleAttribute as CFString)
                guard !shouldSkipElementForOCR(role: childRole, subrole: childSubrole),
                      let frame = copyFrame(child),
                      point.y >= frame.minY - 6, point.y <= frame.maxY + 6,
                      let text = copyElementText(child),
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else {
                    continue
                }
                let dx = max(0, max(frame.minX - point.x, point.x - frame.maxX))
                if dx <= 12, dx < bestHorizontalDist {
                    bestHorizontalDist = dx
                    bestChild = child
                }
            }
            if let bestChild {
                return bestChild
            }
        }

        if let text = copyElementText(element),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return element
        }
        return nil
    }

    private static func copyBoundsForRange(_ element: AXUIElement, range: CFRange) -> CGRect? {
        var mutableRange = range
        guard let rangeAXValue = AXValueCreate(.cfRange, &mutableRange) else {
            return nil
        }
        var result: CFTypeRef?
        let err = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeAXValue,
            &result
        )
        guard err == .success,
              let raw = result,
              CFGetTypeID(raw) == AXValueGetTypeID()
        else {
            return nil
        }
        let axValue = unsafeDowncast(raw, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgRect else {
            return nil
        }
        var rect = CGRect.zero
        guard AXValueGetValue(axValue, .cgRect, &rect), rect.width > 0, rect.height > 0 else {
            return nil
        }
        return rect
    }

    private static func extractWordViaBoundsForRange(
        _ element: AXUIElement,
        text: String,
        point: CGPoint
    ) -> (word: String, sentence: String)? {
        guard !text.isEmpty, copyBoundsForRange(element, range: CFRange(location: 0, length: 1)) != nil else {
            return nil
        }

        let ranges = TextGeometry.wordRanges(in: text).prefix(120)
        var bestContaining: (utf16Start: Int, centerDist: CGFloat)?
        var bestNearby: (utf16Start: Int, edgeDist: CGFloat)?

        for range in ranges {
            let utf16Start = text.utf16.distance(from: text.startIndex, to: range.lowerBound)
            let utf16Len = text.utf16.distance(from: range.lowerBound, to: range.upperBound)
            guard utf16Len > 0,
                  let bounds = copyBoundsForRange(element, range: CFRange(location: utf16Start, length: utf16Len))
            else {
                continue
            }

            if bounds.insetBy(dx: -4, dy: -4).contains(point) {
                let centerDist = hypot(point.x - bounds.midX, point.y - bounds.midY)
                if bestContaining == nil || centerDist < bestContaining!.centerDist {
                    bestContaining = (utf16Start, centerDist)
                }
            } else {
                let dx = max(0, max(bounds.minX - point.x, point.x - bounds.maxX))
                let dy = max(0, max(bounds.minY - point.y, point.y - bounds.maxY))
                let edgeDist = hypot(dx, dy)
                if edgeDist <= 16, bestNearby == nil || edgeDist < bestNearby!.edgeDist {
                    bestNearby = (utf16Start, edgeDist)
                }
            }
        }

        guard let matchedStart = bestContaining?.utf16Start ?? bestNearby?.utf16Start else {
            return nil
        }
        return TextGeometry.extractWordAndSentence(in: text, at: matchedStart)
    }
}
#endif
