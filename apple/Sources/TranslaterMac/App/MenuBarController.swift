#if os(macOS)
import AppKit

/// Menu bar status item: the app's only persistent UI (it runs as an `.accessory` app).
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()

    init(model: AppModel) {
        self.model = model
        super.init()
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "character.book.closed", accessibilityDescription: "Translater")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Translater"
        }
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        rebuild()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
        Task { [weak self] in
            await self?.model.launcher.refresh()
            self?.rebuild()
        }
    }

    private func rebuild() {
        menu.removeAllItems()

        if model.showsOnboarding {
            let toggleTitle = model.presenter?.isBoardVisible == true ? "Hide Setup Board" : "Resume Setup…"
            menu.addItem(item(toggleTitle, #selector(toggleBoard)))
        } else {
            let translate = item("Translate Word Under Cursor", #selector(translateUnderCursor))
            if let equivalent = ShortcutFormatting.menuKeyEquivalent(for: model.shortcut) {
                translate.keyEquivalent = equivalent.key
                translate.keyEquivalentModifierMask = equivalent.modifiers
            }
            menu.addItem(translate)
            menu.addItem(item(model.presenter?.isBoardVisible == true ? "Hide Side Board" : "Show Side Board", #selector(toggleBoard)))
            menu.addItem(item("History & Saved Words", #selector(openLibrary)))
        }
        menu.addItem(.separator())

        let settings = item("Settings…", #selector(openSettings))
        settings.keyEquivalent = ","
        settings.keyEquivalentModifierMask = [.command]
        menu.addItem(settings)
        menu.addItem(.separator())

        let status = model.launcher.status
        let statusItem = NSMenuItem(title: status.menuTitle, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        statusItem.image = NSImage(
            systemSymbolName: status.isConnected ? "circle.fill" : "exclamationmark.circle",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(.init(paletteColors: [status.isConnected ? .systemGreen : .systemOrange]))
        if let detail = status.detail { statusItem.toolTip = detail }
        menu.addItem(statusItem)
        menu.addItem(item(model.launcher.isManagingProcess ? "Restart Backend" : "Start / Restart Backend", #selector(restartBackend)))
        menu.addItem(.separator())

        let quit = item("Quit Translater", #selector(quit))
        quit.keyEquivalent = "q"
        quit.keyEquivalentModifierMask = [.command]
        menu.addItem(quit)
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func translateUnderCursor() {
        // Let the menu close first so the pointer's target is unobstructed.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            model.triggerCapture()
        }
    }

    @objc private func toggleBoard() { model.toggleBoard() }
    @objc private func openLibrary() { model.openLibrary() }
    @objc private func openSettings() { model.openSettings() }
    @objc private func restartBackend() { Task { await model.restartBackend() } }
    @objc private func quit() { NSApp.terminate(nil) }
}
#endif
