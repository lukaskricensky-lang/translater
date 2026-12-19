#if os(macOS)
import AppKit
import CoreGraphics
import Observation
import TranslaterCore

/// What the AppKit side board controller exposes to the model.
@MainActor
protocol BoardPresenting: AnyObject {
    var isBoardVisible: Bool { get }
    var boardWindowIDs: Set<CGWindowID> { get }
    func showBoard()
    func hideBoard()
    func isPointerInsideBoard() -> Bool
    func boardLayoutDidChange()
    /// Brief, click-through ring at the pointer confirming the shortcut fired.
    func flashCaptureRing()
}

enum BoardPhase: Equatable {
    case idle
    case capturing
    case issue(BoardIssue)
    case lookup
}

enum LibraryTab: String, CaseIterable, Identifiable {
    case history = "History"
    case saved = "Saved"
    var id: String { rawValue }
}

@MainActor
@Observable
final class AppModel {
    // MARK: Collaborators

    let launcher: BackendLauncher
    private(set) var client: TranslaterClient
    @ObservationIgnored weak var presenter: BoardPresenting?
    /// Registers the global shortcut; returns an error message on failure.
    @ObservationIgnored var registerHotkey: ((String) -> String?)?
    @ObservationIgnored var openSettingsWindow: (() -> Void)?
    /// `true` unregisters the global shortcut (so a recorder can receive the keys);
    /// `false` re-registers it unless onboarding is still running.
    @ObservationIgnored var pauseHotkey: ((Bool) -> Void)?
    /// Called synchronously when shortcut recording starts or stops (board key focus, Esc claim).
    @ObservationIgnored var onShortcutRecordingChanged: ((Bool) -> Void)?

    // MARK: Settings & environment

    private(set) var settings: AppSettings?
    private(set) var settingsIssue: BoardIssue?
    private(set) var providers: ProvidersStatusResponse?
    private(set) var permissions: PermissionStatus
    private(set) var hotkeyError: String?
    /// The shortcut currently registered as a global hotkey; nil while paused or during onboarding.
    @ObservationIgnored private(set) var registeredShortcut: String?

    // MARK: Board state

    private(set) var phase: BoardPhase = .idle
    private(set) var session: LookupSession?
    private(set) var copiedSessionID: UUID?
    var isPinned: Bool {
        didSet { UserDefaults.standard.set(isPinned, forKey: "boardPinned") }
    }
    var manualLookupOpen = false
    var editingContext = false
    var libraryOpen = false {
        didSet { if !libraryOpen { endHistoryEditing() } }
    }
    var libraryTab: LibraryTab = .history
    /// Set by the panel when the user clicks into a text field (search, note) inside the board.
    var userRequestedKeyFocus = false
    /// A shortcut recorder is listening for the next key press.
    private(set) var isRecordingShortcut = false

    // MARK: Library

    private(set) var history: [TranslationPayload] = []
    private(set) var saved: [SavedWord] = []
    private(set) var libraryLoading = false
    private(set) var libraryError: String?
    var librarySearch = ""
    /// The history row whose inline editor is open. Takes key focus (the panel is non-activating).
    var editingHistoryID: String?
    /// The history row whose edit is being saved / re-translated right now.
    private(set) var savingHistoryID: String?
    var isEditingHistory: Bool { editingHistoryID != nil }

    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var historyEditTask: Task<Void, Never>?
    @ObservationIgnored private var historyEditToken: UUID?
    @ObservationIgnored private var permissionPollTask: Task<Void, Never>?
    @ObservationIgnored private var librarySearchTask: Task<Void, Never>?

    init(launcher: BackendLauncher) {
        self.launcher = launcher
        self.client = TranslaterClient(baseURL: BackendConfig.url)
        self.permissions = Permissions.current()
        self.isPinned = UserDefaults.standard.bool(forKey: "boardPinned")
    }

    // MARK: Derived state

    var showsOnboarding: Bool {
        guard let settings else { return false }
        return !settings.onboardingCompleted
    }

    var hasOpenOverlay: Bool {
        manualLookupOpen || editingContext || libraryOpen || isEditingHistory
    }

    /// The board panel may only become key when an editable interaction needs it; otherwise it
    /// stays non-key so a fullscreen video keeps focus and keyboard control.
    var needsKeyFocus: Bool {
        showsOnboarding || manualLookupOpen || editingContext || isEditingHistory
            || userRequestedKeyFocus || isRecordingShortcut
    }

    var targetLanguage: String { settings?.targetLanguage ?? "English" }
    var shortcut: String { settings?.shortcut ?? ShortcutFormatting.defaultShortcut }
    var boardSide: BoardSide { settings?.boardSide ?? .right }
    var canCapture: Bool { permissions.accessibilityGranted || permissions.screenRecordingGranted }

    // MARK: Lifecycle

    func bootstrap() async {
        await launcher.ensureRunning()
        syncClientWithBackendURL()
        await loadSettings()
        // During onboarding the shortcut isn't live yet: ⌥Space must not trigger a capture
        // while the user is still choosing it. `completeOnboarding` registers it.
        if !showsOnboarding {
            applyHotkey(shortcut)
        }
        if !UserDefaults.standard.bool(forKey: "launchInBackground") {
            presenter?.showBoard()
        }
        await refreshProviders()
    }

    func loadSettings() async {
        do {
            settings = try await client.getSettings()
            settingsIssue = nil
        } catch {
            settingsIssue = BoardIssue.classify(error)
            if case .backendOffline = settingsIssue {
                await launcher.refresh()
            }
        }
    }

    func refreshProviders() async {
        providers = try? await client.providerStatus()
    }

    func reconnect(toBackend urlString: String) async -> String? {
        guard let url = BackendConfig.validatedURL(urlString) else {
            return "Enter a full URL such as http://127.0.0.1:8787."
        }
        BackendConfig.urlString = url.absoluteString
        client = TranslaterClient(baseURL: url)
        await launcher.ensureRunning()
        syncClientWithBackendURL()
        await loadSettings()
        await refreshProviders()
        return nil
    }

    func startBackend() async {
        await launcher.ensureRunning()
        syncClientWithBackendURL()
        await loadSettings()
        await refreshProviders()
    }

    func restartBackend() async {
        await launcher.restart()
        syncClientWithBackendURL()
        await loadSettings()
        await refreshProviders()
    }

    /// The launcher may move the backend to a fallback port; keep the API client pointed at it.
    private func syncClientWithBackendURL() {
        if client.baseURL != BackendConfig.url {
            client = TranslaterClient(baseURL: BackendConfig.url)
        }
    }

    // MARK: Board visibility hooks

    func boardDidShow() {
        if showsOnboarding {
            registeredShortcut = nil
            pauseHotkey?(true)
        }
        refreshPermissions()
        permissionPollTask?.cancel()
        permissionPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                self?.refreshPermissions()
            }
        }
    }

    func boardDidHide() {
        permissionPollTask?.cancel()
        permissionPollTask = nil
        captureTask?.cancel()
        captureTask = nil
        if phase == .capturing {
            phase = session == nil ? .idle : .lookup
        }
        manualLookupOpen = false
        editingContext = false
        endHistoryEditing()
        userRequestedKeyFocus = false
        setShortcutRecording(false)
        if showsOnboarding {
            applyHotkey(shortcut)
        }
    }

    /// Starts/stops shortcut recording: pauses the global hotkey so the recorder sees the keys,
    /// and lets the board take key focus and release its Esc claim.
    func setShortcutRecording(_ recording: Bool) {
        guard isRecordingShortcut != recording else { return }
        isRecordingShortcut = recording
        if recording { registeredShortcut = nil }
        pauseHotkey?(recording)
        onShortcutRecordingChanged?(recording)
    }

    func refreshPermissions() {
        let current = Permissions.current()
        if current != permissions { permissions = current }
        if phase == .issue(.permissionsRequired), canCapture {
            phase = session == nil ? .idle : .lookup
        }
        if phase == .issue(.screenRecordingNeededForOCR), permissions.screenRecordingGranted {
            phase = session == nil ? .idle : .lookup
        }
    }

    func toggleBoard() {
        guard let presenter else { return }
        presenter.isBoardVisible ? presenter.hideBoard() : presenter.showBoard()
    }

    func handleEscape() {
        guard !showsOnboarding, settings != nil else { return }
        if editingContext {
            editingContext = false
        } else if isEditingHistory {
            cancelHistoryEdit()
        } else if manualLookupOpen {
            manualLookupOpen = false
        } else if libraryOpen {
            libraryOpen = false
        } else if phase == .capturing || session?.isStreaming == true {
            cancelTranslation()
        } else if !isPinned {
            presenter?.hideBoard()
        }
    }

    func openSettings() {
        openSettingsWindow?()
    }

    func openLibrary(_ tab: LibraryTab? = nil) {
        if let tab { libraryTab = tab }
        libraryOpen = true
        manualLookupOpen = false
        presenter?.showBoard()
    }

    // MARK: Capture

    /// Global shortcut handler: grab the word under the pointer and translate it.
    func triggerCapture() {
        guard let presenter else { return }

        if settings == nil || showsOnboarding {
            presenter.showBoard()
            return
        }

        if presenter.isBoardVisible, presenter.isPointerInsideBoard() {
            presenter.hideBoard()
            return
        }

        userRequestedKeyFocus = false
        manualLookupOpen = false
        editingContext = false
        libraryOpen = false

        refreshPermissions()
        guard canCapture else {
            phase = .issue(.permissionsRequired)
            presenter.showBoard()
            return
        }

        if !Self.isAutomatedRun {
            presenter.flashCaptureRing()
        }
        let excluded = presenter.boardWindowIDs
        if presenter.isBoardVisible {
            phase = .capturing
        }
        streamTask?.cancel()
        captureTask?.cancel()

        captureTask = Task {
            // The board is shown only after capture so the AX hit-test and OCR crop
            // never see it; when it's already visible its window ID is excluded from OCR.
            let outcome = await HybridCaptureCoordinator.captureDetailed(excludingWindowIDs: excluded)
            guard !Task.isCancelled else { return }
            switch outcome {
            case .captured(let result):
                presenter.showBoard()
                lookup(
                    word: result.word,
                    sentence: result.contextSentence,
                    contextType: result.contextType,
                    origin: LookupOrigin(tier: result.tier)
                )
            case .missed(.screenRecordingRequired):
                phase = .issue(.screenRecordingNeededForOCR)
                presenter.showBoard()
            case .missed(.screenCaptureFailed(let message)):
                phase = .issue(.captureFailed(message))
                presenter.showBoard()
            case .missed(.nearMiss(let candidates)):
                phase = .issue(.nearbyWords(candidates))
                presenter.showBoard()
            case .missed(.noTextFound):
                phase = .issue(.nothingUnderPointer)
                presenter.showBoard()
            }
        }
    }

    /// `-e2eTest` / `-snapshotDir` runs drive the board programmatically; no pointer feedback there.
    private static var isAutomatedRun: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "e2eTest") || UserDefaults.standard.string(forKey: "snapshotDir") != nil
        #else
        false
        #endif
    }

    /// Near-miss recovery: translate the word the user picked from the nearby candidates.
    func selectNearbyCandidate(_ candidate: NearbyWordCandidate) {
        lookup(
            word: candidate.word,
            sentence: candidate.contextSentence,
            contextType: candidate.contextType,
            origin: .ocr
        )
    }

    // MARK: Translation

    /// Stops an in-flight capture or streaming lookup, keeping whatever already streamed in.
    func cancelTranslation() {
        captureTask?.cancel()
        captureTask = nil
        streamTask?.cancel()
        streamTask = nil
        if phase == .capturing {
            phase = session == nil ? .idle : .lookup
        }
        if session?.isStreaming == true {
            session?.phase = .cancelled
        }
    }

    func lookup(
        word rawWord: String,
        sentence rawSentence: String,
        contextType: ContextType,
        origin: LookupOrigin,
        forceRefresh: Bool = false
    ) {
        let word = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return }
        let sentence = rawSentence.trimmingCharacters(in: .whitespacesAndNewlines)

        streamTask?.cancel()
        let newSession = LookupSession(word: word, sentence: sentence, contextType: contextType, origin: origin)
        session = newSession
        phase = .lookup
        editingContext = false

        let request = TranslateRequest(
            word: word,
            contextSentence: sentence,
            contextType: contextType,
            sourceLang: "auto",
            targetLang: settings?.targetLanguage,
            forceRefresh: forceRefresh
        )
        let sessionID = newSession.id
        let client = self.client

        streamTask = Task { [weak self] in
            do {
                for try await event in client.translateStream(request) {
                    guard let self, !Task.isCancelled, self.session?.id == sessionID else { return }
                    self.session?.apply(event)
                    if case .done(let payload) = event {
                        await self.syncSavedState(for: payload, sessionID: sessionID)
                    }
                }
                guard let self, !Task.isCancelled, self.session?.id == sessionID else { return }
                if self.session?.isStreaming == true {
                    if self.session?.translation != nil {
                        self.session?.phase = .complete
                    } else {
                        self.session?.phase = .failed(.failed("The stream ended before a translation arrived."))
                    }
                }
            } catch {
                guard let self, !Task.isCancelled, self.session?.id == sessionID else { return }
                let issue = BoardIssue.classify(error)
                self.session?.phase = .failed(issue)
                if case .backendOffline = issue {
                    await self.launcher.refresh()
                }
            }
        }
    }

    /// Re-translates a different word from the same captured sentence.
    func lookupWordInContext(_ word: String) {
        guard let current = session else { return }
        lookup(word: word, sentence: current.sentence, contextType: current.contextType, origin: current.origin)
    }

    func retry() {
        if let current = session {
            lookup(
                word: current.word,
                sentence: current.sentence,
                contextType: current.contextType,
                origin: current.origin,
                forceRefresh: true
            )
        } else {
            phase = .idle
            Task { await loadSettings() }
        }
    }

    func dismissIssue() {
        phase = session == nil ? .idle : .lookup
    }

    func showManualLookup() {
        libraryOpen = false
        manualLookupOpen.toggle()
        presenter?.showBoard()
    }

    func submitManualLookup(word: String, sentence: String) {
        manualLookupOpen = false
        lookup(word: word, sentence: sentence, contextType: .manual, origin: .manual)
    }

    func copyTranslation() {
        guard let current = session, let text = current.translation?.directTranslation else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedSessionID = current.id
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            if self?.copiedSessionID == current.id { self?.copiedSessionID = nil }
        }
    }

    func toggleSave() {
        guard var current = session, !current.isTogglingSave else { return }
        let sessionID = current.id
        current.isTogglingSave = true
        session = current

        Task {
            defer { if session?.id == sessionID { session?.isTogglingSave = false } }
            do {
                if let savedID = current.savedWordID {
                    try await client.deleteSaved(id: savedID)
                    if session?.id == sessionID { session?.savedWordID = nil }
                    saved.removeAll { $0.id == savedID }
                } else if let request = current.saveRequest {
                    let word = try await client.saveWord(request)
                    if session?.id == sessionID { session?.savedWordID = word.id }
                    saved.insert(word, at: 0)
                }
            } catch {
                if session?.id == sessionID { session?.phase = .failed(BoardIssue.classify(error)) }
            }
        }
    }

    private func syncSavedState(for payload: TranslationPayload, sessionID: UUID) async {
        guard let page = try? await client.getSaved(limit: 50, q: payload.word) else { return }
        guard session?.id == sessionID else { return }
        session?.savedWordID = page.items.first { $0.historyId == payload.id }?.id
    }

    // MARK: Library

    func loadLibrary() async {
        libraryLoading = true
        defer { libraryLoading = false }
        let query = librarySearch.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            async let historyPage = client.getHistory(limit: 100, q: query.isEmpty ? nil : query)
            async let savedPage = client.getSaved(limit: 100, q: query.isEmpty ? nil : query)
            history = try await historyPage.items
            saved = try await savedPage.items
            libraryError = nil
        } catch {
            libraryError = error.localizedDescription
        }
    }

    func librarySearchChanged() {
        librarySearchTask?.cancel()
        librarySearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.loadLibrary()
        }
    }

    func showHistoryItem(_ item: TranslationPayload) {
        cancelTranslation()
        var restored = LookupSession.fromHistory(item)
        restored.savedWordID = saved.first { $0.historyId == item.id }?.id
        session = restored
        phase = .lookup
        libraryOpen = false
    }

    func showSavedItem(_ item: SavedWord) {
        cancelTranslation()
        session = LookupSession.fromSaved(item)
        phase = .lookup
        libraryOpen = false
    }

    func deleteHistoryItem(_ item: TranslationPayload) async {
        do {
            try await client.deleteHistory(id: item.id)
            history.removeAll { $0.id == item.id }
        } catch {
            libraryError = error.localizedDescription
        }
    }

    /// Closes the inline history editor and abandons any in-flight save or re-translate.
    func cancelHistoryEdit() {
        endHistoryEditing()
    }

    private func endHistoryEditing() {
        historyEditTask?.cancel()
        historyEditTask = nil
        historyEditToken = nil
        savingHistoryID = nil
        editingHistoryID = nil
    }

    /// Edits a history entry in place: either saves the given fields directly, or re-translates
    /// the edited word + sentence (`retranslate: true`) keeping the same entry id.
    /// Returns `true` on success; `false` on failure (with `libraryError` set) or cancellation.
    func updateHistoryItem(
        _ item: TranslationPayload,
        word rawWord: String,
        contextSentence rawSentence: String,
        directTranslation rawTranslation: String?,
        retranslate: Bool
    ) async -> Bool {
        let word = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { return false }
        let sentence = rawSentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let translation = rawTranslation?.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = UpdateHistoryRequest(
            word: word,
            contextSentence: sentence,
            directTranslation: retranslate ? nil : (translation?.isEmpty == false ? translation : nil),
            retranslate: retranslate
        )

        historyEditTask?.cancel()
        let token = UUID()
        historyEditToken = token
        savingHistoryID = item.id
        let client = self.client
        let work = Task<Result<TranslationPayload, Error>, Never> {
            do {
                return .success(try await client.updateHistory(id: item.id, request))
            } catch {
                return .failure(error)
            }
        }
        historyEditTask = Task {
            await withTaskCancellationHandler {
                _ = await work.value
            } onCancel: {
                work.cancel()
            }
        }
        let outcome = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }

        let isCurrent = historyEditToken == token
        if isCurrent {
            savingHistoryID = nil
            historyEditTask = nil
        }
        // Cancelled (editor closed, Esc, board hidden, superseded, or the caller's task): no bogus error.
        guard isCurrent, !work.isCancelled, !Task.isCancelled else { return false }

        switch outcome {
        case .success(let updated):
            if let index = history.firstIndex(where: { $0.id == item.id }) {
                history[index] = updated
            }
            if session?.payload?.id == item.id, let current = session {
                var refreshed = LookupSession.fromHistory(updated)
                refreshed.origin = current.origin
                refreshed.savedWordID = current.savedWordID
                session = refreshed
            }
            libraryError = nil
            if editingHistoryID == item.id { editingHistoryID = nil }
            return true
        case .failure(let error):
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return false }
            libraryError = error.localizedDescription
            return false
        }
    }

    func deleteSavedItem(_ item: SavedWord) async {
        do {
            try await client.deleteSaved(id: item.id)
            saved.removeAll { $0.id == item.id }
            if session?.savedWordID == item.id { session?.savedWordID = nil }
        } catch {
            libraryError = error.localizedDescription
        }
    }

    func updateNote(for item: SavedWord, note: String) async {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let updated = try await client.updateSaved(id: item.id, notes: trimmed.isEmpty ? nil : trimmed)
            if let index = saved.firstIndex(where: { $0.id == item.id }) {
                saved[index] = updated
            }
        } catch {
            libraryError = error.localizedDescription
        }
    }

    // MARK: Settings

    @discardableResult
    func updateSettings(_ patch: AppSettingsPatch) async throws -> AppSettings {
        let previous = settings
        let updated = try await client.updateSettings(patch)
        settings = updated
        settingsIssue = nil
        let shortcutChanged = !HotkeyDescriptor.isEquivalent(previous?.shortcut ?? "", updated.shortcut)
        let finishedOnboarding = previous?.onboardingCompleted != true && updated.onboardingCompleted
        if (shortcutChanged || finishedOnboarding), !showsOnboarding, !isRecordingShortcut {
            applyHotkey(updated.shortcut)
        }
        if previous?.boardSide != updated.boardSide {
            presenter?.boardLayoutDidChange()
        }
        return updated
    }

    /// Validates and registers a shortcut. Returns an error message, or nil on success.
    @discardableResult
    func applyHotkey(_ shortcut: String) -> String? {
        guard HotkeyDescriptor.parse(shortcut) != nil else {
            hotkeyError = "“\(shortcut)” isn't a valid shortcut. Use e.g. Option+Space."
            return hotkeyError
        }
        hotkeyError = registerHotkey?(shortcut)
        registeredShortcut = hotkeyError == nil && registerHotkey != nil ? shortcut : nil
        return hotkeyError
    }

    // MARK: AI engine checks (onboarding & Settings)

    struct EngineCheck: Equatable {
        let ok: Bool
        let message: String
    }

    /// Saves Gemini as the provider (and the key, when given), then reports live provider status.
    func connectGemini(apiKey: String?) async -> EngineCheck {
        var patch = AppSettingsPatch(provider: .gemini)
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            patch.geminiApiKey = .some(key)
        }
        do {
            try await updateSettings(patch)
            let status = try await client.providerStatus()
            providers = status
            guard let gemini = status.gemini else {
                return EngineCheck(ok: false, message: "The backend didn't report Gemini status.")
            }
            if gemini.available, gemini.configured != false {
                let model = gemini.activeModel.map { " · \($0)" } ?? ""
                return EngineCheck(ok: true, message: "Connected to Gemini\(model)")
            }
            return EngineCheck(ok: false, message: gemini.error ?? "Gemini isn't configured yet. Paste a valid API key.")
        } catch {
            return EngineCheck(ok: false, message: error.localizedDescription)
        }
    }

    /// Saves Ollama as the provider with the chosen model, then reports live provider status.
    func connectOllama(model: String) async -> EngineCheck {
        do {
            try await updateSettings(AppSettingsPatch(provider: .ollama, ollamaModel: model))
            let status = try await client.providerStatus()
            providers = status
            guard let ollama = status.ollama else {
                return EngineCheck(ok: false, message: "The backend didn't report Ollama status.")
            }
            if ollama.available, !ollama.models.isEmpty {
                return EngineCheck(ok: true, message: "Using \(ollama.activeModel ?? model) locally")
            }
            return EngineCheck(ok: false, message: ollama.error ?? "Ollama isn't running. Start it with `ollama serve`.")
        } catch {
            return EngineCheck(ok: false, message: error.localizedDescription)
        }
    }

    #if DEBUG
    /// Snapshot runner only: force a board phase without going through capture.
    func debugSetPhase(_ newPhase: BoardPhase) {
        // The permission poll auto-clears permission issues once granted; keep forced phases put.
        permissionPollTask?.cancel()
        permissionPollTask = nil
        phase = newPhase
    }
    #endif

    func completeOnboarding(targetLanguage: String, shortcut: String, boardSide: BoardSide) async throws {
        try await updateSettings(
            AppSettingsPatch(
                onboardingCompleted: true,
                targetLanguage: targetLanguage,
                shortcut: shortcut,
                boardSide: boardSide
            )
        )
        phase = .idle
        session = nil
    }
}
#endif
