import SwiftUI
import TranslaterCore

/// One tappable word plus the punctuation glued to it, so the reader keeps the original look.
struct ReaderToken: Identifiable, Equatable {
    /// UTF-16 offset of the word in the source text (stable identity and lookup key).
    let id: Int
    let leading: String
    let word: String
    let trailing: String
    let breaksLineBefore: Bool

    static func tokenize(_ text: String) -> [ReaderToken] {
        var ranges: [Range<String.Index>] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            ranges.append(range)
        }
        guard !ranges.isEmpty else { return [] }

        var tokens: [ReaderToken] = []
        for (index, range) in ranges.enumerated() {
            let gapBefore = index == 0
                ? text[text.startIndex..<range.lowerBound]
                : text[ranges[index - 1].upperBound..<range.lowerBound]
            let gapAfter = index == ranges.count - 1
                ? text[range.upperBound..<text.endIndex]
                : text[range.upperBound..<ranges[index + 1].lowerBound]

            // Punctuation right after a word (", ? !") sticks to that word;
            // anything after the first whitespace (e.g. "— ") leads the next word.
            let leading = index == 0
                ? String(gapBefore.drop(while: \.isWhitespace))
                : String(afterFirstWhitespace(gapBefore).drop(while: \.isWhitespace))
            let trailing = index == ranges.count - 1
                ? String(gapAfter).trimmingCharacters(in: .whitespacesAndNewlines)
                : String(gapAfter.prefix(while: { !$0.isWhitespace }))

            tokens.append(
                ReaderToken(
                    id: range.lowerBound.utf16Offset(in: text),
                    leading: leading,
                    word: String(text[range]),
                    trailing: trailing,
                    breaksLineBefore: index > 0 && gapBefore.contains(where: \.isNewline)
                )
            )
        }
        return tokens
    }

    private static func afterFirstWhitespace(_ gap: Substring) -> Substring {
        guard let firstSpace = gap.firstIndex(where: \.isWhitespace) else { return "" }
        return gap[firstSpace...]
    }
}

enum ReaderContext {
    /// Word + enclosing sentence for a tapped token. Subtitle line wraps are treated as spaces
    /// (same UTF-16 length, so offsets stay valid) so a sentence split over two lines stays whole.
    static func lookup(in text: String, tokenOffset: Int) -> (word: String, sentence: String)? {
        let flattened = String(String.UnicodeScalarView(text.unicodeScalars.map { $0 == "\n" || $0 == "\r" ? " " : $0 }))
        return TextGeometry.extractWordAndSentence(in: flattened, at: tokenOffset)
    }
}

/// Tap-any-word reader: the pasted text rendered as word chips, punctuation preserved.
struct ReaderTokensView: View {
    let text: String
    let selectedTokenID: Int?
    let onTap: (_ token: ReaderToken, _ word: String, _ sentence: String) -> Void

    var body: some View {
        FlowLayout(spacing: 5, lineSpacing: 6) {
            ForEach(ReaderToken.tokenize(text)) { token in
                HStack(spacing: 0) {
                    if !token.leading.isEmpty {
                        Text(token.leading).foregroundStyle(.secondary)
                    }
                    Button {
                        guard let match = ReaderContext.lookup(in: text, tokenOffset: token.id) else { return }
                        onTap(token, match.word, match.sentence == match.word ? "" : match.sentence)
                    } label: {
                        Text(token.word)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 1)
                            .background {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(token.id == selectedTokenID ? Color.accentColor.opacity(0.18) : .clear)
                            }
                            .overlay(alignment: .bottom) {
                                if token.id == selectedTokenID {
                                    Capsule().fill(Color.accentColor).frame(height: 2)
                                }
                            }
                            .foregroundStyle(token.id == selectedTokenID ? Color.accentColor : .primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Translate in context")
                    if !token.trailing.isEmpty {
                        Text(token.trailing)
                    }
                }
                .layoutValue(key: LineBreakBefore.self, value: token.breaksLineBefore)
            }
        }
        .font(.system(.title3, design: .serif))
        .animation(.snappy(duration: 0.2), value: selectedTokenID)
    }
}

struct LineBreakBefore: LayoutValueKey {
    static let defaultValue = false
}

/// Left-aligned wrapping layout that honours explicit line breaks from the source text.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(maxWidth: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(maxWidth: bounds.width, subviews: subviews)
        for (subview, origin) in zip(subviews, arrangement.origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let overflows = x > 0 && x + size.width > maxWidth
            if overflows || (x > 0 && subview[LineBreakBefore.self]) {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + lineHeight), origins)
    }
}
