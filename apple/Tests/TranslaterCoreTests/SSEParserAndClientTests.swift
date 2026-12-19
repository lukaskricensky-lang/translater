import Foundation
import os
import Testing
@testable import TranslaterCore

// MARK: - Mock URLProtocol for Client Tests

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let handlerLock = OSAllocatedUnfairLock<Handler?>(initialState: nil)

    static func setHandler(_ handler: Handler?) {
        handlerLock.withLock { $0 = handler }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handlerLock.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func makeMockSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockURLProtocol.self]
    return URLSession(configuration: config)
}

private func readRequestBody(_ request: URLRequest) -> Data? {
    if let body = request.httpBody {
        return body
    }
    guard let stream = request.httpBodyStream else {
        return nil
    }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count > 0 {
            data.append(buffer, count: count)
        } else {
            break
        }
    }
    return data
}

// MARK: - SSE & Model Tests

@Suite("SSE Parser and Client Tests", .serialized)
struct SSEParserAndClientTests {
    @Test("SSELineParser handles meta, translation, explanation_delta, done across arbitrary chunks")
    func sseParserChunkedStream() throws {
        let ssePayload = """
        : keepalive comment

        event: meta
        data: {"word":"pulled","contextSentence":"I can't believe he pulled it off!","targetLang":"Czech","provider":"mock","model":"mock-v1","cached":false}

        event: translation
        data: {"directTranslation":"zvládl / dokázal","lemma":"pull off","partOfSpeech":"phrasal verb","sourceLang":"English","pronunciation":"/pʊld/","literalVsContextual":"Literally pulled; idiomatically succeeded."}

        event: explanation_delta
        data: {"delta":"Here 'pulled' "}

        event: explanation_delta
        data: {"delta":"means he succeeded."}

        event: done
        data: {"id":"tr-1","word":"pulled","lemma":"pull off","partOfSpeech":"phrasal verb","pronunciation":"/pʊld/","sourceLang":"English","targetLang":"Czech","directTranslation":"zvládl / dokázal","literalVsContextual":"Literally pulled; idiomatically succeeded.","contextualExplanation":"Here 'pulled' means he succeeded.","grammarNote":"Past simple split by 'it'.","contextSentence":"I can't believe he pulled it off!","contextType":"video","provider":"mock","model":"mock-v1","cached":false,"createdAt":"2026-12-18T12:30:00.000Z"}

        """.replacingOccurrences(of: "\n", with: "\r\n")

        var parser = SSELineParser()
        var events: [StreamEvent] = []

        // Slice into irregular 7-character chunks splitting lines, CRLF, and JSON mid-token
        var index = ssePayload.startIndex
        while index < ssePayload.endIndex {
            let next = ssePayload.index(index, offsetBy: 7, limitedBy: ssePayload.endIndex) ?? ssePayload.endIndex
            let chunk = String(ssePayload[index..<next])
            events.append(contentsOf: try parser.feed(chunk: chunk))
            index = next
        }
        events.append(contentsOf: try parser.finish())

        try #require(events.count == 5)
        guard case .meta(let meta) = events[0] else {
            Issue.record("Expected .meta first")
            return
        }
        #expect(meta.word == "pulled")
        #expect(meta.targetLang == "Czech")

        guard case .translation(let tr) = events[1] else {
            Issue.record("Expected .translation second")
            return
        }
        #expect(tr.directTranslation == "zvládl / dokázal")
        #expect(tr.lemma == "pull off")

        guard case .explanationDelta(let d1) = events[2],
              case .explanationDelta(let d2) = events[3]
        else {
            Issue.record("Expected two explanation deltas")
            return
        }
        #expect(d1 + d2 == "Here 'pulled' means he succeeded.")

        guard case .done(let payload) = events[4] else {
            Issue.record("Expected .done last")
            return
        }
        #expect(payload.id == "tr-1")
        #expect(payload.contextType == .video)
    }

    @Test("SSELineParser decodes error events and multi-line data blocks")
    func sseParserErrorAndMultiline() throws {
        var parser = SSELineParser()
        let raw = """
        event: error
        data: {"code":"rate_limit",
        data: "message":"Gemini quota reached","retryable":true}

        """
        var events = try parser.feed(chunk: raw)
        events.append(contentsOf: try parser.finish())

        #expect(events.count == 1)
        #expect(
            events[0] == .error(
                StreamErrorPayload(code: "rate_limit", message: "Gemini quota reached", retryable: true)
            )
        )
    }

    @Test("AppSettingsPatch encodes omitted, explicit null, and non-null geminiApiKey distinctly")
    func settingsPatchTriStateCodable() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        // 1. Omitted key
        let omittedPatch = AppSettingsPatch(targetLanguage: "Czech")
        let omittedData = try encoder.encode(omittedPatch)
        let omittedObj = try JSONSerialization.jsonObject(with: omittedData) as? [String: Any]
        #expect(omittedObj?["targetLanguage"] as? String == "Czech")
        #expect(omittedObj?.keys.contains("geminiApiKey") == false)
        let decodedOmitted = try decoder.decode(AppSettingsPatch.self, from: omittedData)
        #expect(decodedOmitted.geminiApiKey == nil)

        // 2. Explicit null (clear stored key)
        let clearPatch = AppSettingsPatch(geminiApiKey: .some(nil))
        let clearData = try encoder.encode(clearPatch)
        let clearObj = try JSONSerialization.jsonObject(with: clearData) as? [String: Any]
        #expect(clearObj?.keys.contains("geminiApiKey") == true)
        #expect(clearObj?["geminiApiKey"] is NSNull)
        let decodedClear = try decoder.decode(AppSettingsPatch.self, from: clearData)
        #expect(decodedClear.geminiApiKey == .some(nil))

        // 3. Explicit string
        let setPatch = AppSettingsPatch(geminiApiKey: .some("AIzaSyTestKey1234"))
        let setData = try encoder.encode(setPatch)
        let decodedSet = try decoder.decode(AppSettingsPatch.self, from: setData)
        #expect(decodedSet.geminiApiKey == .some("AIzaSyTestKey1234"))
    }

    @Test("Models round-trip cleanly with exact camelCase backend JSON contract")
    func modelSchemaRoundTrip() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        let settingsJSON = """
        {
          "onboardingCompleted": true,
          "targetLanguage": "Czech",
          "sourceLanguage": "auto",
          "provider": "auto",
          "geminiModel": "auto-flash",
          "ollamaModel": "qwen3.5:9b",
          "ollamaBaseUrl": "http://127.0.0.1:11434",
          "fallbackToOllama": true,
          "explanationStyle": "concise",
          "shortcut": "Option+Space",
          "boardSide": "right",
          "hasGeminiApiKey": true,
          "geminiApiKeyHint": "AIza...9f3a",
          "updatedAt": "2026-12-18T12:30:00.000Z"
        }
        """
        let settings = try decoder.decode(AppSettings.self, from: Data(settingsJSON.utf8))
        #expect(settings.provider == .auto)
        #expect(settings.boardSide == .right)
        #expect(settings.geminiApiKeyHint == "AIza...9f3a")
        let reencodedSettings = try decoder.decode(AppSettings.self, from: try encoder.encode(settings))
        #expect(reencodedSettings == settings)

        let statusJSON = """
        {
          "activeProvider": "ollama",
          "providers": {
            "gemini": { "available": false, "configured": false, "models": [], "error": "Missing key" },
            "ollama": { "available": true, "models": ["qwen3.5:9b"], "activeModel": "qwen3.5:9b" },
            "mock": { "available": true, "models": ["mock-v1"] }
          }
        }
        """
        let status = try decoder.decode(ProvidersStatusResponse.self, from: Data(statusJSON.utf8))
        #expect(status.activeProvider == "ollama")
        #expect(status.ollama?.available == true)
        #expect(status.ollama?.models == ["qwen3.5:9b"])
        #expect(status.gemini?.error == "Missing key")
    }

    @Test("Backend wire variants (minimal StreamMeta, nested error, ProviderModelInfo array) decode cleanly")
    func backendWireCompatibility() throws {
        let decoder = JSONDecoder()

        var parser = SSELineParser()
        let sse = """
        event: meta
        data: {"provider":"mock","model":"mock-v1","cached":true}

        event: error
        data: {"statusCode":503,"error":{"code":"PROVIDER_UNAVAILABLE","message":"Ollama offline"}}

        """
        var events = try parser.feed(chunk: sse)
        events.append(contentsOf: try parser.finish())
        try #require(events.count == 2)
        #expect(events[0] == .meta(StreamMeta(provider: "mock", model: "mock-v1", cached: true)))
        #expect(events[1] == .error(StreamErrorPayload(code: "PROVIDER_UNAVAILABLE", message: "Ollama offline", retryable: true)))

        let statusJSON = """
        {
          "activeProvider": "ollama",
          "configuredProvider": "auto",
          "providers": {
            "gemini": {
              "provider": "gemini",
              "available": false,
              "configured": false,
              "activeModel": null,
              "reason": "GEMINI_API_KEY not set",
              "models": []
            },
            "ollama": {
              "provider": "ollama",
              "available": true,
              "configured": true,
              "activeModel": "qwen3.5:9b",
              "models": [
                { "id": "qwen3.5:9b", "displayName": "Qwen 3.5 9B", "recommended": true }
              ]
            },
            "mock": {
              "provider": "mock",
              "available": true,
              "configured": true,
              "activeModel": "mock-v1",
              "models": [
                { "id": "mock-v1", "displayName": "Deterministic Mock" }
              ]
            }
          }
        }
        """
        let decodedStatus = try decoder.decode(ProvidersStatusResponse.self, from: Data(statusJSON.utf8))
        #expect(decodedStatus.configuredProvider == "auto")
        #expect(decodedStatus.gemini?.error == "GEMINI_API_KEY not set")
        #expect(decodedStatus.ollama?.models == ["qwen3.5:9b"])
        #expect(decodedStatus.ollama?.modelInfos.first?.recommended == true)
    }

    @Test("TranslaterClient calls endpoints, decodes responses, and streams SSE events")
    func clientEndToEndWithMockURLProtocol() async throws {
        defer { MockURLProtocol.setHandler(nil) }

        let samplePayload = TranslationPayload(
            id: "hist-42",
            word: "grim",
            lemma: "grim",
            partOfSpeech: "adjective",
            pronunciation: "/ɡrɪm/",
            sourceLang: "English",
            targetLang: "Czech",
            directTranslation: "ponurý / chmurný",
            literalVsContextual: nil,
            contextualExplanation: "V tomto kontextu znamená vážnou a bezútěšnou situaci.",
            grammarNote: nil,
            contextSentence: "The situation looks grim.",
            contextType: .video,
            provider: "mock",
            model: "mock-v1",
            cached: false,
            createdAt: "2026-12-18T12:40:00.000Z"
        )

        MockURLProtocol.setHandler { request in
            let url = request.url!
            let method = request.httpMethod ?? "GET"
            let path = url.path

            func jsonResponse<T: Encodable>(_ value: T, status: Int = 200) throws -> (HTTPURLResponse, Data) {
                let data = try JSONEncoder().encode(value)
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (resp, data)
            }

            switch (method, path) {
            case ("GET", "/health"):
                return try jsonResponse(
                    HealthResponse(
                        status: "ok",
                        db: "ok",
                        activeProvider: "mock",
                        version: "0.1.0",
                        timestamp: "2026-12-18T12:40:00.000Z"
                    )
                )

            case ("GET", "/api/v1/providers/status"):
                return try jsonResponse(
                    ProvidersStatusResponse(
                        activeProvider: "mock",
                        gemini: ProviderStatusEntry(available: false, configured: false, models: [], error: "No key"),
                        ollama: ProviderStatusEntry(available: true, models: ["qwen3.5:9b"], activeModel: "qwen3.5:9b"),
                        mock: ProviderStatusEntry(available: true, models: ["mock-v1"], activeModel: "mock-v1")
                    )
                )

            case ("POST", "/api/v1/translate"):
                return try jsonResponse(samplePayload)

            case ("POST", "/api/v1/translate/stream"):
                let doneJSON = String(data: try JSONEncoder().encode(samplePayload), encoding: .utf8)!
                let sse = """
                event: meta
                data: {"word":"grim","contextSentence":"The situation looks grim.","targetLang":"Czech","provider":"mock","model":"mock-v1","cached":false}

                event: translation
                data: {"directTranslation":"ponurý / chmurný","lemma":"grim","partOfSpeech":"adjective","sourceLang":"English","pronunciation":"/ɡrɪm/","literalVsContextual":null}

                event: explanation_delta
                data: {"delta":"V tomto kontextu znamená vážnou "}

                event: explanation_delta
                data: {"delta":"a bezútěšnou situaci."}

                event: done
                data: \(doneJSON)

                """
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream"]
                )!
                return (resp, Data(sse.utf8))

            case ("GET", "/api/v1/settings"):
                return try jsonResponse(
                    AppSettings(
                        onboardingCompleted: true,
                        targetLanguage: "Czech",
                        sourceLanguage: "auto",
                        provider: .auto,
                        geminiModel: "auto-flash",
                        ollamaModel: "auto",
                        ollamaBaseUrl: "http://127.0.0.1:11434",
                        fallbackToOllama: true,
                        explanationStyle: .concise,
                        shortcut: "Option+Space",
                        boardSide: .right,
                        hasGeminiApiKey: true,
                        geminiApiKeyHint: "AIza...9f3a",
                        updatedAt: "2026-12-18T12:40:00.000Z"
                    )
                )

            case ("PATCH", "/api/v1/settings"):
                let body = readRequestBody(request) ?? Data()
                let obj = try JSONSerialization.jsonObject(with: body) as? [String: Any]
                #expect(obj?["geminiApiKey"] is NSNull)
                return try jsonResponse(
                    AppSettings(
                        onboardingCompleted: true,
                        targetLanguage: "Czech",
                        sourceLanguage: "auto",
                        provider: .auto,
                        geminiModel: "auto-flash",
                        ollamaModel: "auto",
                        ollamaBaseUrl: "http://127.0.0.1:11434",
                        fallbackToOllama: true,
                        explanationStyle: .concise,
                        shortcut: "Option+Space",
                        boardSide: .right,
                        hasGeminiApiKey: false,
                        geminiApiKeyHint: nil,
                        updatedAt: "2026-12-18T12:41:00.000Z"
                    )
                )

            case ("GET", "/api/v1/history"):
                #expect(url.query?.contains("q=grim") == true)
                return try jsonResponse(PaginatedHistory(items: [samplePayload], total: 1))

            case ("PATCH", "/api/v1/history/hist-42"):
                let body = readRequestBody(request) ?? Data()
                let decodedReq = try JSONDecoder().decode(UpdateHistoryRequest.self, from: body)
                #expect(decodedReq.word == "pulled")
                #expect(decodedReq.retranslate == true)
                let updatedPayload = TranslationPayload(
                    id: "hist-42",
                    word: "pulled",
                    lemma: "pull off",
                    partOfSpeech: "phrasal verb",
                    pronunciation: "/pʊld/",
                    sourceLang: "English",
                    targetLang: "Czech",
                    directTranslation: "zvládl / dokázal",
                    literalVsContextual: nil,
                    contextualExplanation: "Zvládl to na poslední chvíli.",
                    grammarNote: nil,
                    contextSentence: "The situation looks grim.",
                    contextType: .video,
                    provider: "mock",
                    model: "mock-v1",
                    cached: false,
                    createdAt: "2026-12-18T12:40:00.000Z"
                )
                return try jsonResponse(updatedPayload)

            case ("GET", "/api/v1/saved"):
                #expect(url.query?.contains("q=grim") == true)
                let saved = SavedWord(
                    id: "sav-1",
                    historyId: "hist-42",
                    word: "grim",
                    contextSentence: "The situation looks grim.",
                    sourceLang: "English",
                    targetLang: "Czech",
                    directTranslation: "ponurý / chmurný",
                    contextualExplanation: "V tomto kontextu znamená vážnou a bezútěšnou situaci.",
                    notes: "Great word",
                    createdAt: "2026-12-18T12:42:00.000Z"
                )
                return try jsonResponse(PaginatedSaved(items: [saved], total: 1))

            case ("POST", "/api/v1/saved"):
                let saved = SavedWord(
                    id: "sav-1",
                    historyId: "hist-42",
                    word: "grim",
                    contextSentence: "The situation looks grim.",
                    sourceLang: "English",
                    targetLang: "Czech",
                    directTranslation: "ponurý / chmurný",
                    contextualExplanation: "V tomto kontextu znamená vážnou a bezútěšnou situaci.",
                    notes: "Great word",
                    createdAt: "2026-12-18T12:42:00.000Z"
                )
                return try jsonResponse(saved, status: 201)

            case ("PATCH", "/api/v1/saved/sav-1"):
                let saved = SavedWord(
                    id: "sav-1",
                    historyId: "hist-42",
                    word: "grim",
                    contextSentence: "The situation looks grim.",
                    sourceLang: "English",
                    targetLang: "Czech",
                    directTranslation: "ponurý / chmurný",
                    contextualExplanation: "V tomto kontextu znamená vážnou a bezútěšnou situaci.",
                    notes: "Updated note",
                    createdAt: "2026-12-18T12:42:00.000Z"
                )
                return try jsonResponse(saved)

            case ("DELETE", "/api/v1/saved/sav-1"):
                let resp = HTTPURLResponse(url: url, statusCode: 204, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data())

            default:
                let errData = Data(#"{"code":"not_found","message":"Route not found"}"#.utf8)
                let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, errData)
            }
        }

        let client = TranslaterClient(
            baseURL: URL(string: "http://127.0.0.1:8787")!,
            session: makeMockSession()
        )

        let health = try await client.health()
        #expect(health.status == "ok")

        let providers = try await client.providerStatus()
        #expect(providers.activeProvider == "mock")
        #expect(providers.ollama?.models == ["qwen3.5:9b"])

        let translated = try await client.translate(
            TranslateRequest(word: "grim", contextSentence: "The situation looks grim.", contextType: .video)
        )
        #expect(translated.directTranslation == "ponurý / chmurný")

        var streamedEvents: [StreamEvent] = []
        for try await event in client.translateStream(
            TranslateRequest(word: "grim", contextSentence: "The situation looks grim.", contextType: .video)
        ) {
            streamedEvents.append(event)
        }
        try #require(streamedEvents.count == 5)
        if case .explanationDelta(let delta) = streamedEvents[2] {
            #expect(delta.contains("vážnou"))
        } else {
            Issue.record("Expected Czech UTF-8 explanation delta")
        }

        let initialSettings = try await client.getSettings()
        #expect(initialSettings.hasGeminiApiKey == true)

        let cleared = try await client.updateSettings(AppSettingsPatch(geminiApiKey: .some(nil)))
        #expect(cleared.hasGeminiApiKey == false)

        let history = try await client.getHistory(limit: 20, offset: 0, q: "grim")
        #expect(history.total == 1)
        #expect(history.items.first?.id == "hist-42")

        let updatedHistory = try await client.updateHistory(
            id: "hist-42",
            UpdateHistoryRequest(word: "pulled", retranslate: true)
        )
        #expect(updatedHistory.id == "hist-42")
        #expect(updatedHistory.word == "pulled")
        #expect(updatedHistory.directTranslation == "zvládl / dokázal")

        let saved = try await client.saveWord(SaveWordRequest(from: samplePayload, notes: "Great word"))
        #expect(saved.id == "sav-1")

        let savedList = try await client.getSaved(limit: 10, offset: 0, q: "grim")
        #expect(savedList.total == 1)
        #expect(savedList.items.first?.word == "grim")

        let updatedSaved = try await client.updateSaved(id: "sav-1", notes: "Updated note")
        #expect(updatedSaved.notes == "Updated note")

        try await client.deleteSaved(id: "sav-1")

        do {
            try await client.deleteHistory(id: "missing")
            Issue.record("Expected 404 error")
        } catch let error as TranslaterClientError {
            guard case .httpError(let statusCode, let code, _) = error else {
                Issue.record("Unexpected error case: \(error)")
                return
            }
            #expect(statusCode == 404)
            #expect(code == "not_found")
        }
    }
}
