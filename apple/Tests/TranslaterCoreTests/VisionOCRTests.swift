#if os(macOS)
import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import TranslaterCore

@Suite("Vision OCR & macOS Capture Helpers")
struct VisionOCRTests {
    @Test("Real Apple Vision OCR recognizes target word and sentence in single-line subtitle frame")
    func singleLineSubtitleOCR() throws {
        let fixture = try SubtitleFixtureRenderer.render(
            text: "I can't believe he pulled it off!",
            targetWord: "pulled",
            width: 1280,
            height: 320
        )

        let result = try VisionOCRCapture.recognizeWord(
            in: fixture.image,
            cursorNormalizedTopLeft: fixture.cursorNormalizedTopLeft,
            contextType: .video
        )

        let unwrapped = try #require(result)
        #expect(unwrapped.word.lowercased() == "pulled")
        #expect(unwrapped.tier == .visionOCR)
        #expect(unwrapped.contextType == .video)
        #expect(unwrapped.contextSentence.lowercased().contains("believe"))
        #expect(unwrapped.contextSentence.lowercased().contains("pulled"))
        #expect(unwrapped.contextSentence.lowercased().contains("off"))
    }

    @Test("Real Apple Vision OCR recognizes target word and joins two-line subtitle sentence")
    func twoLineSubtitleOCR() throws {
        let fixture = try SubtitleFixtureRenderer.render(
            text: "The situation looks grim,\nbut we can still pull it off!",
            targetWord: "grim",
            width: 1280,
            height: 320
        )

        let result = try VisionOCRCapture.recognizeWord(
            in: fixture.image,
            cursorNormalizedTopLeft: fixture.cursorNormalizedTopLeft,
            contextType: .video
        )

        let unwrapped = try #require(result)
        #expect(unwrapped.word.lowercased() == "grim")
        #expect(unwrapped.tier == .visionOCR)
        #expect(unwrapped.contextSentence.lowercased().contains("situation"))
        #expect(unwrapped.contextSentence.lowercased().contains("grim"))
        #expect(unwrapped.contextSentence.lowercased().contains("pull"))
    }

    @Test("Real Apple Vision OCR falls back cleanly for wide 66-char technical subtitles")
    func wideSubtitleOCR() throws {
        let fixture = try SubtitleFixtureRenderer.render(
            text: "The kernel scheduler preempts threads after their quantum expires.",
            targetWord: "preempts",
            width: 1280,
            height: 320
        )

        let result = try VisionOCRCapture.recognizeWord(
            in: fixture.image,
            cursorNormalizedTopLeft: fixture.cursorNormalizedTopLeft,
            contextType: .video
        )

        let unwrapped = try #require(result)
        #expect(unwrapped.word.lowercased() == "preempts")
        #expect(unwrapped.tier == .visionOCR)
        let lower = unwrapped.contextSentence.lowercased()
        #expect(lower.contains("kernel"))
        #expect(lower.contains("scheduler"))
        #expect(lower.contains("preempts"))
        #expect(lower.contains("quantum"))
        #expect(lower.contains("expires"))
    }

    @Test("ScreenCaptureService computeCropRect converts Cocoa coords, offsets displays, and clamps edges")
    func screenCropCoordinateMath() {
        // Primary display 1440x900 (top-left origin 0,0)
        // Mouse near center (720, 450 in Cocoa -> 720, 450 in CG)
        let primaryFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let centerCrop = ScreenCaptureService.computeCropRect(
            mouseCocoa: CGPoint(x: 720, y: 450),
            primaryScreenHeight: 900,
            displayFrameCG: primaryFrame,
            bandWidth: 960,
            bandHeight: 280
        )
        #expect(centerCrop.localSourceRect == CGRect(x: 240, y: 310, width: 960, height: 280))
        #expect(abs(centerCrop.cursorNormalizedTopLeft.x - 0.5) < 1e-6)
        #expect(abs(centerCrop.cursorNormalizedTopLeft.y - 0.5) < 1e-6)

        // Mouse near top-left corner in Cocoa (x=40, y=880 -> CG y=20)
        let clampedCrop = ScreenCaptureService.computeCropRect(
            mouseCocoa: CGPoint(x: 40, y: 880),
            primaryScreenHeight: 900,
            displayFrameCG: primaryFrame,
            bandWidth: 960,
            bandHeight: 280
        )
        #expect(clampedCrop.localSourceRect == CGRect(x: 0, y: 0, width: 960, height: 280))
        #expect(abs(clampedCrop.cursorNormalizedTopLeft.x - (40.0 / 960.0)) < 1e-6)
        #expect(abs(clampedCrop.cursorNormalizedTopLeft.y - (20.0 / 280.0)) < 1e-6)

        // Secondary display to the right at x=1440, y=0, size 1920x1080
        let secondaryFrame = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let secondaryCrop = ScreenCaptureService.computeCropRect(
            mouseCocoa: CGPoint(x: 2400, y: 400), // CG y = 900 - 400 = 500
            primaryScreenHeight: 900,
            displayFrameCG: secondaryFrame,
            bandWidth: 960,
            bandHeight: 280
        )
        // localX = 2400 - 1440 = 960 -> originX = 960 - 480 = 480
        // localY = 500 - 0 = 500 -> originY = 500 - 140 = 360
        #expect(secondaryCrop.localSourceRect == CGRect(x: 480, y: 360, width: 960, height: 280))
        #expect(abs(secondaryCrop.cursorNormalizedTopLeft.x - 0.5) < 1e-6)
        #expect(abs(secondaryCrop.cursorNormalizedTopLeft.y - 0.5) < 1e-6)
    }

    @Test("HotkeyDescriptor parses symbolic and textual shortcuts")
    func hotkeyParsing() {
        let optSpace = HotkeyDescriptor.parse("Option+Space")
        #expect(optSpace != nil)
        #expect(optSpace?.canonicalString == "Option+Space")
        #expect(HotkeyDescriptor.parse("⌥Space") == optSpace)

        let cmdShiftT = HotkeyDescriptor.parse("Command+Shift+T")
        #expect(cmdShiftT != nil)
        #expect(cmdShiftT?.canonicalString == "Shift+Command+T")
        #expect(HotkeyDescriptor.parse("⌘⇧T") == cmdShiftT)

        // Missing modifier or unknown key rejected
        #expect(HotkeyDescriptor.parse("Space") == nil)
        #expect(HotkeyDescriptor.parse("Command+UnknownKey") == nil)
    }

    @Test("Multi-stage Vision OCR reads small 13pt dark-mode UI rows, splits slashes, and reports near misses")
    func smallDarkModeUIRowsOCR() throws {
        let fixture = try renderDarkModeUIFixture(
            rows: [
                "Google Drive",
                "RealVNC Connect",
                "T3 Code (Beta)",
                "Narozky.mp4",
                "ed/bazos",
            ],
            width: 1920,
            height: 560,
            scale: 2.0
        )
        let canvasPoints = CGSize(width: 960, height: 280)

        let drivePoint = try #require(fixture.wordCenters["Drive"])
        let driveOut = try VisionOCRCapture.recognizeDetailed(
            in: fixture.image,
            cursorNormalizedTopLeft: drivePoint,
            canvasSizePoints: canvasPoints,
            contextType: .ocr,
            enableTightUpscaleFallback: true
        )
        #expect(driveOut.result?.word == "Drive")

        let connectPoint = try #require(fixture.wordCenters["Connect"])
        let connectOut = try VisionOCRCapture.recognizeDetailed(
            in: fixture.image,
            cursorNormalizedTopLeft: connectPoint,
            canvasSizePoints: canvasPoints,
            contextType: .ocr,
            enableTightUpscaleFallback: true
        )
        #expect(connectOut.result?.word == "Connect")

        let bazosPoint = try #require(fixture.wordCenters["bazos"])
        let bazosOut = try VisionOCRCapture.recognizeDetailed(
            in: fixture.image,
            cursorNormalizedTopLeft: bazosPoint,
            canvasSizePoints: canvasPoints,
            contextType: .ocr,
            enableTightUpscaleFallback: true
        )
        #expect(bazosOut.result?.word == "bazos")

        // Point 50pt to the right of `Connect` on the same row: expect near-miss with nearby chips.
        let nearMissPoint = NormalizedPoint(
            x: min(0.98, connectPoint.x + 50.0 / 960.0 + (fixture.wordHalfWidths["Connect"] ?? 0.03)),
            y: connectPoint.y
        )
        let missOut = try VisionOCRCapture.recognizeDetailed(
            in: fixture.image,
            cursorNormalizedTopLeft: nearMissPoint,
            canvasSizePoints: canvasPoints,
            contextType: .ocr,
            enableTightUpscaleFallback: true
        )
        #expect(missOut.result == nil)
        #expect(!missOut.nearbyCandidates.isEmpty)
        let candidateWords = Set(missOut.nearbyCandidates.map { $0.word.lowercased() })
        #expect(candidateWords.contains("realvnc") || candidateWords.contains("connect"))
    }

    private struct DarkModeUIFixture {
        let image: CGImage
        let wordCenters: [String: NormalizedPoint]
        let wordHalfWidths: [String: Double]
    }

    private func renderDarkModeUIFixture(
        rows: [String],
        width: Int,
        height: Int,
        scale: CGFloat
    ) throws -> DarkModeUIFixture {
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
            throw CaptureError.invalidImage("Could not allocate dark-mode fixture bitmap context.")
        }

        // macOS dark-mode System Settings surface (#1C1C1E)
        ctx.setFillColor(CGColor(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let fontSize: CGFloat = 13.0 * scale
        let font = CTFontCreateWithName("HelveticaNeue" as CFString, fontSize, nil)
        let textColor = CGColor(red: 0xE5 / 255.0, green: 0xE5 / 255.0, blue: 0xEA / 255.0, alpha: 1.0)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): textColor,
        ]

        let rowStep: CGFloat = 46.0 * scale
        let originX: CGFloat = 120.0 * scale
        var baselineY = CGFloat(height) - 56.0 * scale
        var wordCenters: [String: NormalizedPoint] = [:]
        var wordHalfWidths: [String: Double] = [:]

        for row in rows {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: row, attributes: attrs))
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)

            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: originX, y: baselineY)
            CTLineDraw(line, ctx)

            row.enumerateSubstrings(in: row.startIndex..<row.endIndex, options: [.byWords]) { sub, range, _, _ in
                guard let sub else { return }
                let utf16Start = row.utf16.distance(from: row.startIndex, to: range.lowerBound)
                let utf16End = row.utf16.distance(from: row.startIndex, to: range.upperBound)
                let startX = originX + CTLineGetOffsetForStringIndex(line, utf16Start, nil)
                let endX = originX + CTLineGetOffsetForStringIndex(line, utf16End, nil)
                let centerX = (startX + endX) * 0.5
                let centerYCG = baselineY + (ascent - descent) * 0.45
                let centerYTopLeft = CGFloat(height) - centerYCG
                wordCenters[sub] = NormalizedPoint(
                    x: Double(centerX) / Double(width),
                    y: Double(centerYTopLeft) / Double(height)
                )
                wordHalfWidths[sub] = Double(endX - startX) * 0.5 / Double(width)
            }

            baselineY -= rowStep
        }

        guard let image = ctx.makeImage() else {
            throw CaptureError.invalidImage("Could not create CGImage for dark-mode fixture.")
        }
        return DarkModeUIFixture(image: image, wordCenters: wordCenters, wordHalfWidths: wordHalfWidths)
    }
}
#endif
