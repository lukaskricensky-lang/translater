import CoreGraphics
import Foundation

// MARK: - Normalized Top-Left Coordinate Types

public struct NormalizedPoint: Codable, Sendable, Equatable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct NormalizedRect: Codable, Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }
    public var area: Double { max(0, width) * max(0, height) }

    public func contains(_ point: NormalizedPoint, padding: Double = 0) -> Bool {
        point.x >= (minX - padding)
            && point.x <= (maxX + padding)
            && point.y >= (minY - padding)
            && point.y <= (maxY + padding)
    }
}

public struct WordBox: Codable, Sendable, Equatable {
    public let text: String
    public let rect: NormalizedRect
    public let confidence: Float

    public init(text: String, rect: NormalizedRect, confidence: Float = 1.0) {
        self.text = text
        self.rect = rect
        self.confidence = confidence
    }
}

// MARK: - Cross-Platform Geometry & Text Extraction

public enum TextGeometry {
    /// Converts Apple Vision's bottom-left normalized `CGRect` into top-left `NormalizedRect`.
    public static func visionToTopLeft(_ visionRect: CGRect) -> NormalizedRect {
        NormalizedRect(
            x: Double(visionRect.origin.x),
            y: 1.0 - Double(visionRect.maxY),
            width: Double(visionRect.width),
            height: Double(visionRect.height)
        )
    }

    /// Trims leading and trailing whitespace and non-word punctuation/symbols while preserving
    /// internal apostrophes (`can't`), internal hyphens (`well-known`), and Unicode diacritics.
    public static func cleanWord(_ raw: String) -> String {
        let scalars = Array(raw.unicodeScalars)
        guard !scalars.isEmpty else { return "" }

        var start = 0
        while start < scalars.count && !isWordContentScalar(scalars[start]) {
            start += 1
        }
        var end = scalars.count - 1
        while end >= start && !isWordContentScalar(scalars[end]) {
            end -= 1
        }
        guard start <= end else { return "" }

        return String(String.UnicodeScalarView(scalars[start...end]))
    }

    /// Picks the word box under or closest to `cursor` (normalized top-left `[0, 1]`).
    ///
    /// 1. Prefers exact containment (with a small `0.004` edge padding for thin glyphs).
    /// 2. Falls back to nearest box within Euclidean `maxDistance`, scoring candidates with
    ///    anisotropic distance (`dx^2 + (3 * dy)^2`) so same-line horizontal proximity beats
    ///    accidental jumps to adjacent subtitle lines.
    public static func pickWord(
        at cursor: NormalizedPoint,
        in boxes: [WordBox],
        maxDistance: Double = 0.08
    ) -> WordBox? {
        let candidates = boxes.filter { !cleanWord($0.text).isEmpty }
        guard !candidates.isEmpty else { return nil }

        let containmentPadding = 0.004
        let containing = candidates.filter { $0.rect.contains(cursor, padding: containmentPadding) }
        if !containing.isEmpty {
            return containing.min { lhs, rhs in
                let lhsCenterDist = hypot(cursor.x - lhs.rect.midX, cursor.y - lhs.rect.midY)
                let rhsCenterDist = hypot(cursor.x - rhs.rect.midX, cursor.y - rhs.rect.midY)
                if abs(lhsCenterDist - rhsCenterDist) > 1e-6 {
                    return lhsCenterDist < rhsCenterDist
                }
                return lhs.rect.area < rhs.rect.area
            }
        }

        var bestBox: WordBox?
        var bestWeightedDistSq = Double.infinity

        for box in candidates {
            let dx = max(0, max(box.rect.minX - cursor.x, cursor.x - box.rect.maxX))
            let dy = max(0, max(box.rect.minY - cursor.y, cursor.y - box.rect.maxY))
            let euclidean = hypot(dx, dy)
            guard euclidean <= maxDistance else { continue }

            let weightedDistSq = dx * dx + (dy * 3.0) * (dy * 3.0)
            if weightedDistSq < bestWeightedDistSq {
                bestWeightedDistSq = weightedDistSq
                bestBox = box
            }
        }

        return bestBox
    }

    /// Picks the word box under or closest to `cursor` using true point-space distances on a canvas
    /// of `canvasSizePoints`. Returns the matched box and its unpadded edge distance in points.
    public static func pickWordInPoints(
        at cursor: NormalizedPoint,
        in boxes: [WordBox],
        canvasSizePoints: CGSize,
        containmentPaddingPoints: Double = 6.0,
        maxDistancePoints: Double = 24.0
    ) -> (box: WordBox, distancePoints: Double)? {
        let width = max(1.0, Double(canvasSizePoints.width))
        let height = max(1.0, Double(canvasSizePoints.height))
        let cursorX = cursor.x * width
        let cursorY = cursor.y * height

        struct ScoredCandidate {
            let box: WordBox
            let minX: Double
            let maxX: Double
            let minY: Double
            let maxY: Double
            let midX: Double
            let midY: Double
            let area: Double
            let dx: Double
            let dy: Double
            let edgeDistance: Double
            let centerDistance: Double
        }

        let candidates: [ScoredCandidate] = boxes.compactMap { box in
            guard !cleanWord(box.text).isEmpty else { return nil }
            let minX = box.rect.minX * width
            let maxX = box.rect.maxX * width
            let minY = box.rect.minY * height
            let maxY = box.rect.maxY * height
            let midX = box.rect.midX * width
            let midY = box.rect.midY * height
            let area = max(0.0, maxX - minX) * max(0.0, maxY - minY)
            let dx = max(0.0, max(minX - cursorX, cursorX - maxX))
            let dy = max(0.0, max(minY - cursorY, cursorY - maxY))
            return ScoredCandidate(
                box: box,
                minX: minX,
                maxX: maxX,
                minY: minY,
                maxY: maxY,
                midX: midX,
                midY: midY,
                area: area,
                dx: dx,
                dy: dy,
                edgeDistance: hypot(dx, dy),
                centerDistance: hypot(cursorX - midX, cursorY - midY)
            )
        }
        guard !candidates.isEmpty else { return nil }

        let containing = candidates.filter {
            cursorX >= ($0.minX - containmentPaddingPoints)
                && cursorX <= ($0.maxX + containmentPaddingPoints)
                && cursorY >= ($0.minY - containmentPaddingPoints)
                && cursorY <= ($0.maxY + containmentPaddingPoints)
        }
        if let hit = containing.min(by: { lhs, rhs in
            if abs(lhs.edgeDistance - rhs.edgeDistance) > 1e-6 {
                return lhs.edgeDistance < rhs.edgeDistance
            }
            if abs(lhs.centerDistance - rhs.centerDistance) > 1e-6 {
                return lhs.centerDistance < rhs.centerDistance
            }
            return lhs.area < rhs.area
        }) {
            return (hit.box, hit.edgeDistance)
        }

        var best: ScoredCandidate?
        var bestWeightedDistSq = Double.infinity

        for candidate in candidates where candidate.edgeDistance <= maxDistancePoints {
            let weightedDistSq = candidate.dx * candidate.dx + (candidate.dy * 2.5) * (candidate.dy * 2.5)
            if weightedDistSq < bestWeightedDistSq {
                bestWeightedDistSq = weightedDistSq
                best = candidate
            }
        }

        return best.map { ($0.box, $0.edgeDistance) }
    }

    /// Returns nearby recognized words around `cursor` ordered by same-line-biased point distance,
    /// deduplicated case-insensitively by cleaned word.
    public static func nearbyWordCandidates(
        around cursor: NormalizedPoint,
        in boxes: [WordBox],
        canvasSizePoints: CGSize,
        contextType: ContextType,
        maxDistancePoints: Double = 140.0,
        limit: Int = 6
    ) -> [NearbyWordCandidate] {
        guard limit > 0 else { return [] }
        let width = max(1.0, Double(canvasSizePoints.width))
        let height = max(1.0, Double(canvasSizePoints.height))
        let cursorX = cursor.x * width
        let cursorY = cursor.y * height

        let ranked: [(box: WordBox, cleaned: String, distance: Double, weighted: Double)] = boxes.compactMap { box in
            let cleaned = cleanWord(box.text)
            guard !cleaned.isEmpty else { return nil }
            let minX = box.rect.minX * width
            let maxX = box.rect.maxX * width
            let minY = box.rect.minY * height
            let maxY = box.rect.maxY * height
            let dx = max(0.0, max(minX - cursorX, cursorX - maxX))
            let dy = max(0.0, max(minY - cursorY, cursorY - maxY))
            let dist = hypot(dx, dy)
            guard dist <= maxDistancePoints else { return nil }
            return (box, cleaned, dist, hypot(dx, dy * 1.6))
        }.sorted { lhs, rhs in
            if abs(lhs.weighted - rhs.weighted) > 1e-6 {
                return lhs.weighted < rhs.weighted
            }
            return lhs.distance < rhs.distance
        }

        var seen = Set<String>()
        var results: [NearbyWordCandidate] = []
        results.reserveCapacity(min(limit, ranked.count))

        for entry in ranked {
            let key = entry.cleaned.lowercased()
            guard seen.insert(key).inserted else { continue }
            let sentence = extractSubtitleSentence(boxes: boxes, target: entry.box)
            results.append(
                NearbyWordCandidate(
                    word: entry.cleaned,
                    contextSentence: sentence,
                    contextType: contextType,
                    distancePoints: entry.distance
                )
            )
            if results.count >= limit { break }
        }

        return results
    }

    /// Enumerates Unicode word ranges using `.byWords`, merging contractions (`'` / `’`)
    /// and internal hyphens (`-`) when bounded by alphanumerics.
    public static func wordRanges(in text: String) -> [Range<String.Index>] {
        guard !text.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords]) { _, range, _, _ in
            ranges.append(range)
        }
        return mergeContractedAndHyphenatedWordRanges(in: text, ranges: ranges)
    }

    /// Picks a word inside a static text label by mapping horizontal fraction `[0, 1]` to UTF-16 offset,
    /// snapping to the nearest word range if the offset lands on whitespace or punctuation.
    public static func extractWordByHorizontalFraction(
        in text: String,
        fraction: Double
    ) -> (word: String, sentence: String)? {
        guard !text.isEmpty else { return nil }
        let clamped = min(max(0.0, fraction), 1.0)
        let utf16Count = text.utf16.count
        let offset = Int((Double(max(1, utf16Count) - 1) * clamped).rounded())

        if let direct = extractWordAndSentence(in: text, at: offset) {
            return direct
        }

        let ranges = wordRanges(in: text)
        guard !ranges.isEmpty else { return nil }

        let bestRange = ranges.min { lhs, rhs in
            let lhsStart = text.utf16.distance(from: text.startIndex, to: lhs.lowerBound)
            let lhsEnd = text.utf16.distance(from: text.startIndex, to: lhs.upperBound)
            let rhsStart = text.utf16.distance(from: text.startIndex, to: rhs.lowerBound)
            let rhsEnd = text.utf16.distance(from: text.startIndex, to: rhs.upperBound)
            let lhsDist = offset < lhsStart ? lhsStart - offset : (offset > lhsEnd ? offset - lhsEnd : 0)
            let rhsDist = offset < rhsStart ? rhsStart - offset : (offset > rhsEnd ? offset - rhsEnd : 0)
            if lhsDist != rhsDist {
                return lhsDist < rhsDist
            }
            return lhsStart < rhsStart
        }!

        let cleaned = cleanWord(String(text[bestRange]))
        guard !cleaned.isEmpty else { return nil }
        let sentence = extractEnclosingSentenceUsingFoundation(in: text, around: bestRange)
        return (cleaned, sentence)
    }

    /// Clusters OCR word boxes into visual lines, merges contiguous subtitle lines around `target`
    /// (gap `<= 2.0 * medianLineHeight`), and trims to the enclosing sentence containing `target`.
    public static func extractSubtitleSentence(boxes: [WordBox], target: WordBox) -> String {
        let nonEmpty = boxes.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !nonEmpty.isEmpty else {
            return target.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let sortedForClustering = nonEmpty.sorted {
            if abs($0.rect.midY - $1.rect.midY) > 1e-6 {
                return $0.rect.midY < $1.rect.midY
            }
            return $0.rect.minX < $1.rect.minX
        }

        var lines: [VisualLine] = []

        for box in sortedForClustering {
            var matchedIndex: Int?
            var bestVerticalDistance = Double.infinity

            for idx in lines.indices {
                let line = lines[idx]
                let overlap = min(line.maxY, box.rect.maxY) - max(line.minY, box.rect.minY)
                let minHeight = max(1e-6, min(line.avgHeight, box.rect.height))
                let centerDelta = abs(box.rect.midY - line.midY)
                let centerThreshold = max(line.avgHeight, box.rect.height) * 0.6

                if overlap >= minHeight * 0.4 || centerDelta <= centerThreshold {
                    if centerDelta < bestVerticalDistance {
                        bestVerticalDistance = centerDelta
                        matchedIndex = idx
                    }
                }
            }

            if let idx = matchedIndex {
                lines[idx].boxes.append(box)
                lines[idx].minY = min(lines[idx].minY, box.rect.minY)
                lines[idx].maxY = max(lines[idx].maxY, box.rect.maxY)
                let count = Double(lines[idx].boxes.count)
                lines[idx].avgHeight = lines[idx].boxes.map(\.rect.height).reduce(0, +) / count
                lines[idx].midY = lines[idx].boxes.map(\.rect.midY).reduce(0, +) / count
            } else {
                lines.append(
                    VisualLine(
                        boxes: [box],
                        minY: box.rect.minY,
                        maxY: box.rect.maxY,
                        avgHeight: box.rect.height,
                        midY: box.rect.midY
                    )
                )
            }
        }

        for idx in lines.indices {
            lines[idx].boxes.sort {
                if abs($0.rect.minX - $1.rect.minX) > 1e-6 {
                    return $0.rect.minX < $1.rect.minX
                }
                return $0.rect.midY < $1.rect.midY
            }
        }
        lines.sort { $0.midY < $1.midY }

        guard let targetLineIndex = findLineIndex(containing: target, in: lines) else {
            return target.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let sortedHeights = lines.map(\.avgHeight).sorted()
        let medianLineHeight: Double
        if sortedHeights.isEmpty {
            medianLineHeight = target.rect.height
        } else {
            let mid = sortedHeights.count / 2
            medianLineHeight = sortedHeights.count.isMultiple(of: 2)
                ? (sortedHeights[mid - 1] + sortedHeights[mid]) * 0.5
                : sortedHeights[mid]
        }
        let maxGap = max(0.01, 2.0 * medianLineHeight)

        var startLine = targetLineIndex
        while startLine > 0 {
            let gap = lines[startLine].minY - lines[startLine - 1].maxY
            if gap <= maxGap {
                startLine -= 1
            } else {
                break
            }
        }

        var endLine = targetLineIndex
        while endLine + 1 < lines.count {
            let gap = lines[endLine + 1].minY - lines[endLine].maxY
            if gap <= maxGap {
                endLine += 1
            } else {
                break
            }
        }

        var orderedBoxes: [WordBox] = []
        for idx in startLine...endLine {
            orderedBoxes.append(contentsOf: lines[idx].boxes)
        }

        // Join tokens and track target's character range
        var joined = ""
        var targetRange: Range<String.Index>?

        for box in orderedBoxes {
            let piece = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }

            if !joined.isEmpty {
                joined.append(" ")
            }
            let start = joined.endIndex
            joined.append(piece)
            let end = joined.endIndex

            if box == target || (targetRange == nil && boxesClose(box, target)) {
                targetRange = start..<end
            }
        }

        guard !joined.isEmpty else {
            return target.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let range = targetRange else {
            return joined
        }

        return enclosingSentence(in: joined, around: range)
    }

    /// Extracts the word and enclosing sentence at a UTF-16 character offset inside `text`.
    public static func extractWordAndSentence(
        in text: String,
        at utf16Offset: Int
    ) -> (word: String, sentence: String)? {
        let utf16Count = text.utf16.count
        guard utf16Count > 0, utf16Offset >= 0, utf16Offset <= utf16Count else {
            return nil
        }

        let clampedOffset = min(utf16Offset, utf16Count - 1)
        let utf16Index = text.utf16.index(text.utf16.startIndex, offsetBy: clampedOffset)
        let cursorIndex = utf16Index.samePosition(in: text)
            ?? text.index(before: text.utf16.index(after: utf16Index).samePosition(in: text) ?? text.endIndex)

        let fullRange = text.startIndex..<text.endIndex
        var wordRanges: [Range<String.Index>] = []
        text.enumerateSubstrings(in: fullRange, options: [.byWords]) { _, range, _, _ in
            wordRanges.append(range)
        }

        // Merge apostrophe-split and alphanumeric-bounded hyphenated tokens (e.g. `can't`, `well-known`)
        let mergedRanges = mergeContractedAndHyphenatedWordRanges(in: text, ranges: wordRanges)

        var matchedRange: Range<String.Index>?
        for range in mergedRanges {
            if range.contains(cursorIndex) {
                matchedRange = range
                break
            }
        }

        // If cursor sits right on trailing edge or attached punctuation without being whitespace,
        // check exact endIndex boundary (`utf16Offset == utf16Count`) or adjacent word scalar.
        if matchedRange == nil {
            let scalarAtCursor = text.unicodeScalars[cursorIndex]
            let isWhitespace = CharacterSet.whitespacesAndNewlines.contains(scalarAtCursor)
            if !isWhitespace {
                for range in mergedRanges {
                    if range.upperBound == cursorIndex && utf16Offset == utf16Count {
                        matchedRange = range
                        break
                    }
                    if cursorIndex == range.upperBound || (range.lowerBound > text.startIndex && text.index(before: range.lowerBound) == cursorIndex) {
                        matchedRange = range
                        break
                    }
                }
            }
        }

        guard let wordRange = matchedRange else {
            return nil
        }

        let cleaned = cleanWord(String(text[wordRange]))
        guard !cleaned.isEmpty else {
            return nil
        }

        let sentence = extractEnclosingSentenceUsingFoundation(in: text, around: wordRange)
        return (cleaned, sentence)
    }

    // MARK: - Private Helpers

    private struct VisualLine {
        var boxes: [WordBox]
        var minY: Double
        var maxY: Double
        var avgHeight: Double
        var midY: Double
    }

    private static func isWordContentScalar(_ scalar: UnicodeScalar) -> Bool {
        CharacterSet.alphanumerics.contains(scalar)
    }

    private static func findLineIndex(containing target: WordBox, in lines: [VisualLine]) -> Int? {
        for (idx, line) in lines.enumerated() {
            if line.boxes.contains(where: { $0 == target || boxesClose($0, target) }) {
                return idx
            }
        }
        return lines.indices.min { lhs, rhs in
            let lhsDist = lines[lhs].boxes
                .map { hypot($0.rect.midX - target.rect.midX, $0.rect.midY - target.rect.midY) }
                .min() ?? .infinity
            let rhsDist = lines[rhs].boxes
                .map { hypot($0.rect.midX - target.rect.midX, $0.rect.midY - target.rect.midY) }
                .min() ?? .infinity
            return lhsDist < rhsDist
        }
    }
}

private extension TextGeometry {
    static func boxesClose(_ lhs: WordBox, _ rhs: WordBox) -> Bool {
        lhs.text == rhs.text
            && abs(lhs.rect.x - rhs.rect.x) < 1e-5
            && abs(lhs.rect.y - rhs.rect.y) < 1e-5
    }

    static func mergeContractedAndHyphenatedWordRanges(in text: String, ranges: [Range<String.Index>]) -> [Range<String.Index>] {
        guard !ranges.isEmpty else { return [] }
        var result: [Range<String.Index>] = [ranges[0]]

        for current in ranges.dropFirst() {
            let previous = result[result.count - 1]
            let gap = text[previous.upperBound..<current.lowerBound]
            if gap == "'" || gap == "’" {
                result[result.count - 1] = previous.lowerBound..<current.upperBound
            } else if gap == "-",
                      let prevScalar = text[previous].unicodeScalars.last,
                      let nextScalar = text[current].unicodeScalars.first,
                      isWordContentScalar(prevScalar),
                      isWordContentScalar(nextScalar)
            {
                result[result.count - 1] = previous.lowerBound..<current.upperBound
            } else {
                result.append(current)
            }
        }
        return result
    }

    static func extractEnclosingSentenceUsingFoundation(in text: String, around range: Range<String.Index>) -> String {
        var foundSentence: String?
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.bySentences]) { substring, sentenceRange, _, stop in
            if sentenceRange.lowerBound <= range.lowerBound && range.upperBound <= sentenceRange.upperBound {
                foundSentence = substring?.trimmingCharacters(in: .whitespacesAndNewlines)
                stop = true
            }
        }
        if let foundSentence, !foundSentence.isEmpty {
            return foundSentence
        }
        return enclosingSentence(in: text, around: range)
    }

    /// Splits sentences on terminal punctuation (`.`, `!`, `?`) followed by whitespace,
    /// closing quotes/brackets, or end-of-string—leaving contractions (`can't`) intact.
    static func enclosingSentence(in text: String, around targetRange: Range<String.Index>) -> String {
        let terminators: Set<Character> = [".", "!", "?"]
        let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]"]

        var sentenceStart = text.startIndex
        var idx = text.startIndex
        while idx < targetRange.lowerBound {
            let ch = text[idx]
            let next = text.index(after: idx)
            if terminators.contains(ch) {
                var after = next
                while after < text.endIndex && closers.contains(text[after]) {
                    after = text.index(after: after)
                }
                if after < text.endIndex && text[after].isWhitespace {
                    var contentStart = after
                    while contentStart < text.endIndex && text[contentStart].isWhitespace {
                        contentStart = text.index(after: contentStart)
                    }
                    if contentStart <= targetRange.lowerBound {
                        sentenceStart = contentStart
                    }
                }
            }
            idx = next
        }

        var sentenceEnd = text.endIndex
        idx = targetRange.upperBound
        while idx < text.endIndex {
            let ch = text[idx]
            let next = text.index(after: idx)
            if terminators.contains(ch) {
                var after = next
                while after < text.endIndex && closers.contains(text[after]) {
                    after = text.index(after: after)
                }
                if after == text.endIndex || text[after].isWhitespace {
                    sentenceEnd = after
                    break
                }
            }
            idx = next
        }

        let sliced = String(text[sentenceStart..<sentenceEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        return sliced.isEmpty ? text.trimmingCharacters(in: .whitespacesAndNewlines) : sliced
    }
}
