#if os(macOS)
import AppKit
import TranslaterCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let launcher = BackendLauncher()
    private(set) lazy var model = AppModel(launcher: launcher)
    private var board: SideBoardController?
    private var menuBar: MenuBarController?
    private var settingsWindow: SettingsWindowController?
    private let hotkeys = GlobalHotkeyManager()
    private var signalSources: [DispatchSourceSignal] = []
    private var hasBootstrapped = false
    private var isAutomatedRun = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar-only app: no Dock icon, never pulls the user out of a fullscreen Space.
        NSApp.setActivationPolicy(.accessory)
        #if DEBUG
        isAutomatedRun = UserDefaults.standard.bool(forKey: "e2eTest")
            || UserDefaults.standard.string(forKey: "snapshotDir") != nil
        #endif

        let board = SideBoardController(model: model)
        let settingsWindow = SettingsWindowController(model: model)
        self.board = board
        self.settingsWindow = settingsWindow
        model.presenter = board
        model.openSettingsWindow = { [weak settingsWindow] in settingsWindow?.show() }
        model.registerHotkey = { [weak self] shortcut in
            guard let self else { return "App is shutting down." }
            let model = self.model
            do {
                try self.hotkeys.register(shortcut: shortcut) {
                    Task { @MainActor in model.triggerCapture() }
                }
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        model.pauseHotkey = { [weak self] paused in
            guard let self else { return }
            if paused {
                self.hotkeys.unregister()
            } else if !self.model.showsOnboarding || self.board?.isBoardVisible != true {
                self.model.applyHotkey(self.model.shortcut)
            }
        }
        menuBar = MenuBarController(model: model)
        installSignalHandlers()

        Task {
            await model.bootstrap()
            hasBootstrapped = true
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "e2eTest") {
                let code = await AppE2ERunner(
                    model: model,
                    board: board,
                    settings: settingsWindow,
                    reopenApp: { [weak self] in
                        _ = self?.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
                    }
                ).run()
                hotkeys.unregister()
                launcher.terminate()
                exit(code)
            }
            if let directory = UserDefaults.standard.string(forKey: "snapshotDir") {
                await SnapshotRunner(model: model, board: board, settings: settingsWindow)
                    .run(into: URL(fileURLWithPath: directory))
                NSApp.terminate(nil)
            }
            #endif
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        board?.showBoard()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard hasBootstrapped,
              !isAutomatedRun,
              board?.isBoardVisible != true,
              settingsWindow?.isVisible != true else { return }
        board?.showBoard()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeys.unregister()
        launcher.terminate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// `scripts/dev.sh` stops the app with SIGINT/SIGTERM, which skips `applicationWillTerminate`;
    /// make sure a backend this app spawned never outlives it.
    private func installSignalHandlers() {
        for signalNumber in [SIGINT, SIGTERM] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.launcher.terminate()
                    exit(0)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }
}
#endif
