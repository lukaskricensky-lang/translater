import Foundation

/// One run of the captured context sentence: either a tappable word or the
/// whitespace/punctuation between words (rendered as-is, not tappable).
struct ContextToken: Identifiable, Hashable, Sendable {
    let id: Int
    let text: String
    let isWord: Bool
}

enum ContextTokenizer {
    static func tokens(in sentence: String) -> [ContextToken] {
        var tokens: [ContextToken] = []
        var current = ""
        var currentIsWord: Bool?

        func flush() {
            guard let isWord = currentIsWord, !current.isEmpty else { return }
            let hasLetters = current.contains { $0.isLetter || $0.isNumber }
            tokens.append(ContextToken(id: tokens.count, text: current, isWord: isWord && hasLetters))
            current = ""
        }

        for character in sentence {
            let isWordChar = isWordCharacter(character)
            if currentIsWord != isWordChar {
                flush()
                currentIsWord = isWordChar
            }
            current.append(character)
        }
        flush()
        return tokens
    }

    /// Index of the first word token equal to `word` (case- and diacritic-insensitive).
    static func highlightedTokenID(in tokens: [ContextToken], word: String) -> Int? {
        let target = normalize(word)
        guard !target.isEmpty else { return nil }
        return tokens.first { $0.isWord && normalize($0.text) == target }?.id
    }

    /// The word as it should be sent for translation: surrounding punctuation stripped, case kept.
    static func normalizedWord(_ text: String) -> String {
        text.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
    }

    static func normalize(_ text: String) -> String {
        text.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Apostrophes and hyphens inside a word (don't, well-known) keep it a single token.
    private static func isWordCharacter(_ character: Character) -> Bool {
        if character.isLetter || character.isNumber { return true }
        return character == "'" || character == "’" || character == "-"
    }
}
