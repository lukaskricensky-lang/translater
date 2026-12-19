import Foundation
import TranslaterCore

/// Where the word on the board came from. Drives the subtle context-tier badge.
enum LookupOrigin: Equatable, Sendable {
    case accessibility
    case ocr
    case selection
    case manual
    case history
    case saved

    init(tier: CaptureTier) {
        switch tier {
        case .accessibility: self = .accessibility
        case .visionOCR: self = .ocr
        case .selection: self = .selection
        }
    }

    var badge: String {
        switch self {
        case .accessibility, .selection: return "AX"
        case .ocr: return "Video/OCR"
        case .manual: return "Manual"
        case .history: return "History"
        case .saved: return "Saved"
        }
    }

    var symbol: String {
        switch self {
        case .accessibility, .selection: return "text.cursor"
        case .ocr: return "text.viewfinder"
        case .manual: return "keyboard"
        case .history: return "clock"
        case .saved: return "bookmark"
        }
    }
}

/// One word looked up on the board, filled in progressively from the SSE stream:
/// `.translation` (word-for-word card) → `.explanationDelta` tokens → `.done` payload.
struct LookupSession: Identifiable, Equatable {
    enum Phase: Equatable {
        case streaming
        case complete
        case cancelled
        case failed(BoardIssue)
    }

    let id = UUID()
    var word: String
    var sentence: String
    var contextType: ContextType
    var origin: LookupOrigin
    var phase: Phase = .streaming
    var cached = false
    var translation: StreamTranslation?
    var explanation = ""
    var payload: TranslationPayload?
    var savedWordID: String?
    var savedRequest: SaveWordRequest?
    var isTogglingSave = false

    var isStreaming: Bool { phase == .streaming }

    var isCancelled: Bool { phase == .cancelled }

    var failure: BoardIssue? {
        if case .failed(let issue) = phase { return issue }
        return nil
    }

    var isSaved: Bool { savedWordID != nil }

    var canSave: Bool { saveRequest != nil }

    var saveRequest: SaveWordRequest? {
        if let payload { return SaveWordRequest(from: payload) }
        return savedRequest
    }

    mutating func apply(_ event: StreamEvent) {
        switch event {
        case .meta(let meta):
            cached = meta.cached
        case .translation(let streamed):
            translation = streamed
        case .explanationDelta(let delta):
            explanation += delta
        case .done(let done):
            payload = done
            cached = done.cached
            explanation = done.contextualExplanation
            if translation == nil {
                translation = StreamTranslation(payload: done)
            }
            phase = .complete
        case .error(let error):
            phase = .failed(BoardIssue.classify(error))
        }
    }

    static func fromHistory(_ payload: TranslationPayload) -> LookupSession {
        var session = LookupSession(
            word: payload.word,
            sentence: payload.contextSentence,
            contextType: payload.contextType,
            origin: .history
        )
        session.apply(.done(payload))
        return session
    }

    static func fromSaved(_ saved: SavedWord) -> LookupSession {
        var session = LookupSession(
            word: saved.word,
            sentence: saved.contextSentence,
            contextType: .manual,
            origin: .saved
        )
        session.translation = StreamTranslation(directTranslation: saved.directTranslation, sourceLang: saved.sourceLang)
        session.explanation = saved.contextualExplanation
        session.savedWordID = saved.id
        session.savedRequest = SaveWordRequest(
            historyId: saved.historyId,
            word: saved.word,
            contextSentence: saved.contextSentence,
            sourceLang: saved.sourceLang,
            targetLang: saved.targetLang,
            directTranslation: saved.directTranslation,
            contextualExplanation: saved.contextualExplanation,
            notes: saved.notes
        )
        session.phase = .complete
        return session
    }
}

extension StreamTranslation {
    init(payload: TranslationPayload) {
        self.init(
            directTranslation: payload.directTranslation,
            lemma: payload.lemma,
            partOfSpeech: payload.partOfSpeech,
            sourceLang: payload.sourceLang,
            pronunciation: payload.pronunciation,
            literalVsContextual: payload.literalVsContextual,
            grammarNote: payload.grammarNote
        )
    }
}
