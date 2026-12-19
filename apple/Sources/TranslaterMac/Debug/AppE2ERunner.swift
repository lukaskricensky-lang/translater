#if os(macOS) && DEBUG
import AppKit
import Carbon
import TranslaterCore

/// DEBUG-only end-to-end suite: drives the real `AppModel`, side board, Carbon hotkeys and SSE
/// stream against a live backend in three passes. Run it against a fresh, throwaway backend:
///
///     TranslaterMac -e2eTest 1 -backendURL http://127.0.0.1:<port>
///
/// Prints `[PASS]`/`[FAIL]` lines and returns the process exit code (0 = all passes succeeded).
@MainActor
struct AppE2ERunner {
    let model: AppModel
    let board: SideBoardController
    let settings: SettingsWindowController
    let reopenApp: @MainActor () -> Void

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    func run() async -> Int32 {
        let pinnedBefore = model.isPinned
        defer { if model.isPinned != pinnedBefore { model.isPinned = pinnedBefore } }

        do {
            try preflight()
            try await passOne()
            log("[PASS] Pass 1 — onboarding, presets, shortcut recording, live lookup & save")
            try await passTwo()
            log("[PASS] Pass 2 — settings, shortcut switching, passive fullscreen-safe board")
            try await passThree()
            log("[PASS] Pass 3 — manual lookup, word-in-context, cancel, history edit, nearby-word pick, library, Esc precedence")
            log("ALL 3 E2E PASSES SUCCEEDED")
            return 0
        } catch {
            model.setShortcutRecording(false)
            FileHandle.standardError.write(Data("[FAIL] \(error)\n".utf8))
            return 1
        }
    }

    // MARK: Safety

    /// Refuses to touch the user's real backend: the URL must come from the command line.
    private func preflight() throws {
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        guard arguments["backendURL"] != nil else {
            throw Failure(description: "preflight: pass -backendURL http://127.0.0.1:<port> pointing at a throwaway backend")
        }
        log("Backend under test: \(model.client.baseURL.absoluteString)")
    }

    // MARK: Pass 1

    private func passOne() async throws {
        log("Pass 1: onboarding → presets → recording → lookup & save")

        try expect(model.settings != nil, "settings loaded from backend")
        try expect(model.showsOnboarding, "fresh backend starts in onboarding")
        try expect(model.needsKeyFocus, "onboarding needs key focus")
        try expect(board.isBoardVisible, "board is shown for onboarding")
        try expect(board.panelRequiresKeyFocus, "panel accepts key focus during onboarding")
        try expect(model.registeredShortcut == nil, "global hotkey is not registered during onboarding")
        try expect(!board.isEscapeInterceptorActive, "Esc is not claimed globally during onboarding")
        model.handleEscape()
        try expect(board.isBoardVisible, "Esc does not hide onboarding")

        board.hideBoard()
        try expect(!board.isBoardVisible, "onboarding board hidden via close")
        try expectEqual(model.registeredShortcut, model.shortcut, "shortcut wakes hidden onboarding board")
        reopenApp()
        try expect(board.isBoardVisible, "reopening app restores onboarding board")
        try expect(board.panelRequiresKeyFocus, "reopened onboarding board accepts key focus")
        try expect(model.registeredShortcut == nil, "global hotkey pauses again while onboarding is visible")
        try expect(!board.isEscapeInterceptorActive, "Esc stays unclaimed on reopened onboarding board")
        log("  · app active: \(NSApp.isActive)")

        try expect(LanguageCatalog.popular.contains { $0.name == "Czech" }, "Czech is offered as a target language")
        await model.refreshProviders()
        try expect(model.providers != nil, "provider status loaded")

        for preset in ShortcutFormatting.presets {
            try expect(HotkeyDescriptor.isEquivalent(preset, preset), "preset \(preset) matches itself")
            try expect(HotkeyDescriptor.parse(preset)?.canonicalString == preset, "preset \(preset) is canonical")
        }
        try expect(HotkeyDescriptor.isEquivalent("Shift+Command+T", "Command+Shift+T"), "⇧⌘T matches regardless of spelling")
        try expectEqual(ShortcutFormatting.glyphs(for: "Shift+Command+T"), "⇧⌘T", "⇧⌘T glyphs")
        try expectEqual(ShortcutFormatting.keycapLabel(for: "Command+Shift+T"), "⇧⌘ T", "⇧⌘T keycap label")

        try expectCapture(kVK_ANSI_K, [.shift, .option], recorded: "Option+Shift+K")
        try expectCapture(kVK_ANSI_T, [.shift, .option], recorded: "Option+Shift+T")
        try expectCapture(kVK_ANSI_T, [.shift, .command], recorded: "Shift+Command+T")
        try expectCapture(kVK_Space, [.option], recorded: "Option+Space")
        try expectCapture(kVK_ANSI_A, [.shift], rejected: true)
        try expectEqual(
            ShortcutFormatting.capture(keyCode: UInt16(kVK_Escape), flags: []), .cancelled, "bare Esc cancels recording"
        )

        let escapeClaimedBefore = board.isEscapeInterceptorActive
        model.setShortcutRecording(true)
        try expect(model.isRecordingShortcut, "recording flag set")
        try expect(model.needsKeyFocus, "recording needs key focus")
        try expect(!board.isEscapeInterceptorActive, "Esc interceptor released while recording")
        try expect(model.registeredShortcut == nil, "global hotkey paused while recording")
        model.setShortcutRecording(false)
        try expect(!model.isRecordingShortcut, "recording flag cleared")
        try expectEqual(board.isEscapeInterceptorActive, escapeClaimedBefore, "Esc interceptor restored")
        try expect(model.registeredShortcut == nil, "hotkey stays unregistered while onboarding continues")

        try await model.completeOnboarding(targetLanguage: "Czech", shortcut: "Option+Shift+K", boardSide: .right)
        try expect(!model.showsOnboarding, "onboarding finished")
        try expectEqual(model.settings?.onboardingCompleted, true, "onboardingCompleted")
        try expectEqual(model.settings?.targetLanguage, "Czech", "target language")
        try expectEqual(model.settings?.shortcut, "Option+Shift+K", "shortcut")
        try expectEqual(model.hotkeyError, nil, "hotkey registration error")
        try expectEqual(model.registeredShortcut, "Option+Shift+K", "registered global hotkey")

        let persisted = try await model.client.getSettings()
        try expectEqual(persisted.onboardingCompleted, true, "persisted onboardingCompleted")
        try expectEqual(persisted.targetLanguage, "Czech", "persisted target language")
        try expectEqual(persisted.shortcut, "Option+Shift+K", "persisted shortcut")

        model.lookup(word: "pulled", sentence: "He pulled it off at the last minute!", contextType: .video, origin: .ocr)
        let payload = try await waitForCompletedLookup("pulled")
        try expectEqual(payload.targetLang, "Czech", "lookup target language")
        try expect(!payload.directTranslation.isEmpty, "direct translation present")
        try expect(!payload.contextualExplanation.isEmpty, "contextual explanation present")

        model.toggleSave()
        try await waitUntil("saved word id for 'pulled'") { model.session?.savedWordID != nil }
    }

    // MARK: Pass 2

    private func passTwo() async throws {
        log("Pass 2: settings → shortcut switching → passive board")

        model.isPinned = false
        try? await Task.sleep(for: .milliseconds(50))
        try expect(board.isEscapeInterceptorActive, "Esc interceptor active when unpinned")

        board.hideBoard()
        reopenApp()
        try? await Task.sleep(for: .milliseconds(350))
        try expect(board.isBoardVisible, "board stays visible after rapid hide + reopen")
        try expect(board.isPanelEffectivelyVisible, "panel remains alpha-visible after hide animation timer")

        model.isPinned = true
        try? await Task.sleep(for: .milliseconds(50))
        try expect(!board.isEscapeInterceptorActive, "pinned board does not claim Esc globally")
        model.handleEscape()
        try expect(board.isBoardVisible, "Esc does not hide pinned board")

        model.manualLookupOpen = true
        try? await Task.sleep(for: .milliseconds(50))
        try expect(board.isEscapeInterceptorActive, "pinned board claims Esc while overlay is open")
        model.handleEscape()
        try expect(!model.manualLookupOpen, "Esc closes manual lookup overlay on pinned board")
        try expect(board.isBoardVisible, "pinned board stays visible after closing overlay")
        try? await Task.sleep(for: .milliseconds(50))
        try expect(!board.isEscapeInterceptorActive, "pinned board releases Esc once overlay closes")

        model.isPinned = false
        try? await Task.sleep(for: .milliseconds(50))
        try expect(board.isEscapeInterceptorActive, "unpinned board reclaims Esc")

        try await model.updateSettings(AppSettingsPatch(targetLanguage: "German", shortcut: "Shift+Command+T", boardSide: .left))
        try expectEqual(model.shortcut, "Shift+Command+T", "shortcut after switch")
        try expectEqual(model.boardSide, .left, "board side")
        try expectEqual(model.targetLanguage, "German", "target language")
        try expectEqual(model.hotkeyError, nil, "hotkey registration error")
        try expectEqual(model.registeredShortcut, "Shift+Command+T", "registered global hotkey")

        board.hideBoard()
        try expect(!board.isBoardVisible, "board hidden")
        board.showBoard()
        try expect(board.isBoardVisible, "board shown again")
        try expectEqual(model.phase, .lookup, "board stays in lookup mode")
        try expect(!model.needsKeyFocus, "passive lookup leaves key focus with the video")
        try expect(!board.panelRequiresKeyFocus, "panel doesn't demand key focus in passive mode")
        try expect(board.isEscapeInterceptorActive, "Esc dismisses the passive board")

        try await model.updateSettings(AppSettingsPatch(shortcut: "Option+Space"))
        try expectEqual(model.shortcut, "Option+Space", "shortcut after second switch")
        try expectEqual(model.hotkeyError, nil, "hotkey registration error (Option+Space)")
        try expectEqual(model.registeredShortcut, "Option+Space", "registered global hotkey")
    }

    // MARK: Pass 3

    private func passThree() async throws {
        log("Pass 3: manual lookup → word in context → library → Esc")

        if model.manualLookupOpen { model.manualLookupOpen = false }
        model.showManualLookup()
        try expect(model.manualLookupOpen, "manual lookup opened")
        try expect(model.needsKeyFocus, "manual lookup needs key focus")
        model.handleEscape()
        try expect(!model.manualLookupOpen, "Esc closes manual lookup first")
        try expect(board.isBoardVisible, "board stays visible after closing manual lookup")

        model.submitManualLookup(word: "grim", sentence: "The forecast looked grim, yet they kept going.")
        let grim = try await waitForCompletedLookup("grim")
        try expectEqual(grim.targetLang, "German", "manual lookup target language")

        model.lookupWordInContext("forecast")
        try expectEqual(model.session?.word, "forecast", "word-in-context session word")
        let forecast = try await waitForCompletedLookup("forecast")
        try expectEqual(forecast.contextSentence, "The forecast looked grim, yet they kept going.", "context sentence reused")

        await model.loadLibrary()
        try expectEqual(model.libraryError, nil, "library error")
        try expect(model.history.count >= 3, "history has ≥ 3 entries (got \(model.history.count))")
        try expect(model.saved.count >= 1, "saved has ≥ 1 entry (got \(model.saved.count))")

        try await checkCancelTranslation()
        try await checkHistoryEditing()
        try await checkNearbyWordSelection()

        let createdWords: Set<String> = ["pulled", "grim", "forecast", "stern", "Drive", "drive"]
        for item in model.saved where createdWords.contains(item.word) {
            await model.deleteSavedItem(item)
        }
        for item in model.history where createdWords.contains(item.word) {
            await model.deleteHistoryItem(item)
        }
        try expectEqual(model.libraryError, nil, "library error after cleanup")
        await model.loadLibrary()
        try expect(!model.saved.contains { createdWords.contains($0.word) }, "saved words cleaned up")
        try expect(!model.history.contains { createdWords.contains($0.word) }, "history cleaned up")

        model.openLibrary(.history)
        try expect(model.libraryOpen, "library opened")
        try expectEqual(model.libraryTab, .history, "library tab")
        try expect(board.isBoardVisible, "board visible with library")
        model.handleEscape()
        try expect(!model.libraryOpen, "Esc closes the library first")
        try expect(board.isBoardVisible, "board still visible after closing library")
        model.handleEscape()
        try expect(!board.isBoardVisible, "second Esc hides the board")
    }

    /// Cancelling right after starting a lookup stops it deterministically and keeps it stopped.
    private func checkCancelTranslation() async throws {
        model.lookup(word: "grim", sentence: "The forecast looked grim.", contextType: .video, origin: .ocr)
        try expect(model.session?.isStreaming == true, "lookup starts streaming")
        model.cancelTranslation()
        try expectEqual(model.session?.phase, .cancelled, "cancelled lookup phase")
        try expectEqual(model.session?.isStreaming, false, "cancelled lookup no longer streaming")
        try expectEqual(model.session?.word, "grim", "cancelled session keeps its word")
        try? await Task.sleep(for: .milliseconds(400))
        try expectEqual(model.session?.phase, .cancelled, "late stream events don't revive a cancelled lookup")

        model.lookup(word: "grim", sentence: "The forecast looked grim.", contextType: .video, origin: .ocr)
        model.handleEscape()
        try expectEqual(model.session?.phase, .cancelled, "Esc cancels a streaming lookup")
        try expect(board.isBoardVisible, "Esc cancel keeps the board visible")
    }

    /// A near-miss banner turns a picked candidate into a normal live OCR lookup.
    private func checkNearbyWordSelection() async throws {
        let sentence = "Open Google Drive to sync your files."
        let candidates = ["Google", "Drive", "files"].enumerated().map { index, word in
            NearbyWordCandidate(word: word, contextSentence: sentence, contextType: .ocr, distancePoints: Double(6 + index * 4))
        }
        model.debugSetPhase(.issue(.nearbyWords(candidates)))
        try expectEqual(model.phase, .issue(.nearbyWords(candidates)), "near-miss banner phase")
        model.selectNearbyCandidate(candidates[1])
        try expectEqual(model.phase, .lookup, "picking a nearby word starts a lookup")
        try expectEqual(model.session?.origin, .ocr, "nearby word lookup origin")
        let payload = try await waitForCompletedLookup("Drive")
        try expectEqual(payload.contextSentence, sentence, "nearby word keeps its OCR sentence")
        try expect(!payload.directTranslation.isEmpty, "nearby word translated")
        // Refresh so the cleanup below sees the new history entry.
        await model.loadLibrary()
    }

    /// Direct edits and in-place re-translation keep the same history entry.
    private func checkHistoryEditing() async throws {
        await model.loadLibrary()
        guard let target = model.history.first(where: { $0.word == "forecast" }) ?? model.history.first(where: { $0.word == "grim" }) else {
            throw Failure(description: "history edit: no test history entry to edit")
        }

        model.editingHistoryID = target.id
        try expect(model.isEditingHistory, "history editor open")
        try expect(model.needsKeyFocus, "history editor needs key focus")
        try expect(model.hasOpenOverlay, "history editor counts as an open overlay")
        model.handleEscape()
        try expect(!model.isEditingHistory, "Esc closes the history editor first")

        let edited = await model.updateHistoryItem(
            target,
            word: "stern",
            contextSentence: "A stern warning.",
            directTranslation: "přísný",
            retranslate: false
        )
        try expect(edited, "direct history edit succeeds (\(model.libraryError ?? "no error"))")
        await model.loadLibrary()
        guard let updated = model.history.first(where: { $0.id == target.id }) else {
            throw Failure(description: "history edit: entry \(target.id) vanished after direct edit")
        }
        try expectEqual(updated.word, "stern", "edited history word")
        try expectEqual(updated.directTranslation, "přísný", "edited history translation")
        try expectEqual(updated.contextSentence, "A stern warning.", "edited history sentence")

        let countBefore = model.history.count
        let retranslated = await model.updateHistoryItem(
            updated,
            word: "pulled",
            contextSentence: "He pulled it off!",
            directTranslation: nil,
            retranslate: true
        )
        try expect(retranslated, "in-place history re-translate succeeds (\(model.libraryError ?? "no error"))")
        await model.loadLibrary()
        guard let redone = model.history.first(where: { $0.id == target.id }) else {
            throw Failure(description: "history edit: entry \(target.id) vanished after re-translate")
        }
        try expectEqual(redone.id, target.id, "re-translated entry keeps its id")
        try expectEqual(model.history.count, countBefore, "re-translate doesn't add history entries")
        try expectEqual(redone.word, "pulled", "re-translated history word")
        try expect(!redone.directTranslation.isEmpty, "re-translated entry has a translation")
    }

    // MARK: Helpers

    private func expectCapture(_ keyCode: Int, _ flags: NSEvent.ModifierFlags, recorded expected: String) throws {
        let outcome = ShortcutFormatting.capture(keyCode: UInt16(keyCode), flags: flags)
        guard case .recorded(let descriptor) = outcome else {
            throw Failure(description: "capture \(expected): expected .recorded, got \(outcome)")
        }
        try expectEqual(descriptor.canonicalString, expected, "captured shortcut")
    }

    private func expectCapture(_ keyCode: Int, _ flags: NSEvent.ModifierFlags, rejected: Bool) throws {
        let outcome = ShortcutFormatting.capture(keyCode: UInt16(keyCode), flags: flags)
        guard case .rejected = outcome else {
            throw Failure(description: "capture keyCode \(keyCode) \(flags): expected .rejected, got \(outcome)")
        }
        log("  ✓ capture keyCode \(keyCode) without ⌃/⌥/⌘ is rejected")
    }

    private func waitForCompletedLookup(_ word: String, timeout: Double = 5) async throws -> TranslationPayload {
        try await waitUntil("lookup '\(word)' to finish", timeout: timeout) {
            model.session?.word == word && model.session?.isStreaming == false
        }
        guard let session = model.session else { throw Failure(description: "lookup '\(word)': session vanished") }
        if let failure = session.failure {
            throw Failure(description: "lookup '\(word)' failed: \(failure)")
        }
        try expectEqual(session.phase, .complete, "lookup '\(word)' phase")
        guard let payload = session.payload else {
            throw Failure(description: "lookup '\(word)' completed without a payload")
        }
        return payload
    }

    private func waitUntil(_ what: String, timeout: Double = 5, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw Failure(description: "timed out after \(timeout)s waiting for \(what)") }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func expect(_ condition: Bool, _ what: String) throws {
        guard condition else { throw Failure(description: what) }
        log("  ✓ \(what)")
    }

    private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ what: String) throws {
        guard actual == expected else {
            throw Failure(description: "\(what): expected \(String(describing: expected)), got \(String(describing: actual))")
        }
        log("  ✓ \(what) = \(String(describing: actual))")
    }

    private func log(_ line: String) {
        print(line)
        fflush(stdout)
    }
}
#endif
