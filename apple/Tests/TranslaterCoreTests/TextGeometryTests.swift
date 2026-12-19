import CoreGraphics
import Testing
@testable import TranslaterCore

@Suite("TextGeometry Tests")
struct TextGeometryTests {
    @Test("Vision bottom-left rects convert cleanly to top-left normalized rects")
    func visionToTopLeftConversion() {
        let bottomLeft = CGRect(x: 0.25, y: 0.10, width: 0.30, height: 0.15)
        let topLeft = TextGeometry.visionToTopLeft(bottomLeft)

        #expect(abs(topLeft.x - 0.25) < 1e-6)
        #expect(abs(topLeft.y - 0.75) < 1e-6)
        #expect(abs(topLeft.width - 0.30) < 1e-6)
        #expect(abs(topLeft.height - 0.15) < 1e-6)

        // Bottom-left (0,0,1,1) -> Top-left (0,0,1,1)
        let full = TextGeometry.visionToTopLeft(CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(abs(full.x) < 1e-6)
        #expect(abs(full.y) < 1e-6)
        #expect(abs(full.width - 1.0) < 1e-6)
        #expect(abs(full.height - 1.0) < 1e-6)
    }

    @Test("pickWord handles exact containment, edge padding, anisotropic line preference, and maxDistance")
    func pickWordSelection() {
        let line1Words = [
            WordBox(text: "The", rect: NormalizedRect(x: 0.10, y: 0.30, width: 0.08, height: 0.08)),
            WordBox(text: "situation", rect: NormalizedRect(x: 0.20, y: 0.30, width: 0.16, height: 0.08)),
            WordBox(text: "looks", rect: NormalizedRect(x: 0.38, y: 0.30, width: 0.10, height: 0.08)),
            WordBox(text: "grim,", rect: NormalizedRect(x: 0.50, y: 0.30, width: 0.09, height: 0.08)),
        ]
        let line2Words = [
            WordBox(text: "but", rect: NormalizedRect(x: 0.22, y: 0.41, width: 0.07, height: 0.08)),
            WordBox(text: "manageable.", rect: NormalizedRect(x: 0.31, y: 0.41, width: 0.22, height: 0.08)),
        ]
        let allBoxes = line1Words + line2Words

        // Exact hit
        let exact = TextGeometry.pickWord(at: NormalizedPoint(x: 0.54, y: 0.34), in: allBoxes)
        #expect(exact?.text == "grim,")

        // Tiny 0.003 edge padding hit
        let padded = TextGeometry.pickWord(at: NormalizedPoint(x: 0.197, y: 0.34), in: allBoxes)
        #expect(padded?.text == "situation")

        // Anisotropic line preference:
        // Cursor at (0.24, 0.43):
        // sameLine: dx = 0.04, dy = 0 -> Euclidean = 0.04, weighted^2 = 0.0016
        // otherLine: dx = 0.0, dy = 0.03 -> Euclidean = 0.03, weighted^2 = (0.09)^2 = 0.0081
        let tradeOffBoxes = [
            WordBox(text: "sameLine", rect: NormalizedRect(x: 0.10, y: 0.40, width: 0.10, height: 0.06)),
            WordBox(text: "otherLine", rect: NormalizedRect(x: 0.23, y: 0.46, width: 0.10, height: 0.06)),
        ]
        let preferred = TextGeometry.pickWord(at: NormalizedPoint(x: 0.24, y: 0.43), in: tradeOffBoxes)
        #expect(preferred?.text == "sameLine")

        // Beyond maxDistance returns nil
        let tooFar = TextGeometry.pickWord(at: NormalizedPoint(x: 0.90, y: 0.90), in: allBoxes, maxDistance: 0.08)
        #expect(tooFar == nil)
    }

    @Test("extractSubtitleSentence merges two-line subtitles and excludes distant headers")
    func multiLineSubtitleAssembly() {
        let header = [
            WordBox(text: "CHANNEL", rect: NormalizedRect(x: 0.80, y: 0.05, width: 0.08, height: 0.04)),
            WordBox(text: "HD", rect: NormalizedRect(x: 0.90, y: 0.05, width: 0.04, height: 0.04)),
        ]
        let line1 = [
            WordBox(text: "I", rect: NormalizedRect(x: 0.20, y: 0.68, width: 0.02, height: 0.06)),
            WordBox(text: "can't", rect: NormalizedRect(x: 0.23, y: 0.68, width: 0.07, height: 0.06)),
            WordBox(text: "believe", rect: NormalizedRect(x: 0.31, y: 0.68, width: 0.10, height: 0.06)),
            WordBox(text: "he", rect: NormalizedRect(x: 0.42, y: 0.68, width: 0.04, height: 0.06)),
        ]
        // Gap between line1 (maxY = 0.74) and line2 (minY = 0.77) is 0.03 <= 2 * 0.06
        let line2Target = WordBox(text: "pulled", rect: NormalizedRect(x: 0.24, y: 0.77, width: 0.09, height: 0.06))
        let line2 = [
            line2Target,
            WordBox(text: "it", rect: NormalizedRect(x: 0.34, y: 0.77, width: 0.03, height: 0.06)),
            WordBox(text: "off!", rect: NormalizedRect(x: 0.38, y: 0.77, width: 0.05, height: 0.06)),
        ]

        let sentence = TextGeometry.extractSubtitleSentence(boxes: header + line1 + line2, target: line2Target)
        #expect(sentence == "I can't believe he pulled it off!")
    }

    @Test("extractSubtitleSentence trims multi-sentence subtitle blocks without breaking contractions")
    func multiSentenceBoundaryTrimming() {
        let target = WordBox(text: "pulled", rect: NormalizedRect(x: 0.40, y: 0.50, width: 0.08, height: 0.05))
        let boxes = [
            WordBox(text: "Wait.", rect: NormalizedRect(x: 0.10, y: 0.50, width: 0.07, height: 0.05)),
            WordBox(text: "I", rect: NormalizedRect(x: 0.19, y: 0.50, width: 0.02, height: 0.05)),
            WordBox(text: "can't", rect: NormalizedRect(x: 0.22, y: 0.50, width: 0.07, height: 0.05)),
            WordBox(text: "believe", rect: NormalizedRect(x: 0.30, y: 0.50, width: 0.09, height: 0.05)),
            target,
            WordBox(text: "it", rect: NormalizedRect(x: 0.49, y: 0.50, width: 0.03, height: 0.05)),
            WordBox(text: "off!", rect: NormalizedRect(x: 0.53, y: 0.50, width: 0.05, height: 0.05)),
            WordBox(text: "Amazing", rect: NormalizedRect(x: 0.60, y: 0.50, width: 0.11, height: 0.05)),
            WordBox(text: "work.", rect: NormalizedRect(x: 0.72, y: 0.50, width: 0.08, height: 0.05)),
        ]

        let sentence = TextGeometry.extractSubtitleSentence(boxes: boxes, target: target)
        #expect(sentence == "I can't believe pulled it off!")
    }

    @Test("extractWordAndSentence handles contractions, Czech diacritics, and punctuation")
    func unicodeAndContractionExtraction() {
        let english = "Wait a second. I can't believe he pulled it off! Really?"
        let pulledRange = english.range(of: "pulled")!
        let pulledOffset = english.utf16.distance(from: english.startIndex, to: pulledRange.lowerBound) + 2

        let pulledResult = TextGeometry.extractWordAndSentence(in: english, at: pulledOffset)
        #expect(pulledResult?.word == "pulled")
        #expect(pulledResult?.sentence == "I can't believe he pulled it off!")

        let cantRange = english.range(of: "can't")!
        let cantOffset = english.utf16.distance(from: english.startIndex, to: cantRange.lowerBound) + 3
        let cantResult = TextGeometry.extractWordAndSentence(in: english, at: cantOffset)
        #expect(cantResult?.word == "can't")

        let czech = "První věta. Příliš žluťoučký kůň úpěl ďábelské ódy! Další věta."
        let kunRange = czech.range(of: "žluťoučký")!
        let kunOffset = czech.utf16.distance(from: czech.startIndex, to: kunRange.lowerBound) + 4
        let czechResult = TextGeometry.extractWordAndSentence(in: czech, at: kunOffset)
        #expect(czechResult?.word == "žluťoučký")
        #expect(czechResult?.sentence == "Příliš žluťoučký kůň úpěl ďábelské ódy!")

        // Pure whitespace returns nil
        let spaceRange = english.range(of: " ")!
        let spaceOffset = english.utf16.distance(from: english.startIndex, to: spaceRange.lowerBound)
        #expect(TextGeometry.extractWordAndSentence(in: english, at: spaceOffset) == nil)
        #expect(TextGeometry.extractWordAndSentence(in: english, at: -1) == nil)
        #expect(TextGeometry.extractWordAndSentence(in: english, at: english.utf16.count + 5) == nil)
    }

    @Test("cleanWord strips surrounding punctuation while keeping diacritics and internal apostrophes")
    func cleanWordNormalization() {
        #expect(TextGeometry.cleanWord("\"pulled!\"") == "pulled")
        #expect(TextGeometry.cleanWord("(can't),") == "can't")
        #expect(TextGeometry.cleanWord("žluťoučký...") == "žluťoučký")
        #expect(TextGeometry.cleanWord("...") == "")
    }

    @Test("pickWordInPoints uses true point padding, snap radius, and same-line preference on 960x280 canvas")
    func pickWordInPointsSelection() {
        let canvas = CGSize(width: 960, height: 280)
        // Line 1 at y = 100..118pt, line 2 at y = 132..150pt
        let line1 = WordBox(
            text: "RealVNC",
            rect: NormalizedRect(x: 100.0 / 960.0, y: 100.0 / 280.0, width: 80.0 / 960.0, height: 18.0 / 280.0)
        )
        let line1Right = WordBox(
            text: "Connect",
            rect: NormalizedRect(x: 188.0 / 960.0, y: 100.0 / 280.0, width: 70.0 / 960.0, height: 18.0 / 280.0)
        )
        let line2 = WordBox(
            text: "Translater",
            rect: NormalizedRect(x: 100.0 / 960.0, y: 132.0 / 280.0, width: 90.0 / 960.0, height: 18.0 / 280.0)
        )
        let boxes = [line1, line1Right, line2]

        // 4pt above `RealVNC` (within 6pt containment padding) -> distance is 4pt
        let padded = TextGeometry.pickWordInPoints(
            at: NormalizedPoint(x: 130.0 / 960.0, y: 96.0 / 280.0),
            in: boxes,
            canvasSizePoints: canvas
        )
        #expect(padded?.box.text == "RealVNC")
        #expect(abs((padded?.distancePoints ?? -1) - 4.0) < 0.05)

        // Same-line preference: cursor at (185, 125) is 7pt below line1 (dy=7) vs 18pt left of line2?
        // Better test: cursor at (278, 109) is 20pt right of `Connect` (within 24pt), and
        // (185, 125) is 7pt from line2 vertically (`7*2.5=17.5`) vs 10pt from line1 horizontally.
        let snapHorizontal = TextGeometry.pickWordInPoints(
            at: NormalizedPoint(x: 278.0 / 960.0, y: 109.0 / 280.0),
            in: boxes,
            canvasSizePoints: canvas
        )
        #expect(snapHorizontal?.box.text == "Connect")
        #expect(abs((snapHorizontal?.distancePoints ?? -1) - 20.0) < 0.05)

        let sameLineCursor = WordBox(
            text: "same",
            rect: NormalizedRect(x: 300.0 / 960.0, y: 100.0 / 280.0, width: 40.0 / 960.0, height: 18.0 / 280.0)
        )
        let otherLineCursor = WordBox(
            text: "below",
            rect: NormalizedRect(x: 355.0 / 960.0, y: 128.0 / 280.0, width: 40.0 / 960.0, height: 18.0 / 280.0)
        )
        // Cursor at (360, 109): 20pt right of `same` (weighted 20), 19pt above `below` (weighted 47.5)
        let preferred = TextGeometry.pickWordInPoints(
            at: NormalizedPoint(x: 360.0 / 960.0, y: 109.0 / 280.0),
            in: [sameLineCursor, otherLineCursor],
            canvasSizePoints: canvas
        )
        #expect(preferred?.box.text == "same")

        // Beyond 24pt returns nil
        let tooFar = TextGeometry.pickWordInPoints(
            at: NormalizedPoint(x: 290.0 / 960.0, y: 109.0 / 280.0),
            in: boxes,
            canvasSizePoints: canvas
        )
        #expect(tooFar == nil)
    }

    @Test("nearbyWordCandidates sorts by proximity, deduplicates case-insensitively, and caps at limit")
    func nearbyWordCandidatesRanking() {
        let canvas = CGSize(width: 960, height: 280)
        let boxes = [
            WordBox(text: "Google", rect: NormalizedRect(x: 100.0 / 960.0, y: 100.0 / 280.0, width: 50.0 / 960.0, height: 16.0 / 280.0)),
            WordBox(text: "google", rect: NormalizedRect(x: 160.0 / 960.0, y: 100.0 / 280.0, width: 50.0 / 960.0, height: 16.0 / 280.0)),
            WordBox(text: "Drive", rect: NormalizedRect(x: 220.0 / 960.0, y: 100.0 / 280.0, width: 40.0 / 960.0, height: 16.0 / 280.0)),
            WordBox(text: "RealVNC", rect: NormalizedRect(x: 270.0 / 960.0, y: 100.0 / 280.0, width: 60.0 / 960.0, height: 16.0 / 280.0)),
            WordBox(text: "Connect", rect: NormalizedRect(x: 340.0 / 960.0, y: 100.0 / 280.0, width: 60.0 / 960.0, height: 16.0 / 280.0)),
            WordBox(text: "T3", rect: NormalizedRect(x: 100.0 / 960.0, y: 130.0 / 280.0, width: 20.0 / 960.0, height: 16.0 / 280.0)),
            WordBox(text: "Code", rect: NormalizedRect(x: 130.0 / 960.0, y: 130.0 / 280.0, width: 40.0 / 960.0, height: 16.0 / 280.0)),
            WordBox(text: "Beta", rect: NormalizedRect(x: 180.0 / 960.0, y: 130.0 / 280.0, width: 35.0 / 960.0, height: 16.0 / 280.0)),
            WordBox(text: "FarAway", rect: NormalizedRect(x: 800.0 / 960.0, y: 240.0 / 280.0, width: 60.0 / 960.0, height: 16.0 / 280.0)),
        ]

        let candidates = TextGeometry.nearbyWordCandidates(
            around: NormalizedPoint(x: 240.0 / 960.0, y: 108.0 / 280.0),
            in: boxes,
            canvasSizePoints: canvas,
            contextType: .ocr,
            maxDistancePoints: 140.0,
            limit: 6
        )

        #expect(candidates.count == 6)
        #expect(candidates.first?.word == "Drive")
        let lowerWords = candidates.map { $0.word.lowercased() }
        #expect(Set(lowerWords).count == lowerWords.count)
        #expect(!lowerWords.contains("faraway"))
        #expect(candidates.first?.contextSentence.contains("Google") == true)
    }

    @Test("extractWordByHorizontalFraction maps multi-word labels, snaps spaces, and clamps edges")
    func horizontalFractionExtraction() {
        #expect(TextGeometry.extractWordByHorizontalFraction(in: "Google Drive", fraction: 0.0)?.word == "Google")
        #expect(TextGeometry.extractWordByHorizontalFraction(in: "Google Drive", fraction: -0.5)?.word == "Google")
        #expect(TextGeometry.extractWordByHorizontalFraction(in: "Google Drive", fraction: 0.9)?.word == "Drive")
        #expect(TextGeometry.extractWordByHorizontalFraction(in: "Google Drive", fraction: 1.5)?.word == "Drive")

        // Space in "Google Drive" sits at UTF-16 index 6 of 12 (fraction 6/11 ≈ 0.545)
        let spaceSnap = TextGeometry.extractWordByHorizontalFraction(in: "Google Drive", fraction: 6.0 / 11.0)
        #expect(spaceSnap?.word == "Google" || spaceSnap?.word == "Drive")

        let connect = TextGeometry.extractWordByHorizontalFraction(in: "RealVNC Connect", fraction: 0.8)
        #expect(connect?.word == "Connect")
        #expect(connect?.sentence == "RealVNC Connect")
    }
}
