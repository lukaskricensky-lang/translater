import Foundation

// MARK: - Domain Enums

public enum ContextType: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case video
    case browser
    case app
    case manual
    case ocr
}

public enum ProviderName: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case auto
    case gemini
    case ollama
    case mock
}

public enum ExplanationStyle: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case concise
    case detailed
}

public enum BoardSide: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case left
    case right
}

// MARK: - Translation Request & Payload

public struct TranslateRequest: Codable, Sendable, Equatable {
    public let word: String
    public let contextSentence: String
    public let contextType: ContextType
    public let sourceLang: String
    public let targetLang: String?
    public let forceRefresh: Bool

    public init(
        word: String,
        contextSentence: String = "",
        contextType: ContextType = .manual,
        sourceLang: String = "auto",
        targetLang: String? = nil,
        forceRefresh: Bool = false
    ) {
        self.word = word
        self.contextSentence = contextSentence
        self.contextType = contextType
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.forceRefresh = forceRefresh
    }
}

public struct TranslationPayload: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let word: String
    public let lemma: String?
    public let partOfSpeech: String?
    public let pronunciation: String?
    public let sourceLang: String
    public let targetLang: String
    public let directTranslation: String
    public let literalVsContextual: String?
    public let contextualExplanation: String
    public let grammarNote: String?
    public let contextSentence: String
    public let contextType: ContextType
    public let provider: String
    public let model: String
    public let cached: Bool
    public let createdAt: String

    public init(
        id: String,
        word: String,
        lemma: String? = nil,
        partOfSpeech: String? = nil,
        pronunciation: String? = nil,
        sourceLang: String,
        targetLang: String,
        directTranslation: String,
        literalVsContextual: String? = nil,
        contextualExplanation: String,
        grammarNote: String? = nil,
        contextSentence: String,
        contextType: ContextType,
        provider: String,
        model: String,
        cached: Bool,
        createdAt: String
    ) {
        self.id = id
        self.word = word
        self.lemma = lemma
        self.partOfSpeech = partOfSpeech
        self.pronunciation = pronunciation
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.directTranslation = directTranslation
        self.literalVsContextual = literalVsContextual
        self.contextualExplanation = contextualExplanation
        self.grammarNote = grammarNote
        self.contextSentence = contextSentence
        self.contextType = contextType
        self.provider = provider
        self.model = model
        self.cached = cached
        self.createdAt = createdAt
    }
}

// MARK: - SSE Event Payloads

public struct StreamMeta: Codable, Sendable, Equatable {
    public let word: String?
    public let contextSentence: String?
    public let targetLang: String?
    public let provider: String
    public let model: String
    public let cached: Bool

    public init(
        word: String? = nil,
        contextSentence: String? = nil,
        targetLang: String? = nil,
        provider: String,
        model: String,
        cached: Bool
    ) {
        self.word = word
        self.contextSentence = contextSentence
        self.targetLang = targetLang
        self.provider = provider
        self.model = model
        self.cached = cached
    }
}

public struct StreamTranslation: Codable, Sendable, Equatable {
    public let directTranslation: String
    public let lemma: String?
    public let partOfSpeech: String?
    public let sourceLang: String
    public let pronunciation: String?
    public let literalVsContextual: String?
    public let grammarNote: String?

    public init(
        directTranslation: String,
        lemma: String? = nil,
        partOfSpeech: String? = nil,
        sourceLang: String,
        pronunciation: String? = nil,
        literalVsContextual: String? = nil,
        grammarNote: String? = nil
    ) {
        self.directTranslation = directTranslation
        self.lemma = lemma
        self.partOfSpeech = partOfSpeech
        self.sourceLang = sourceLang
        self.pronunciation = pronunciation
        self.literalVsContextual = literalVsContextual
        self.grammarNote = grammarNote
    }
}

public struct StreamExplanationDelta: Codable, Sendable, Equatable {
    public let delta: String

    public init(delta: String) {
        self.delta = delta
    }
}

public struct StreamErrorPayload: Codable, Sendable, Equatable, Error {
    public let code: String
    public let message: String
    public let retryable: Bool

    public init(code: String, message: String, retryable: Bool) {
        self.code = code
        self.message = message
        self.retryable = retryable
    }

    private enum CodingKeys: String, CodingKey {
        case code
        case message
        case retryable
        case statusCode
        case error
    }

    private struct NestedError: Decodable {
        let code: String
        let message: String
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let statusCode = try container.decodeIfPresent(Int.self, forKey: .statusCode)

        if let nested = try container.decodeIfPresent(NestedError.self, forKey: .error) {
            self.code = nested.code
            self.message = nested.message
            self.retryable = try container.decodeIfPresent(Bool.self, forKey: .retryable)
                ?? (statusCode == 429 || statusCode == 503 || nested.code == "RATE_LIMIT_EXCEEDED")
        } else {
            self.code = try container.decode(String.self, forKey: .code)
            self.message = try container.decode(String.self, forKey: .message)
            self.retryable = try container.decodeIfPresent(Bool.self, forKey: .retryable)
                ?? (statusCode == 429 || statusCode == 503)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(code, forKey: .code)
        try container.encode(message, forKey: .message)
        try container.encode(retryable, forKey: .retryable)
    }
}

public enum StreamEvent: Sendable, Equatable {
    case meta(StreamMeta)
    case translation(StreamTranslation)
    case explanationDelta(String)
    case done(TranslationPayload)
    case error(StreamErrorPayload)
}

// MARK: - Settings

public struct AppSettings: Codable, Sendable, Equatable {
    public let onboardingCompleted: Bool
    public let targetLanguage: String
    public let sourceLanguage: String
    public let provider: ProviderName
    public let geminiModel: String
    public let ollamaModel: String
    public let ollamaBaseUrl: String
    public let fallbackToOllama: Bool
    public let explanationStyle: ExplanationStyle
    public let shortcut: String
    public let boardSide: BoardSide
    public let hasGeminiApiKey: Bool
    public let geminiApiKeyHint: String?
    public let updatedAt: String

    public init(
        onboardingCompleted: Bool,
        targetLanguage: String,
        sourceLanguage: String,
        provider: ProviderName,
        geminiModel: String,
        ollamaModel: String,
        ollamaBaseUrl: String,
        fallbackToOllama: Bool,
        explanationStyle: ExplanationStyle,
        shortcut: String,
        boardSide: BoardSide,
        hasGeminiApiKey: Bool,
        geminiApiKeyHint: String?,
        updatedAt: String
    ) {
        self.onboardingCompleted = onboardingCompleted
        self.targetLanguage = targetLanguage
        self.sourceLanguage = sourceLanguage
        self.provider = provider
        self.geminiModel = geminiModel
        self.ollamaModel = ollamaModel
        self.ollamaBaseUrl = ollamaBaseUrl
        self.fallbackToOllama = fallbackToOllama
        self.explanationStyle = explanationStyle
        self.shortcut = shortcut
        self.boardSide = boardSide
        self.hasGeminiApiKey = hasGeminiApiKey
        self.geminiApiKeyHint = geminiApiKeyHint
        self.updatedAt = updatedAt
    }
}

/// Partial update payload for `PATCH /api/v1/settings`.
///
/// `geminiApiKey` uses tri-state semantics:
/// - `nil`: omitted in JSON (leave existing key unchanged)
/// - `.some(nil)`: encoded as explicit `"geminiApiKey": null` (clear stored key)
/// - `.some(.some(value))`: encoded as string (update stored key)
public struct AppSettingsPatch: Codable, Sendable, Equatable {
    public var onboardingCompleted: Bool?
    public var targetLanguage: String?
    public var sourceLanguage: String?
    public var provider: ProviderName?
    public var geminiModel: String?
    public var ollamaModel: String?
    public var ollamaBaseUrl: String?
    public var fallbackToOllama: Bool?
    public var explanationStyle: ExplanationStyle?
    public var shortcut: String?
    public var boardSide: BoardSide?
    public var geminiApiKey: String??

    public init(
        onboardingCompleted: Bool? = nil,
        targetLanguage: String? = nil,
        sourceLanguage: String? = nil,
        provider: ProviderName? = nil,
        geminiModel: String? = nil,
        ollamaModel: String? = nil,
        ollamaBaseUrl: String? = nil,
        fallbackToOllama: Bool? = nil,
        explanationStyle: ExplanationStyle? = nil,
        shortcut: String? = nil,
        boardSide: BoardSide? = nil,
        geminiApiKey: String?? = nil
    ) {
        self.onboardingCompleted = onboardingCompleted
        self.targetLanguage = targetLanguage
        self.sourceLanguage = sourceLanguage
        self.provider = provider
        self.geminiModel = geminiModel
        self.ollamaModel = ollamaModel
        self.ollamaBaseUrl = ollamaBaseUrl
        self.fallbackToOllama = fallbackToOllama
        self.explanationStyle = explanationStyle
        self.shortcut = shortcut
        self.boardSide = boardSide
        self.geminiApiKey = geminiApiKey
    }

    private enum CodingKeys: String, CodingKey {
        case onboardingCompleted
        case targetLanguage
        case sourceLanguage
        case provider
        case geminiModel
        case ollamaModel
        case ollamaBaseUrl
        case fallbackToOllama
        case explanationStyle
        case shortcut
        case boardSide
        case geminiApiKey
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.onboardingCompleted = try container.decodeIfPresent(Bool.self, forKey: .onboardingCompleted)
        self.targetLanguage = try container.decodeIfPresent(String.self, forKey: .targetLanguage)
        self.sourceLanguage = try container.decodeIfPresent(String.self, forKey: .sourceLanguage)
        self.provider = try container.decodeIfPresent(ProviderName.self, forKey: .provider)
        self.geminiModel = try container.decodeIfPresent(String.self, forKey: .geminiModel)
        self.ollamaModel = try container.decodeIfPresent(String.self, forKey: .ollamaModel)
        self.ollamaBaseUrl = try container.decodeIfPresent(String.self, forKey: .ollamaBaseUrl)
        self.fallbackToOllama = try container.decodeIfPresent(Bool.self, forKey: .fallbackToOllama)
        self.explanationStyle = try container.decodeIfPresent(ExplanationStyle.self, forKey: .explanationStyle)
        self.shortcut = try container.decodeIfPresent(String.self, forKey: .shortcut)
        self.boardSide = try container.decodeIfPresent(BoardSide.self, forKey: .boardSide)

        if container.contains(.geminiApiKey) {
            let value = try container.decodeIfPresent(String.self, forKey: .geminiApiKey)
            self.geminiApiKey = .some(value)
        } else {
            self.geminiApiKey = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(onboardingCompleted, forKey: .onboardingCompleted)
        try container.encodeIfPresent(targetLanguage, forKey: .targetLanguage)
        try container.encodeIfPresent(sourceLanguage, forKey: .sourceLanguage)
        try container.encodeIfPresent(provider, forKey: .provider)
        try container.encodeIfPresent(geminiModel, forKey: .geminiModel)
        try container.encodeIfPresent(ollamaModel, forKey: .ollamaModel)
        try container.encodeIfPresent(ollamaBaseUrl, forKey: .ollamaBaseUrl)
        try container.encodeIfPresent(fallbackToOllama, forKey: .fallbackToOllama)
        try container.encodeIfPresent(explanationStyle, forKey: .explanationStyle)
        try container.encodeIfPresent(shortcut, forKey: .shortcut)
        try container.encodeIfPresent(boardSide, forKey: .boardSide)

        if let keyPatch = geminiApiKey {
            if let keyValue = keyPatch {
                try container.encode(keyValue, forKey: .geminiApiKey)
            } else {
                try container.encodeNil(forKey: .geminiApiKey)
            }
        }
    }
}

// MARK: - Saved Words & Pagination

public struct SavedWord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let historyId: String?
    public let word: String
    public let contextSentence: String
    public let sourceLang: String
    public let targetLang: String
    public let directTranslation: String
    public let contextualExplanation: String
    public let notes: String?
    public let createdAt: String

    public init(
        id: String,
        historyId: String? = nil,
        word: String,
        contextSentence: String,
        sourceLang: String,
        targetLang: String,
        directTranslation: String,
        contextualExplanation: String,
        notes: String? = nil,
        createdAt: String
    ) {
        self.id = id
        self.historyId = historyId
        self.word = word
        self.contextSentence = contextSentence
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.directTranslation = directTranslation
        self.contextualExplanation = contextualExplanation
        self.notes = notes
        self.createdAt = createdAt
    }
}

public struct SaveWordRequest: Codable, Sendable, Equatable {
    public let historyId: String?
    public let word: String
    public let contextSentence: String
    public let sourceLang: String
    public let targetLang: String
    public let directTranslation: String
    public let contextualExplanation: String
    public let notes: String?

    public init(
        historyId: String? = nil,
        word: String,
        contextSentence: String,
        sourceLang: String,
        targetLang: String,
        directTranslation: String,
        contextualExplanation: String,
        notes: String? = nil
    ) {
        self.historyId = historyId
        self.word = word
        self.contextSentence = contextSentence
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.directTranslation = directTranslation
        self.contextualExplanation = contextualExplanation
        self.notes = notes
    }

    public init(from payload: TranslationPayload, notes: String? = nil) {
        self.init(
            historyId: payload.id,
            word: payload.word,
            contextSentence: payload.contextSentence,
            sourceLang: payload.sourceLang,
            targetLang: payload.targetLang,
            directTranslation: payload.directTranslation,
            contextualExplanation: payload.contextualExplanation,
            notes: notes
        )
    }
}

public struct UpdateSavedWordRequest: Codable, Sendable, Equatable {
    public let notes: String?

    public init(notes: String?) {
        self.notes = notes
    }
}

public struct UpdateHistoryRequest: Codable, Sendable, Equatable {
    public let word: String?
    public let contextSentence: String?
    public let directTranslation: String?
    public let contextualExplanation: String?
    public let retranslate: Bool?

    public init(
        word: String? = nil,
        contextSentence: String? = nil,
        directTranslation: String? = nil,
        contextualExplanation: String? = nil,
        retranslate: Bool? = nil
    ) {
        self.word = word
        self.contextSentence = contextSentence
        self.directTranslation = directTranslation
        self.contextualExplanation = contextualExplanation
        self.retranslate = retranslate
    }
}

public struct PaginatedHistory: Codable, Sendable, Equatable {
    public let items: [TranslationPayload]
    public let total: Int

    public init(items: [TranslationPayload], total: Int) {
        self.items = items
        self.total = total
    }
}

public struct PaginatedSaved: Codable, Sendable, Equatable {
    public let items: [SavedWord]
    public let total: Int

    public init(items: [SavedWord], total: Int) {
        self.items = items
        self.total = total
    }
}

// MARK: - Health & Provider Status

public struct HealthResponse: Codable, Sendable, Equatable {
    public let status: String
    public let db: String
    public let activeProvider: String?
    public let version: String
    public let timestamp: String

    public init(
        status: String,
        db: String,
        activeProvider: String?,
        version: String,
        timestamp: String
    ) {
        self.status = status
        self.db = db
        self.activeProvider = activeProvider
        self.version = version
        self.timestamp = timestamp
    }
}

public struct ProviderModelInfo: Codable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let recommended: Bool?

    public init(id: String, displayName: String, recommended: Bool? = nil) {
        self.id = id
        self.displayName = displayName
        self.recommended = recommended
    }
}

public struct ProviderStatusEntry: Codable, Sendable, Equatable {
    public let available: Bool
    public let configured: Bool?
    public let models: [String]
    public let modelInfos: [ProviderModelInfo]
    public let activeModel: String?
    public let error: String?

    public init(
        available: Bool,
        configured: Bool? = nil,
        models: [String] = [],
        modelInfos: [ProviderModelInfo] = [],
        activeModel: String? = nil,
        error: String? = nil
    ) {
        self.available = available
        self.configured = configured
        self.models = models
        self.modelInfos = modelInfos.isEmpty
            ? models.map { ProviderModelInfo(id: $0, displayName: $0) }
            : modelInfos
        self.activeModel = activeModel
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case available
        case ok
        case configured
        case models
        case activeModel
        case error
        case reason
        case message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let available = try container.decodeIfPresent(Bool.self, forKey: .available) {
            self.available = available
        } else if let ok = try container.decodeIfPresent(Bool.self, forKey: .ok) {
            self.available = ok
        } else {
            self.available = false
        }
        self.configured = try container.decodeIfPresent(Bool.self, forKey: .configured)

        if let infos = try? container.decodeIfPresent([ProviderModelInfo].self, forKey: .models) {
            self.modelInfos = infos
            self.models = infos.map(\.id)
        } else if let stringModels = try? container.decodeIfPresent([String].self, forKey: .models) {
            self.models = stringModels
            self.modelInfos = stringModels.map { ProviderModelInfo(id: $0, displayName: $0) }
        } else {
            self.models = []
            self.modelInfos = []
        }

        self.activeModel = try container.decodeIfPresent(String.self, forKey: .activeModel)
        let reasonVal = try container.decodeIfPresent(String.self, forKey: .reason)
        let errorVal = try container.decodeIfPresent(String.self, forKey: .error)
        let messageVal = try container.decodeIfPresent(String.self, forKey: .message)
        self.error = reasonVal ?? errorVal ?? messageVal
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(available, forKey: .available)
        try container.encodeIfPresent(configured, forKey: .configured)
        try container.encode(models, forKey: .models)
        try container.encodeIfPresent(activeModel, forKey: .activeModel)
        try container.encodeIfPresent(error, forKey: .error)
    }
}

public struct ProvidersStatusResponse: Codable, Sendable, Equatable {
    public let activeProvider: String?
    public let configuredProvider: String?
    public let gemini: ProviderStatusEntry?
    public let ollama: ProviderStatusEntry?
    public let mock: ProviderStatusEntry?

    public init(
        activeProvider: String? = nil,
        configuredProvider: String? = nil,
        gemini: ProviderStatusEntry? = nil,
        ollama: ProviderStatusEntry? = nil,
        mock: ProviderStatusEntry? = nil
    ) {
        self.activeProvider = activeProvider
        self.configuredProvider = configuredProvider
        self.gemini = gemini
        self.ollama = ollama
        self.mock = mock
    }

    private enum CodingKeys: String, CodingKey {
        case activeProvider
        case configuredProvider
        case gemini
        case ollama
        case mock
        case providers
    }

    private enum NestedProvidersKeys: String, CodingKey {
        case gemini
        case ollama
        case mock
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.activeProvider = try container.decodeIfPresent(String.self, forKey: .activeProvider)
        self.configuredProvider = try container.decodeIfPresent(String.self, forKey: .configuredProvider)

        var decodedGemini = try container.decodeIfPresent(ProviderStatusEntry.self, forKey: .gemini)
        var decodedOllama = try container.decodeIfPresent(ProviderStatusEntry.self, forKey: .ollama)
        var decodedMock = try container.decodeIfPresent(ProviderStatusEntry.self, forKey: .mock)

        if container.contains(.providers),
           let nested = try? container.nestedContainer(keyedBy: NestedProvidersKeys.self, forKey: .providers) {
            if decodedGemini == nil {
                decodedGemini = try nested.decodeIfPresent(ProviderStatusEntry.self, forKey: .gemini)
            }
            if decodedOllama == nil {
                decodedOllama = try nested.decodeIfPresent(ProviderStatusEntry.self, forKey: .ollama)
            }
            if decodedMock == nil {
                decodedMock = try nested.decodeIfPresent(ProviderStatusEntry.self, forKey: .mock)
            }
        }

        self.gemini = decodedGemini
        self.ollama = decodedOllama
        self.mock = decodedMock
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(activeProvider, forKey: .activeProvider)
        try container.encodeIfPresent(configuredProvider, forKey: .configuredProvider)
        try container.encodeIfPresent(gemini, forKey: .gemini)
        try container.encodeIfPresent(ollama, forKey: .ollama)
        try container.encodeIfPresent(mock, forKey: .mock)
    }
}
