#if os(macOS) && DEBUG
import AppKit
import TranslaterCore

/// DEBUG-only visual QA: walks the board through its main states against a live backend and
/// writes PNGs of the real view hierarchy. Run with `-snapshotDir <dir>` (best with the mock provider).
@MainActor
struct SnapshotRunner {
    let model: AppModel
    let board: SideBoardController
    let settings: SettingsWindowController

    func run(into directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        board.showBoard()
        await settle()

        if model.showsOnboarding {
            await capture("01-onboarding", into: directory)
            _ = try? await model.updateSettings(AppSettingsPatch(onboardingCompleted: true, targetLanguage: "Czech"))
            await settle()
        }
        await capture("02-idle", into: directory)

        model.lookup(
            word: "ran",
            sentence: "She ran out of time before the last train left the station.",
            contextType: .video,
            origin: .ocr
        )
        await waitFor { model.session?.translation != nil }
        await capture("03-streaming", into: directory)
        await waitFor { model.session?.isStreaming == false }
        await settle()
        await capture("04-result-dark", into: directory)

        NSApp.appearance = NSAppearance(named: .aqua)
        await settle()
        await capture("05-result-light", into: directory)
        NSApp.appearance = NSAppearance(named: .darkAqua)

        model.manualLookupOpen = true
        await settle()
        await capture("06-manual-lookup", into: directory)
        model.manualLookupOpen = false

        model.openLibrary(.history)
        await settle(0.8)
        await capture("07-library", into: directory)
        if let first = model.history.first {
            model.editingHistoryID = first.id
            await settle()
            await capture("07b-history-edit-dark", into: directory)
            NSApp.appearance = NSAppearance(named: .aqua)
            await settle()
            await capture("07c-history-edit-light", into: directory)
            NSApp.appearance = NSAppearance(named: .darkAqua)
            model.cancelHistoryEdit()
        }
        model.libraryOpen = false
        await settle()

        model.lookup(word: "grim", sentence: "The forecast looked grim.", contextType: .video, origin: .ocr)
        model.cancelTranslation()
        await settle()
        await capture("07e-cancelled-dark", into: directory)
        NSApp.appearance = NSAppearance(named: .aqua)
        await settle()
        await capture("07f-cancelled-light", into: directory)
        NSApp.appearance = NSAppearance(named: .darkAqua)

        model.debugSetPhase(.issue(.permissionsRequired))
        await settle()
        await capture("08-permissions", into: directory)

        let nearbySentence = "Open Google Drive or RealVNC Connect from the Translater menu."
        let nearby = ["Google", "Drive", "RealVNC", "Connect", "Translater"].enumerated().map { index, word in
            NearbyWordCandidate(word: word, contextSentence: nearbySentence, contextType: .ocr, distancePoints: Double(5 + index * 3))
        }
        model.debugSetPhase(.issue(.nearbyWords(nearby)))
        await settle()
        await capture("08b-nearby-words-dark", into: directory)
        NSApp.appearance = NSAppearance(named: .aqua)
        await settle()
        await capture("08c-nearby-words-light", into: directory)
        NSApp.appearance = NSAppearance(named: .darkAqua)

        model.debugSetPhase(.issue(.screenRecordingNeededForOCR))
        await settle()
        await capture("08d-screen-recording-needed-dark", into: directory)

        model.debugSetPhase(.issue(.rateLimited("Gemini free tier: 15 requests per minute exceeded.")))
        await settle()
        await capture("09-rate-limit", into: directory)

        settings.show()
        await settle(0.8)
        if let rep = settings.snapshotContent() {
            write(rep, background: .windowBackgroundColor, to: directory.appending(path: "10-settings.png"))
        }
    }

    private func capture(_ name: String, into directory: URL) async {
        guard let rep = board.snapshotContent() else { return }
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // Stand-in for the blurred video/app behind the translucent board.
        let backdrop = isDark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.93, alpha: 1)
        write(rep, background: backdrop, to: directory.appending(path: "\(name).png"))
    }

    private func write(_ rep: NSBitmapImageRep, background: NSColor, to url: URL) {
        let size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        guard let canvas = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
        background.setFill()
        NSRect(origin: .zero, size: size).fill()
        rep.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        try? canvas.representation(using: .png, properties: [:])?.write(to: url)
    }

    private func settle(_ seconds: Double = 0.5) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private func waitFor(timeout: Double = 20, _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}
#endif
