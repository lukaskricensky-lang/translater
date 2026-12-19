import Foundation
import Observation
import TranslaterCore

/// Single source of truth for the iOS app: backend connection, settings, onboarding gate,
/// the streaming lookup, and the synced History / Wordbook lists.
@Observable
@MainActor
final class AppState {
    enum Connection: Equatable {
        case idle
        case connecting
        case connected
        case failed(String)
    }

    /// Normalized backend URL, persisted in the shared App Group so the Share Extension can use it.
    private(set) var backendURL: String = SharedConfig.backendURL
    private(set) var connection: Connection = .idle
    private(set) var hasAttemptedConnection = false
    private(set) var client: TranslaterClient?
    private(set) var settings: AppSettings?
    private(set) var providerStatus: ProvidersStatusResponse?

    let session = TranslationSession()

    private(set) var history: [TranslationPayload] = []
    private(set) var historyTotal = 0
    private(set) var saved: [SavedWord] = []
    private(set) var savedByHistoryID: [String: SavedWord] = [:]

    var errorMessage: String?

    // MARK: - Derived state

    var isConnected: Bool { connection == .connected }

    /// The app shows onboarding until it can reach the Mac and onboarding was completed there.
    var needsOnboarding: Bool { !isConnected || settings?.onboardingCompleted != true }

    var targetLanguage: String {
        settings?.targetLanguage ?? SharedConfig.lastKnownTargetLanguage ?? "…"
    }

    // MARK: - Connection

    func bootstrap() async {
        guard !hasAttemptedConnection else { return }
        await connect(to: backendURL)
    }

    @discardableResult
    func connect(to rawURL: String) async -> Bool {
        connection = .connecting
        defer { hasAttemptedConnection = true }
        do {
            let normalized = SharedConfig.normalizedURL(rawURL)
            let candidate = try TranslaterClient(baseURLString: normalized)
            _ = try await candidate.health()
            let fetched = try await candidate.getSettings()

            client = candidate
            backendURL = normalized
            SharedConfig.backendURL = normalized
            apply(fetched)
            connection = .connected

            Task {
                await refreshStatus()
                await refreshSavedIndex()
            }
            return true
        } catch {
            connection = .failed(error.localizedDescription)
            return false
        }
    }

    func refreshStatus() async {
        guard let client else { return }
        providerStatus = try? await client.providerStatus()
    }

    // MARK: - Settings

    @discardableResult
    func updateSettings(_ patch: AppSettingsPatch) async -> Bool {
        guard let client else { return false }
        do {
            apply(try await client.updateSettings(patch))
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func completeOnboarding(targetLanguage: String, geminiAPIKey: String?) async -> Bool {
        var patch = AppSettingsPatch(onboardingCompleted: true, targetLanguage: targetLanguage)
        if let key = geminiAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            patch.geminiApiKey = .some(key)
        }
        let ok = await updateSettings(patch)
        if ok {
            await refreshStatus()
        }
        return ok
    }

    private func apply(_ newSettings: AppSettings) {
        settings = newSettings
        SharedConfig.lastKnownTargetLanguage = newSettings.targetLanguage
    }

    // MARK: - Translation (target language comes from settings on the backend — never chosen here)

    func translate(word: String, context: String, contextType: ContextType = .manual) {
        guard let client else {
            errorMessage = "Not connected to your Mac."
            return
        }
        session.start(client: client, word: word, contextSentence: context, contextType: contextType)
    }

    // MARK: - History

    func loadHistory(query: String = "") async {
        guard let client else { return }
        do {
            let page = try await client.getHistory(limit: 100, q: query)
            history = page.items
            historyTotal = page.total
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Edits a History entry in place (`retranslate: false` keeps the user's own translation) or asks
    /// the AI again for the edited word/context (`retranslate: true`). Returns `nil` on failure or
    /// cancellation; failures (not cancellations) are reported through `errorMessage`.
    func updateHistory(
        _ entry: TranslationPayload,
        word: String,
        contextSentence: String,
        directTranslation: String?,
        retranslate: Bool
    ) async -> TranslationPayload? {
        guard let client else {
            errorMessage = "Not connected to your Mac."
            return nil
        }
        let request = retranslate
            ? UpdateHistoryRequest(word: word, contextSentence: contextSentence, retranslate: true)
            : UpdateHistoryRequest(word: word, contextSentence: contextSentence, directTranslation: directTranslation, retranslate: false)
        do {
            let updated = try await client.updateHistory(id: entry.id, request)
            if let index = history.firstIndex(where: { $0.id == updated.id }) {
                history[index] = updated
            }
            if session.result?.payload?.id == updated.id {
                session.show(updated)
            }
            return updated
        } catch {
            if !Task.isCancelled && !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    func deleteHistory(_ entry: TranslationPayload) async {
        guard let client else { return }
        do {
            try await client.deleteHistory(id: entry.id)
            history.removeAll { $0.id == entry.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearHistory() async {
        guard let client else { return }
        do {
            try await client.clearHistory()
            history = []
            historyTotal = 0
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Wordbook

    func loadSaved(query: String = "") async {
        guard let client else { return }
        do {
            saved = try await client.getSaved(limit: 200, q: query).items
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshSavedIndex() async {
        guard let client, let page = try? await client.getSaved(limit: 200) else { return }
        savedByHistoryID = Dictionary(
            page.items.compactMap { item in item.historyId.map { ($0, item) } },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func isSaved(_ payload: TranslationPayload?) -> Bool {
        guard let payload else { return false }
        return savedByHistoryID[payload.id] != nil
    }

    func toggleSave(_ payload: TranslationPayload) async {
        guard let client else { return }
        do {
            if let existing = savedByHistoryID[payload.id] {
                try await client.deleteSaved(id: existing.id)
                savedByHistoryID[payload.id] = nil
                saved.removeAll { $0.id == existing.id }
            } else {
                let created = try await client.saveWord(SaveWordRequest(from: payload))
                savedByHistoryID[payload.id] = created
                saved.insert(created, at: 0)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func updateNotes(for word: SavedWord, notes: String) async {
        guard let client else { return }
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let updated = try await client.updateSaved(id: word.id, notes: trimmed.isEmpty ? nil : trimmed)
            if let index = saved.firstIndex(where: { $0.id == word.id }) {
                saved[index] = updated
            }
            if let historyID = updated.historyId {
                savedByHistoryID[historyID] = updated
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteSaved(_ word: SavedWord) async {
        guard let client else { return }
        do {
            try await client.deleteSaved(id: word.id)
            saved.removeAll { $0.id == word.id }
            if let historyID = word.historyId {
                savedByHistoryID[historyID] = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
