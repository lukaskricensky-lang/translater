#if os(macOS)
import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct RenderedSubtitleFixture: Sendable {
    public let image: CGImage
    public let width: Int
    public let height: Int
    public let targetWord: String
    public let cursorNormalizedTopLeft: NormalizedPoint
    public let cursorPixel: NormalizedPoint

    public init(
        image: CGImage,
        width: Int,
        height: Int,
        targetWord: String,
        cursorNormalizedTopLeft: NormalizedPoint,
        cursorPixel: NormalizedPoint
    ) {
        self.image = image
        self.width = width
        self.height = height
        self.targetWord = targetWord
        self.cursorNormalizedTopLeft = cursorNormalizedTopLeft
        self.cursorPixel = cursorPixel
    }
}

public enum SubtitleFixtureRenderer {
    public static func render(
        text: String,
        targetWord: String,
        width: Int = 1280,
        height: Int = 320
    ) throws -> RenderedSubtitleFixture {
        guard width >= 120, height >= 80 else {
            throw CaptureError.invalidImage("Fixture dimensions must be at least 120x80.")
        }

        let lines = text
            .replacingOccurrences(of: "\\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

        guard !lines.isEmpty else {
            throw CaptureError.invalidImage("Subtitle text cannot be empty.")
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw CaptureError.invalidImage("Failed to allocate CoreGraphics bitmap context.")
        }

        // Draw dark cinema/video-frame background gradient
        let bgColors = [
            CGColor(red: 0.08, green: 0.10, blue: 0.14, alpha: 1.0),
            CGColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1.0),
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: CGFloat(height)),
                end: CGPoint(x: 0, y: 0),
                options: []
            )
        } else {
            ctx.setFillColor(CGColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }

        // Size font so the widest line fits comfortably inside horizontal padding
        let maxTextWidth = CGFloat(width) * 0.84
        var fontSize: CGFloat = 44
        var ctFont = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, fontSize, nil)
        var ctLines = makeCTLines(lines: lines, font: ctFont)
        var widestLineWidth = ctLines.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 0

        while widestLineWidth > maxTextWidth && fontSize > 18 {
            fontSize -= 2
            ctFont = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, fontSize, nil)
            ctLines = makeCTLines(lines: lines, font: ctFont)
            widestLineWidth = ctLines.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 0
        }

        struct LineMetrics {
            let line: CTLine
            let text: String
            let width: CGFloat
            let ascent: CGFloat
            let descent: CGFloat
        }

        let metrics: [LineMetrics] = zip(lines, ctLines).map { text, ctLine in
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let lineWidth = CTLineGetTypographicBounds(ctLine, &ascent, &descent, nil)
            return LineMetrics(line: ctLine, text: text, width: lineWidth, ascent: ascent, descent: descent)
        }

        let lineSpacing: CGFloat = fontSize * 0.34
        let totalTextHeight = metrics.reduce(CGFloat(0)) { $0 + $1.ascent + $1.descent }
            + CGFloat(max(0, metrics.count - 1)) * lineSpacing

        // Draw subtle Netflix/YouTube-style dark rounded pill behind subtitle block
        let pillPadX: CGFloat = 28
        let pillPadY: CGFloat = 18
        let pillWidth = min(CGFloat(width) - 24, widestLineWidth + pillPadX * 2)
        let pillHeight = min(CGFloat(height) - 20, totalTextHeight + pillPadY * 2)
        let pillRect = CGRect(
            x: (CGFloat(width) - pillWidth) * 0.5,
            y: (CGFloat(height) - pillHeight) * 0.5,
            width: pillWidth,
            height: pillHeight
        )
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.72))
        ctx.addPath(pillPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Draw each line centered horizontally and vertically in CG bottom-left coordinates
        let blockTopCG = (CGFloat(height) + totalTextHeight) * 0.5
        var currentBaselineY = blockTopCG

        var matchedPixelCenterTopLeft: NormalizedPoint?

        for item in metrics {
            currentBaselineY -= item.ascent
            let lineOriginX = (CGFloat(width) - item.width) * 0.5

            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.setShadow(
                offset: CGSize(width: 0, height: -2),
                blur: 4,
                color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.85)
            )
            ctx.textPosition = CGPoint(x: lineOriginX, y: currentBaselineY)
            CTLineDraw(item.line, ctx)
            ctx.restoreGState()

            if matchedPixelCenterTopLeft == nil,
               let range = findTargetWordRange(targetWord, in: item.text)
            {
                let utf16Start = item.text.utf16.distance(from: item.text.startIndex, to: range.lowerBound)
                let utf16End = item.text.utf16.distance(from: item.text.startIndex, to: range.upperBound)

                let startOffset = CTLineGetOffsetForStringIndex(item.line, utf16Start, nil)
                let endOffset = CTLineGetOffsetForStringIndex(item.line, utf16End, nil)

                let wordCenterX = lineOriginX + (startOffset + endOffset) * 0.5
                let wordCenterYCG = currentBaselineY + (item.ascent - item.descent) * 0.45
                let wordCenterYTopLeft = CGFloat(height) - wordCenterYCG

                matchedPixelCenterTopLeft = NormalizedPoint(
                    x: Double(wordCenterX),
                    y: Double(wordCenterYTopLeft)
                )
            }

            currentBaselineY -= (item.descent + lineSpacing)
        }

        guard let cursorPixel = matchedPixelCenterTopLeft else {
            throw CaptureError.invalidImage("Target word '\(targetWord)' was not found in subtitle text.")
        }

        guard let cgImage = ctx.makeImage() else {
            throw CaptureError.invalidImage("Failed to create CGImage from rendered context.")
        }

        let norm = NormalizedPoint(
            x: cursorPixel.x / Double(width),
            y: cursorPixel.y / Double(height)
        )

        return RenderedSubtitleFixture(
            image: cgImage,
            width: width,
            height: height,
            targetWord: targetWord,
            cursorNormalizedTopLeft: norm,
            cursorPixel: cursorPixel
        )
    }

    public static func savePNG(_ image: CGImage, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw CaptureError.invalidImage("Could not create PNG destination at \(url.path).")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw CaptureError.invalidImage("Failed to write PNG to \(url.path).")
        }
    }

    public static func loadPNG(from url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw CaptureError.invalidImage("Could not decode PNG image at \(url.path).")
        }
        return image
    }

    // MARK: - Private Helpers

    private static func makeCTLines(lines: [String], font: CTFont) -> [CTLine] {
        let color = CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): color,
        ]
        return lines.map { line in
            let attr = NSAttributedString(string: line, attributes: attrs)
            return CTLineCreateWithAttributedString(attr)
        }
    }

    private static func findTargetWordRange(_ targetWord: String, in line: String) -> Range<String.Index>? {
        let cleanedTarget = TextGeometry.cleanWord(targetWord).lowercased()
        guard !cleanedTarget.isEmpty else { return nil }

        var wordMatch: Range<String.Index>?
        line.enumerateSubstrings(in: line.startIndex..<line.endIndex, options: [.byWords]) { sub, range, _, stop in
            guard let sub else { return }
            if TextGeometry.cleanWord(sub).lowercased() == cleanedTarget {
                wordMatch = range
                stop = true
            }
        }
        if let wordMatch {
            return wordMatch
        }

        return line.range(of: targetWord, options: [.caseInsensitive])
    }
}
#endif
