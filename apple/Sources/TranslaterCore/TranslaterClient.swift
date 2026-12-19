import Foundation

// MARK: - Client Errors

public enum TranslaterClientError: Error, Sendable, Equatable, LocalizedError {
    case invalidURL(String)
    case invalidResponse
    case httpError(statusCode: Int, code: String?, message: String)
    case decodingError(String)
    case sseParseError(String)
    case streamError(StreamErrorPayload)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "Invalid backend URL: \(url)"
        case .invalidResponse:
            return "Invalid HTTP response from backend."
        case .httpError(let statusCode, let code, let message):
            if let code, !code.isEmpty {
                return "Backend HTTP \(statusCode) (\(code)): \(message)"
            }
            return "Backend HTTP \(statusCode): \(message)"
        case .decodingError(let details):
            return "Failed to decode response: \(details)"
        case .sseParseError(let details):
            return "Failed to parse SSE stream: \(details)"
        case .streamError(let payload):
            return "Stream error (\(payload.code)): \(payload.message)"
        }
    }
}

// MARK: - Incremental SSE Line Parser

/// Stateful Server-Sent Events parser that converts raw SSE lines or arbitrary text chunks
/// into strongly typed `StreamEvent` values.
public struct SSELineParser: Sendable {
    private var lineBuffer: String = ""
    private var currentEvent: String?
    private var dataLines: [String] = []
    private let decoder: JSONDecoder

    public init() {
        self.decoder = JSONDecoder()
    }

    /// Feeds a single line (without trailing `\n` or `\r\n`) into the SSE state machine.
    /// Returns a `StreamEvent` when an empty delimiter line dispatches an accumulated event.
    public mutating func feedLine(_ rawLine: String) throws -> StreamEvent? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine

        if line.isEmpty {
            return try dispatchEvent()
        }

        // Ignore SSE comments (`: keepalive`)
        if line.hasPrefix(":") {
            return nil
        }

        let field: String
        let value: String
        if let colonIndex = line.firstIndex(of: ":") {
            field = String(line[..<colonIndex])
            let afterColon = line.index(after: colonIndex)
            if afterColon < line.endIndex && line[afterColon] == " " {
                value = String(line[line.index(after: afterColon)...])
            } else {
                value = String(line[afterColon...])
            }
        } else {
            field = line
            value = ""
        }

        switch field {
        case "event":
            currentEvent = value
        case "data":
            dataLines.append(value)
        case "id", "retry":
            break
        default:
            break
        }

        return nil
    }

    /// Feeds an arbitrary chunk of UTF-8 text (which may split lines or events mid-frame)
    /// and returns all completed `StreamEvent` instances produced so far.
    public mutating func feed(chunk: String) throws -> [StreamEvent] {
        var events: [StreamEvent] = []
        lineBuffer.append(chunk)

        // Search UTF-8 code units directly: Swift `String.range(of: "\n")` treats "\r\n" as a
        // single grapheme cluster and therefore skips CRLF line breaks.
        while let newlineIdx = lineBuffer.utf8.firstIndex(of: 0x0A) {
            var line = String(lineBuffer[..<newlineIdx])
            let afterNewline = lineBuffer.utf8.index(after: newlineIdx)
            lineBuffer.removeSubrange(lineBuffer.startIndex..<afterNewline)
            if line.hasSuffix("\r") {
                line.removeLast()
            }
            if let event = try feedLine(line) {
                events.append(event)
            }
        }

        return events
    }

    /// Flushes any buffered trailing line and pending SSE event when the stream reaches EOF.
    public mutating func finish() throws -> [StreamEvent] {
        var events: [StreamEvent] = []
        if !lineBuffer.isEmpty {
            var trailing = lineBuffer
            lineBuffer = ""
            if trailing.hasSuffix("\r") {
                trailing.removeLast()
            }
            if let event = try feedLine(trailing) {
                events.append(event)
            }
        }
        if let finalEvent = try dispatchEvent() {
            events.append(finalEvent)
        }
        return events
    }

    private mutating func dispatchEvent() throws -> StreamEvent? {
        defer {
            currentEvent = nil
            dataLines.removeAll(keepingCapacity: true)
        }

        guard !dataLines.isEmpty else {
            return nil
        }

        let payloadString = dataLines.joined(separator: "\n")
        guard let data = payloadString.data(using: .utf8) else {
            throw TranslaterClientError.sseParseError("Event payload is not valid UTF-8.")
        }

        let eventName = (currentEvent ?? "message").trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            switch eventName {
            case "meta":
                return .meta(try decoder.decode(StreamMeta.self, from: data))
            case "translation":
                return .translation(try decoder.decode(StreamTranslation.self, from: data))
            case "explanation_delta":
                let deltaPayload = try decoder.decode(StreamExplanationDelta.self, from: data)
                return .explanationDelta(deltaPayload.delta)
            case "done":
                return .done(try decoder.decode(TranslationPayload.self, from: data))
            case "error":
                return .error(try decoder.decode(StreamErrorPayload.self, from: data))
            default:
                // Unknown custom event types are safely ignored rather than breaking stream consumption.
                return nil
            }
        } catch {
            throw TranslaterClientError.sseParseError(
                "Failed to decode SSE '\(eventName)' payload: \(error.localizedDescription)"
            )
        }
    }
}

// MARK: - HTTP Error Body Helper

private struct BackendErrorEnvelope: Decodable {
    let error: InnerError?
    let code: String?
    let message: String?

    struct InnerError: Decodable {
        let code: String?
        let message: String?
    }
}

// MARK: - Translater HTTP & SSE Client

public struct TranslaterClient: Sendable {
    public let baseURL: URL
    private let session: URLSession

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:8787")!,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.session = session
    }

    public init(baseURLString: String, session: URLSession = .shared) throws {
        guard let url = URL(string: baseURLString), url.scheme != nil, url.host != nil else {
            throw TranslaterClientError.invalidURL(baseURLString)
        }
        self.baseURL = url
        self.session = session
    }

    // MARK: - Health & Providers

    public func health() async throws -> HealthResponse {
        try await sendJSON(method: "GET", pathSegments: ["health"])
    }

    public func providerStatus() async throws -> ProvidersStatusResponse {
        try await sendJSON(method: "GET", pathSegments: ["api", "v1", "providers", "status"])
    }

    // MARK: - Translation

    public func translate(_ request: TranslateRequest) async throws -> TranslationPayload {
        try await sendJSON(method: "POST", pathSegments: ["api", "v1", "translate"], body: request)
    }

    public func translateStream(_ request: TranslateRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let bodyData = try JSONEncoder().encode(request)
                    var urlRequest = try makeRequest(
                        method: "POST",
                        pathSegments: ["api", "v1", "translate", "stream"]
                    )
                    urlRequest.httpBody = bodyData
                    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")

                    let (bytes, response) = try await session.bytes(for: urlRequest)
                    guard let httpResponse = response as? HTTPURLResponse else {
                        throw TranslaterClientError.invalidResponse
                    }

                    guard (200..<300).contains(httpResponse.statusCode) else {
                        var errorBytes: [UInt8] = []
                        for try await byte in bytes {
                            errorBytes.append(byte)
                        }
                        throw parseHTTPError(statusCode: httpResponse.statusCode, data: Data(errorBytes))
                    }

                    // IMPORTANT: Read raw bytes directly because AsyncBytes.lines strips empty lines,
                    // which are mandatory SSE event delimiters.
                    var parser = SSELineParser()
                    var lineBytes: [UInt8] = []
                    lineBytes.reserveCapacity(512)

                    for try await byte in bytes {
                        if Task.isCancelled {
                            break
                        }
                        if byte == 0x0A { // '\n'
                            if lineBytes.last == 0x0D { // '\r'
                                lineBytes.removeLast()
                            }
                            let line = String(decoding: lineBytes, as: UTF8.self)
                            lineBytes.removeAll(keepingCapacity: true)
                            if let event = try parser.feedLine(line) {
                                continuation.yield(event)
                            }
                        } else {
                            lineBytes.append(byte)
                        }
                    }

                    if !lineBytes.isEmpty {
                        if lineBytes.last == 0x0D {
                            lineBytes.removeLast()
                        }
                        let trailing = String(decoding: lineBytes, as: UTF8.self)
                        if let event = try parser.feedLine(trailing) {
                            continuation.yield(event)
                        }
                    }

                    for event in try parser.finish() {
                        continuation.yield(event)
                    }

                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    // MARK: - Settings

    public func getSettings() async throws -> AppSettings {
        try await sendJSON(method: "GET", pathSegments: ["api", "v1", "settings"])
    }

    public func updateSettings(_ patch: AppSettingsPatch) async throws -> AppSettings {
        try await sendJSON(method: "PATCH", pathSegments: ["api", "v1", "settings"], body: patch)
    }

    // MARK: - History

    public func getHistory(limit: Int = 50, offset: Int = 0, q: String? = nil) async throws -> PaginatedHistory {
        var queryItems = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        if let q, !q.isEmpty {
            queryItems.append(URLQueryItem(name: "q", value: q))
        }
        return try await sendJSON(
            method: "GET",
            pathSegments: ["api", "v1", "history"],
            queryItems: queryItems
        )
    }

    public func updateHistory(id: String, _ request: UpdateHistoryRequest) async throws -> TranslationPayload {
        try await sendJSON(method: "PATCH", pathSegments: ["api", "v1", "history", id], body: request)
    }

    public func deleteHistory(id: String) async throws {
        try await sendEmpty(method: "DELETE", pathSegments: ["api", "v1", "history", id])
    }

    public func clearHistory() async throws {
        try await sendEmpty(method: "DELETE", pathSegments: ["api", "v1", "history"])
    }

    // MARK: - Saved Wordbook

    public func getSaved(limit: Int = 50, offset: Int = 0, q: String? = nil) async throws -> PaginatedSaved {
        var queryItems = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        if let q, !q.isEmpty {
            queryItems.append(URLQueryItem(name: "q", value: q))
        }
        return try await sendJSON(
            method: "GET",
            pathSegments: ["api", "v1", "saved"],
            queryItems: queryItems
        )
    }

    public func saveWord(_ request: SaveWordRequest) async throws -> SavedWord {
        try await sendJSON(method: "POST", pathSegments: ["api", "v1", "saved"], body: request)
    }

    public func updateSaved(id: String, notes: String?) async throws -> SavedWord {
        try await sendJSON(
            method: "PATCH",
            pathSegments: ["api", "v1", "saved", id],
            body: UpdateSavedWordRequest(notes: notes)
        )
    }

    public func deleteSaved(id: String) async throws {
        try await sendEmpty(method: "DELETE", pathSegments: ["api", "v1", "saved", id])
    }

    // MARK: - Private HTTP Helpers

    private func makeRequest(
        method: String,
        pathSegments: [String],
        queryItems: [URLQueryItem] = []
    ) throws -> URLRequest {
        var url = baseURL
        for segment in pathSegments {
            url.appendPathComponent(segment, isDirectory: false)
        }

        if !queryItems.isEmpty {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw TranslaterClientError.invalidURL(url.absoluteString)
            }
            components.queryItems = queryItems
            guard let finalURL = components.url else {
                throw TranslaterClientError.invalidURL(url.absoluteString)
            }
            url = finalURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func sendJSON<Response: Decodable>(
        method: String,
        pathSegments: [String],
        queryItems: [URLQueryItem] = []
    ) async throws -> Response {
        let request = try makeRequest(method: method, pathSegments: pathSegments, queryItems: queryItems)
        let (data, _) = try await execute(request)
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw TranslaterClientError.decodingError(error.localizedDescription)
        }
    }

    private func sendJSON<Body: Encodable, Response: Decodable>(
        method: String,
        pathSegments: [String],
        queryItems: [URLQueryItem] = [],
        body: Body
    ) async throws -> Response {
        var request = try makeRequest(method: method, pathSegments: pathSegments, queryItems: queryItems)
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, _) = try await execute(request)
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw TranslaterClientError.decodingError(error.localizedDescription)
        }
    }

    private func sendEmpty(
        method: String,
        pathSegments: [String],
        queryItems: [URLQueryItem] = []
    ) async throws {
        let request = try makeRequest(method: method, pathSegments: pathSegments, queryItems: queryItems)
        _ = try await execute(request)
    }

    private func execute(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslaterClientError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw parseHTTPError(statusCode: httpResponse.statusCode, data: data)
        }
        return (data, httpResponse)
    }

    private func parseHTTPError(statusCode: Int, data: Data) -> TranslaterClientError {
        if let envelope = try? JSONDecoder().decode(BackendErrorEnvelope.self, from: data) {
            let code = envelope.error?.code ?? envelope.code
            let message = envelope.error?.message
                ?? envelope.message
                ?? String(data: data, encoding: .utf8)
                ?? HTTPURLResponse.localizedString(forStatusCode: statusCode)
            return .httpError(statusCode: statusCode, code: code, message: message)
        }
        let fallback = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = (fallback?.isEmpty == false)
            ? fallback!
            : HTTPURLResponse.localizedString(forStatusCode: statusCode)
        return .httpError(statusCode: statusCode, code: nil, message: message)
    }
}
