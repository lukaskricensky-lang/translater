#if os(macOS)
import CoreGraphics
@preconcurrency import CoreImage
import Foundation
@preconcurrency import Vision

public struct OCRRecognitionOutput: Sendable, Equatable {
    public let result: CaptureResult?
    public let nearbyCandidates: [NearbyWordCandidate]
    public let allBoxes: [WordBox]

    public init(
        result: CaptureResult?,
        nearbyCandidates: [NearbyWordCandidate],
        allBoxes: [WordBox]
    ) {
        self.result = result
        self.nearbyCandidates = nearbyCandidates
        self.allBoxes = allBoxes
    }
}

public enum VisionOCRCapture {
    private struct SendableCIContext: @unchecked Sendable {
        let context = CIContext(options: [.cacheIntermediates: false])
    }

    private static let sharedCIContext = SendableCIContext()
    private static let trailingSentencePunctuation: Set<Character> = [".", "!", "?", ",", ";", ":"]

    /// Extracts word-level bounding boxes (normalized top-left `[0, 1]`) from a `CGImage`.
    /// Tries `.accurate` first and falls back to `.fast` if `.accurate` returns no observations.
    public static func extractWordBoxes(from image: CGImage) throws -> [WordBox] {
        let accurateBoxes = try extractWordBoxes(from: image, level: .accurate)
        if !accurateBoxes.isEmpty {
            return accurateBoxes
        }
        return try extractWordBoxes(from: image, level: .fast)
    }

    private static func extractWordBoxes(
        from image: CGImage,
        level: VNRequestTextRecognitionLevel
    ) throws -> [WordBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw CaptureError.visionFailed(error.localizedDescription)
        }

        let observations = request.results ?? []
        var wordBoxes: [WordBox] = []

        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else {
                continue
            }
            let lineText = candidate.string
            let tokenRanges = tokenizePreservingRanges(in: lineText)
            let lineUTF16Count = max(1, lineText.utf16.count)

            struct PendingToken {
                let range: Range<String.Index>
                let text: String
                let rect: NormalizedRect
                let confidence: Float
            }

            var lineTokens: [PendingToken] = []
            for range in tokenRanges {
                let rawToken = String(lineText[range])
                guard !TextGeometry.cleanWord(rawToken).isEmpty else {
                    continue
                }

                let topLeftRect: NormalizedRect
                if let boxObs = try? candidate.boundingBox(for: range) {
                    topLeftRect = TextGeometry.visionToTopLeft(boxObs.boundingBox)
                } else {
                    // Proportional fallback across the parent observation's bounding box.
                    let obsTopLeft = TextGeometry.visionToTopLeft(observation.boundingBox)
                    let startOffset = Double(lineText.utf16.distance(from: lineText.startIndex, to: range.lowerBound))
                    let endOffset = Double(lineText.utf16.distance(from: lineText.startIndex, to: range.upperBound))
                    let startFrac = startOffset / Double(lineUTF16Count)
                    let widthFrac = max(0.01, (endOffset - startOffset) / Double(lineUTF16Count))
                    topLeftRect = NormalizedRect(
                        x: obsTopLeft.x + obsTopLeft.width * startFrac,
                        y: obsTopLeft.y,
                        width: obsTopLeft.width * widthFrac,
                        height: obsTopLeft.height
                    )
                }

                lineTokens.append(
                    PendingToken(
                        range: range,
                        text: rawToken,
                        rect: topLeftRect,
                        confidence: candidate.confidence
                    )
                )
            }

            // When Vision returns an identical enclosing bounding box for multiple sub-tokens
            // (e.g. "ed" and "bazos" inside "ed/bazos"), subdivide that box proportionally
            // across the shared substring span so each sub-token keeps its own horizontal slice.
            var index = 0
            while index < lineTokens.count {
                let anchor = lineTokens[index]
                var end = index + 1
                while end < lineTokens.count, rectsNearlyEqual(anchor.rect, lineTokens[end].rect) {
                    end += 1
                }

                if end - index == 1 {
                    wordBoxes.append(
                        WordBox(text: anchor.text, rect: anchor.rect, confidence: anchor.confidence)
                    )
                } else {
                    let groupStart = lineTokens[index].range.lowerBound
                    let groupEnd = lineTokens[end - 1].range.upperBound
                    let groupSpan = Double(max(1, lineText.utf16.distance(from: groupStart, to: groupEnd)))
                    let shared = anchor.rect

                    for idx in index..<end {
                        let item = lineTokens[idx]
                        let startOffset = Double(lineText.utf16.distance(from: groupStart, to: item.range.lowerBound))
                        let endOffset = Double(lineText.utf16.distance(from: groupStart, to: item.range.upperBound))
                        let startFrac = startOffset / groupSpan
                        let widthFrac = max(0.01, (endOffset - startOffset) / groupSpan)
                        let subRect = NormalizedRect(
                            x: shared.x + shared.width * startFrac,
                            y: shared.y,
                            width: shared.width * widthFrac,
                            height: shared.height
                        )
                        wordBoxes.append(
                            WordBox(text: item.text, rect: subRect, confidence: item.confidence)
                        )
                    }
                }
                index = end
            }
        }

        return wordBoxes
    }

    /// Runs multi-stage Apple Vision OCR (wide band → tight 2× upscaled crop → contrast-boosted
    /// grayscale crop), uses point-space hit-testing, and returns nearby word candidates on near misses.
    public static func recognizeDetailed(
        in image: CGImage,
        cursorNormalizedTopLeft: NormalizedPoint,
        canvasSizePoints: CGSize,
        contextType: ContextType = .ocr,
        enableTightUpscaleFallback: Bool = true
    ) throws -> OCRRecognitionOutput {
        // Pass 1: Full band (fast path for subtitles and clearly legible text)
        let wideBoxes = try extractWordBoxes(from: image)
        let wideHit = TextGeometry.pickWordInPoints(
            at: cursorNormalizedTopLeft,
            in: wideBoxes,
            canvasSizePoints: canvasSizePoints,
            containmentPaddingPoints: 6.0,
            maxDistancePoints: 24.0
        )

        if let wideHit, wideHit.distancePoints <= 6.0 {
            let result = makeCaptureResult(
                target: wideHit.box,
                boxes: wideBoxes,
                contextType: contextType
            )
            if let result {
                return OCRRecognitionOutput(result: result, nearbyCandidates: [], allBoxes: wideBoxes)
            }
        }

        // Pass 2 & 3: Tight 2× upscaled sub-crop around cursor (+ contrast-boosted grayscale fallback)
        var projectedTightBoxes: [WordBox] = []
        var tightSubRect: NormalizedRect?

        if enableTightUpscaleFallback, (canvasSizePoints.width > 520 || canvasSizePoints.height > 180) {
            let cropInfo = makeTightCrop(
                in: image,
                cursorNormalizedTopLeft: cursorNormalizedTopLeft,
                canvasSizePoints: canvasSizePoints
            )
            if let cropInfo, let upscaled = upscale2x(cropInfo.croppedImage) {
                tightSubRect = cropInfo.actualNormSubRect
                let tightBoxes = try extractWordBoxes(from: upscaled)
                let tightHit = TextGeometry.pickWordInPoints(
                    at: cropInfo.tightCursorNorm,
                    in: tightBoxes,
                    canvasSizePoints: cropInfo.tightCanvasPoints,
                    containmentPaddingPoints: 6.0,
                    maxDistancePoints: 24.0
                )

                var bestTightBoxes = tightBoxes
                var bestTightHit = tightHit

                if bestTightHit == nil || (bestTightHit?.distancePoints ?? .infinity) > 6.0 {
                    if let boosted = applyContrastBoostedGrayscale(to: upscaled) {
                        let boostedBoxes = try extractWordBoxes(from: boosted)
                        let boostedHit = TextGeometry.pickWordInPoints(
                            at: cropInfo.tightCursorNorm,
                            in: boostedBoxes,
                            canvasSizePoints: cropInfo.tightCanvasPoints,
                            containmentPaddingPoints: 6.0,
                            maxDistancePoints: 24.0
                        )
                        if let boostedHit,
                           bestTightHit == nil || boostedHit.distancePoints < bestTightHit!.distancePoints
                        {
                            bestTightBoxes = boostedBoxes
                            bestTightHit = boostedHit
                        } else if bestTightBoxes.isEmpty, !boostedBoxes.isEmpty {
                            bestTightBoxes = boostedBoxes
                        }
                    }
                }

                projectedTightBoxes = bestTightBoxes.map { project($0, from: cropInfo.actualNormSubRect) }

                if let hit = bestTightHit {
                    let projectedTarget = project(hit.box, from: cropInfo.actualNormSubRect)
                    let cleanedWord = TextGeometry.cleanWord(projectedTarget.text)
                    if !cleanedWord.isEmpty {
                        let sentence = bestSentence(
                            for: projectedTarget,
                            tightBoxes: projectedTightBoxes,
                            wideBoxes: wideBoxes
                        )
                        let result = CaptureResult(
                            word: cleanedWord,
                            contextSentence: sentence,
                            contextType: contextType,
                            tier: .visionOCR,
                            confidence: projectedTarget.confidence,
                            wordBoxes: projectedTightBoxes
                        )
                        return OCRRecognitionOutput(
                            result: result,
                            nearbyCandidates: [],
                            allBoxes: mergeBoxes(wideBoxes: wideBoxes, tightBoxes: projectedTightBoxes, subRect: cropInfo.actualNormSubRect)
                        )
                    }
                }
            }
        }

        // Fallback to loose Pass 1 hit (6pt < distance <= 24pt)
        if let wideHit,
           let result = makeCaptureResult(target: wideHit.box, boxes: wideBoxes, contextType: contextType)
        {
            return OCRRecognitionOutput(result: result, nearbyCandidates: [], allBoxes: wideBoxes)
        }

        // Near-miss: expose nearby recognized words so the UI can offer one-click selection.
        let mergedBoxes = mergeBoxes(wideBoxes: wideBoxes, tightBoxes: projectedTightBoxes, subRect: tightSubRect)
        let nearby = TextGeometry.nearbyWordCandidates(
            around: cursorNormalizedTopLeft,
            in: mergedBoxes,
            canvasSizePoints: canvasSizePoints,
            contextType: contextType,
            maxDistancePoints: 140.0,
            limit: 6
        )
        return OCRRecognitionOutput(result: nil, nearbyCandidates: nearby, allBoxes: mergedBoxes)
    }

    /// Runs Apple Vision OCR on `image`, selects the word at `cursorNormalizedTopLeft`,
    /// and reconstructs the surrounding subtitle/paragraph sentence.
    public static func recognizeWord(
        in image: CGImage,
        cursorNormalizedTopLeft: NormalizedPoint,
        contextType: ContextType = .ocr
    ) throws -> CaptureResult? {
        try recognizeDetailed(
            in: image,
            cursorNormalizedTopLeft: cursorNormalizedTopLeft,
            canvasSizePoints: CGSize(width: Double(image.width), height: Double(image.height)),
            contextType: contextType,
            enableTightUpscaleFallback: true
        ).result
    }

    // MARK: - Private Helpers

    private static func makeCaptureResult(
        target: WordBox,
        boxes: [WordBox],
        contextType: ContextType
    ) -> CaptureResult? {
        let cleanedWord = TextGeometry.cleanWord(target.text)
        guard !cleanedWord.isEmpty else { return nil }
        let sentence = TextGeometry.extractSubtitleSentence(boxes: boxes, target: target)
        return CaptureResult(
            word: cleanedWord,
            contextSentence: sentence,
            contextType: contextType,
            tier: .visionOCR,
            confidence: target.confidence,
            wordBoxes: boxes
        )
    }

    private struct TightCropInfo {
        let croppedImage: CGImage
        let actualNormSubRect: NormalizedRect
        let tightCursorNorm: NormalizedPoint
        let tightCanvasPoints: CGSize
    }

    private static func makeTightCrop(
        in image: CGImage,
        cursorNormalizedTopLeft: NormalizedPoint,
        canvasSizePoints: CGSize
    ) -> TightCropInfo? {
        let widthPts = max(1.0, Double(canvasSizePoints.width))
        let heightPts = max(1.0, Double(canvasSizePoints.height))
        let tightW = min(480.0, widthPts)
        let tightH = min(160.0, heightPts)

        let normW = tightW / widthPts
        let normH = tightH / heightPts
        let normX = min(max(0.0, cursorNormalizedTopLeft.x - normW * 0.5), max(0.0, 1.0 - normW))
        let normY = min(max(0.0, cursorNormalizedTopLeft.y - normH * 0.5), max(0.0, 1.0 - normH))

        let imgW = Double(image.width)
        let imgH = Double(image.height)
        let pxX = max(0, min(image.width - 1, Int((normX * imgW).rounded(.down))))
        let pxY = max(0, min(image.height - 1, Int((normY * imgH).rounded(.down))))
        let pxW = max(1, min(image.width - pxX, Int((normW * imgW).rounded(.up))))
        let pxH = max(1, min(image.height - pxY, Int((normH * imgH).rounded(.up))))

        let cropRect = CGRect(x: pxX, y: pxY, width: pxW, height: pxH)
        guard let cropped = image.cropping(to: cropRect) else {
            return nil
        }

        let actualNormSubRect = NormalizedRect(
            x: Double(pxX) / imgW,
            y: Double(pxY) / imgH,
            width: Double(pxW) / imgW,
            height: Double(pxH) / imgH
        )
        let tightCursorNorm = NormalizedPoint(
            x: min(max(0.0, (cursorNormalizedTopLeft.x - actualNormSubRect.x) / max(1e-6, actualNormSubRect.width)), 1.0),
            y: min(max(0.0, (cursorNormalizedTopLeft.y - actualNormSubRect.y) / max(1e-6, actualNormSubRect.height)), 1.0)
        )
        let tightCanvasPoints = CGSize(
            width: actualNormSubRect.width * widthPts,
            height: actualNormSubRect.height * heightPts
        )
        return TightCropInfo(
            croppedImage: cropped,
            actualNormSubRect: actualNormSubRect,
            tightCursorNorm: tightCursorNorm,
            tightCanvasPoints: tightCanvasPoints
        )
    }

    private static func upscale2x(_ image: CGImage) -> CGImage? {
        let outWidth = max(1, image.width * 2)
        let outHeight = max(1, image.height * 2)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outWidth,
            height: outHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: outWidth, height: outHeight))
        return ctx.makeImage()
    }

    private static func applyContrastBoostedGrayscale(to image: CGImage) -> CGImage? {
        guard let filter = CIFilter(name: "CIColorControls") else { return nil }
        let ciImage = CIImage(cgImage: image)
        filter.setValue(ciImage, forKey: kCIInputImageKey)
        filter.setValue(0.0, forKey: kCIInputSaturationKey)
        filter.setValue(1.45, forKey: kCIInputContrastKey)
        guard let output = filter.outputImage else { return nil }
        return sharedCIContext.context.createCGImage(output, from: output.extent)
    }

    private static func project(_ box: WordBox, from subRect: NormalizedRect) -> WordBox {
        WordBox(
            text: box.text,
            rect: NormalizedRect(
                x: subRect.x + box.rect.x * subRect.width,
                y: subRect.y + box.rect.y * subRect.height,
                width: box.rect.width * subRect.width,
                height: box.rect.height * subRect.height
            ),
            confidence: box.confidence
        )
    }

    private static func mergeBoxes(
        wideBoxes: [WordBox],
        tightBoxes: [WordBox],
        subRect: NormalizedRect?
    ) -> [WordBox] {
        guard let subRect, !tightBoxes.isEmpty else {
            return wideBoxes
        }
        let outsideWide = wideBoxes.filter { box in
            !subRect.contains(NormalizedPoint(x: box.rect.midX, y: box.rect.midY))
        }
        return outsideWide + tightBoxes
    }

    private static func bestSentence(
        for projectedTarget: WordBox,
        tightBoxes: [WordBox],
        wideBoxes: [WordBox]
    ) -> String {
        let tightSentence = TextGeometry.extractSubtitleSentence(boxes: tightBoxes, target: projectedTarget)
        let targetWordLower = TextGeometry.cleanWord(projectedTarget.text).lowercased()

        let matchingWide = wideBoxes.first { wideBox in
            TextGeometry.cleanWord(wideBox.text).lowercased() == targetWordLower
                && abs(wideBox.rect.midX - projectedTarget.rect.midX) < 0.04
                && abs(wideBox.rect.midY - projectedTarget.rect.midY) < 0.05
        }
        guard let matchingWide else {
            return tightSentence
        }
        let wideSentence = TextGeometry.extractSubtitleSentence(boxes: wideBoxes, target: matchingWide)
        return wideSentence.count > tightSentence.count ? wideSentence : tightSentence
    }

    // MARK: - Private Tokenization

    private static func rectsNearlyEqual(_ lhs: NormalizedRect, _ rhs: NormalizedRect) -> Bool {
        abs(lhs.x - rhs.x) < 0.002
            && abs(lhs.y - rhs.y) < 0.002
            && abs(lhs.width - rhs.width) < 0.002
            && abs(lhs.height - rhs.height) < 0.002
    }

    private static func tokenizePreservingRanges(in line: String) -> [Range<String.Index>] {
        let baseRanges = TextGeometry.wordRanges(in: line)
        guard !baseRanges.isEmpty else { return [] }

        return baseRanges.map { range in
            if range.upperBound < line.endIndex,
               trailingSentencePunctuation.contains(line[range.upperBound])
            {
                let afterPunct = line.index(after: range.upperBound)
                if afterPunct == line.endIndex || line[afterPunct].isWhitespace {
                    return range.lowerBound..<afterPunct
                }
            }
            return range
        }
    }
}
#endif
