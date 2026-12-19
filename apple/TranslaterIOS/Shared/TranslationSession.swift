import Foundation
import Observation
import TranslaterCore

/// Everything the result card shows, built up incrementally from SSE frames.
struct StreamingResult: Identifiable, Equatable {
    let id = UUID()
    var word: String
    var contextSentence: String
    var meta: StreamMeta?
    var header: StreamTranslation?
    var explanation: String = ""
    var payload: TranslationPayload?
    var errorMessage: String?
    var isStreaming: Bool
    /// The user stopped the stream; whatever arrived so far stays visible.
    var isCancelled = false
    var contextType: ContextType = .manual

    init(word: String, contextSentence: String, contextType: ContextType = .manual) {
        self.word = word
        self.contextSentence = contextSentence
        self.contextType = contextType
        self.isStreaming = true
    }

    /// A finished result, e.g. opened from History.
    init(payload: TranslationPayload) {
        self.word = payload.word
        self.contextSentence = payload.contextSentence
        self.explanation = payload.contextualExplanation
        self.payload = payload
        self.isStreaming = false
    }

    var directTranslation: String? { payload?.directTranslation ?? header?.directTranslation }
    var lemma: String? { payload?.lemma ?? header?.lemma }
    var partOfSpeech: String? { payload?.partOfSpeech ?? header?.partOfSpeech }
    var pronunciation: String? { payload?.pronunciation ?? header?.pronunciation }
    var sourceLang: String? { payload?.sourceLang ?? header?.sourceLang }
    var literalVsContextual: String? { payload?.literalVsContextual ?? header?.literalVsContextual }
    var grammarNote: String? { payload?.grammarNote ?? header?.grammarNote }
    var cached: Bool { payload?.cached ?? meta?.cached ?? false }
    var providerLabel: String? {
        if let payload { return "\(payload.provider) · \(payload.model)" }
        if let meta { return "\(meta.provider) · \(meta.model)" }
        return nil
    }
}

/// Runs one streaming translation at a time; starting a new one cancels the previous stream.
///
/// The target language is never sent from here: the backend applies `settings.targetLanguage`.
@Observable
@MainActor
final class TranslationSession {
    private(set) var result: StreamingResult?
    private var task: Task<Void, Never>?

    func start(client: TranslaterClient, word: String, contextSentence: String, contextType: ContextType) {
        task?.cancel()
        let trimmedWord = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWord.isEmpty else { return }
        let context = contextSentence.trimmingCharacters(in: .whitespacesAndNewlines)

        result = StreamingResult(word: trimmedWord, contextSentence: context, contextType: contextType)
        let request = TranslateRequest(word: trimmedWord, contextSentence: context, contextType: contextType)

        task = Task { [weak self] in
            do {
                for try await event in client.translateStream(request) {
                    guard let self, !Task.isCancelled else { return }
                    self.apply(event)
                }
                guard let self, !Task.isCancelled else { return }
                if self.result?.isStreaming == true {
                    self.fail("The connection closed before the translation finished.")
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    func show(_ payload: TranslationPayload) {
        task?.cancel()
        result = StreamingResult(payload: payload)
    }

    /// Stops the in-flight stream. A result that was still streaming is kept and marked cancelled.
    func cancel() {
        task?.cancel()
        task = nil
        if result?.isStreaming == true {
            result?.isStreaming = false
            result?.isCancelled = true
        }
    }

    private func apply(_ event: StreamEvent) {
        guard var current = result else { return }
        switch event {
        case .meta(let meta):
            current.meta = meta
        case .translation(let header):
            current.header = header
        case .explanationDelta(let delta):
            current.explanation += delta
        case .done(let payload):
            current.payload = payload
            current.word = payload.word
            if !payload.contextualExplanation.isEmpty {
                current.explanation = payload.contextualExplanation
            }
            current.isStreaming = false
        case .error(let error):
            current.errorMessage = error.message
            current.isStreaming = false
        }
        result = current
    }

    private func fail(_ message: String) {
        result?.errorMessage = message
        result?.isStreaming = false
    }
}
