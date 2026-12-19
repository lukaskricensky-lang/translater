#if os(macOS)
import Carbon
import Foundation
import os

public struct HotkeyDescriptor: Sendable, Equatable, Hashable {
    public let keyCode: UInt32
    public let modifiers: UInt32
    public let canonicalString: String

    public init(keyCode: UInt32, modifiers: UInt32, canonicalString: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.canonicalString = canonicalString
    }

    public static func parse(_ shortcut: String) -> HotkeyDescriptor? {
        let trimmed = shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var working = trimmed
            .replacingOccurrences(of: "⌘", with: "Command+")
            .replacingOccurrences(of: "⌥", with: "Option+")
            .replacingOccurrences(of: "⇧", with: "Shift+")
            .replacingOccurrences(of: "⌃", with: "Control+")

        // Normalize trailing `+` if a glyph preceded a key directly without separator
        if working.contains("++") {
            working = working.replacingOccurrences(of: "++", with: "+")
        }

        let rawParts = working
            .split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !rawParts.isEmpty else { return nil }

        var modifiers: UInt32 = 0
        var canonicalModifiers: [String] = []
        var keyToken: String?

        for part in rawParts {
            switch part.lowercased() {
            case "cmd", "command", "super":
                if (modifiers & UInt32(cmdKey)) == 0 {
                    modifiers |= UInt32(cmdKey)
                    canonicalModifiers.append("Command")
                }
            case "opt", "option", "alt":
                if (modifiers & UInt32(optionKey)) == 0 {
                    modifiers |= UInt32(optionKey)
                    canonicalModifiers.append("Option")
                }
            case "shift":
                if (modifiers & UInt32(shiftKey)) == 0 {
                    modifiers |= UInt32(shiftKey)
                    canonicalModifiers.append("Shift")
                }
            case "ctrl", "control":
                if (modifiers & UInt32(controlKey)) == 0 {
                    modifiers |= UInt32(controlKey)
                    canonicalModifiers.append("Control")
                }
            default:
                if keyToken != nil {
                    return nil
                }
                keyToken = part
            }
        }

        guard let key = keyToken, modifiers != 0, let mapped = mapKeyToken(key) else {
            return nil
        }

        let orderedMods = ["Control", "Option", "Shift", "Command"].filter { canonicalModifiers.contains($0) }
        let canonical = (orderedMods + [mapped.canonical]).joined(separator: "+")

        return HotkeyDescriptor(
            keyCode: mapped.keyCode,
            modifiers: modifiers,
            canonicalString: canonical
        )
    }

    /// Maps a physical macOS virtual `keyCode` + modifier flags into a `HotkeyDescriptor`.
    /// Using physical `keyCode` makes shortcut recording immune to Option/Shift dead-key
    /// character remapping and non-US keyboard layouts.
    public static func from(
        keyCode: UInt16,
        control: Bool,
        option: Bool,
        shift: Bool,
        command: Bool
    ) -> HotkeyDescriptor? {
        guard control || option || shift || command else { return nil }
        guard let mapped = mapKeyCode(keyCode) else { return nil }

        // Bare Shift + letter/digit would hijack normal uppercase/symbol typing.
        let hasPrimaryModifier = control || option || command
        if !hasPrimaryModifier && mapped.isTypingKey {
            return nil
        }

        var modifiers: UInt32 = 0
        var orderedMods: [String] = []
        if control {
            modifiers |= UInt32(controlKey)
            orderedMods.append("Control")
        }
        if option {
            modifiers |= UInt32(optionKey)
            orderedMods.append("Option")
        }
        if shift {
            modifiers |= UInt32(shiftKey)
            orderedMods.append("Shift")
        }
        if command {
            modifiers |= UInt32(cmdKey)
            orderedMods.append("Command")
        }

        return HotkeyDescriptor(
            keyCode: UInt32(keyCode),
            modifiers: modifiers,
            canonicalString: (orderedMods + [mapped.canonical]).joined(separator: "+")
        )
    }

    /// Returns `true` when two shortcut strings represent the exact same hotkey combination.
    public static func isEquivalent(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = parse(lhs), let right = parse(rhs) else { return false }
        return left == right
    }

    private struct KeyMapping {
        let aliases: [String]
        let keyCode: Int
        let canonical: String
        let isTypingKey: Bool
    }

    private static let keyMappings: [KeyMapping] = [
        KeyMapping(aliases: ["space", "spacebar"], keyCode: kVK_Space, canonical: "Space", isTypingKey: false),
        KeyMapping(aliases: ["return", "enter"], keyCode: kVK_Return, canonical: "Return", isTypingKey: false),
        KeyMapping(aliases: ["tab"], keyCode: kVK_Tab, canonical: "Tab", isTypingKey: false),
        KeyMapping(aliases: ["esc", "escape"], keyCode: kVK_Escape, canonical: "Escape", isTypingKey: false),
        KeyMapping(aliases: ["f1"], keyCode: kVK_F1, canonical: "F1", isTypingKey: false),
        KeyMapping(aliases: ["f2"], keyCode: kVK_F2, canonical: "F2", isTypingKey: false),
        KeyMapping(aliases: ["f3"], keyCode: kVK_F3, canonical: "F3", isTypingKey: false),
        KeyMapping(aliases: ["f4"], keyCode: kVK_F4, canonical: "F4", isTypingKey: false),
        KeyMapping(aliases: ["f5"], keyCode: kVK_F5, canonical: "F5", isTypingKey: false),
        KeyMapping(aliases: ["f6"], keyCode: kVK_F6, canonical: "F6", isTypingKey: false),
        KeyMapping(aliases: ["f7"], keyCode: kVK_F7, canonical: "F7", isTypingKey: false),
        KeyMapping(aliases: ["f8"], keyCode: kVK_F8, canonical: "F8", isTypingKey: false),
        KeyMapping(aliases: ["f9"], keyCode: kVK_F9, canonical: "F9", isTypingKey: false),
        KeyMapping(aliases: ["f10"], keyCode: kVK_F10, canonical: "F10", isTypingKey: false),
        KeyMapping(aliases: ["f11"], keyCode: kVK_F11, canonical: "F11", isTypingKey: false),
        KeyMapping(aliases: ["f12"], keyCode: kVK_F12, canonical: "F12", isTypingKey: false),
        KeyMapping(aliases: ["a"], keyCode: kVK_ANSI_A, canonical: "A", isTypingKey: true),
        KeyMapping(aliases: ["b"], keyCode: kVK_ANSI_B, canonical: "B", isTypingKey: true),
        KeyMapping(aliases: ["c"], keyCode: kVK_ANSI_C, canonical: "C", isTypingKey: true),
        KeyMapping(aliases: ["d"], keyCode: kVK_ANSI_D, canonical: "D", isTypingKey: true),
        KeyMapping(aliases: ["e"], keyCode: kVK_ANSI_E, canonical: "E", isTypingKey: true),
        KeyMapping(aliases: ["f"], keyCode: kVK_ANSI_F, canonical: "F", isTypingKey: true),
        KeyMapping(aliases: ["g"], keyCode: kVK_ANSI_G, canonical: "G", isTypingKey: true),
        KeyMapping(aliases: ["h"], keyCode: kVK_ANSI_H, canonical: "H", isTypingKey: true),
        KeyMapping(aliases: ["i"], keyCode: kVK_ANSI_I, canonical: "I", isTypingKey: true),
        KeyMapping(aliases: ["j"], keyCode: kVK_ANSI_J, canonical: "J", isTypingKey: true),
        KeyMapping(aliases: ["k"], keyCode: kVK_ANSI_K, canonical: "K", isTypingKey: true),
        KeyMapping(aliases: ["l"], keyCode: kVK_ANSI_L, canonical: "L", isTypingKey: true),
        KeyMapping(aliases: ["m"], keyCode: kVK_ANSI_M, canonical: "M", isTypingKey: true),
        KeyMapping(aliases: ["n"], keyCode: kVK_ANSI_N, canonical: "N", isTypingKey: true),
        KeyMapping(aliases: ["o"], keyCode: kVK_ANSI_O, canonical: "O", isTypingKey: true),
        KeyMapping(aliases: ["p"], keyCode: kVK_ANSI_P, canonical: "P", isTypingKey: true),
        KeyMapping(aliases: ["q"], keyCode: kVK_ANSI_Q, canonical: "Q", isTypingKey: true),
        KeyMapping(aliases: ["r"], keyCode: kVK_ANSI_R, canonical: "R", isTypingKey: true),
        KeyMapping(aliases: ["s"], keyCode: kVK_ANSI_S, canonical: "S", isTypingKey: true),
        KeyMapping(aliases: ["t"], keyCode: kVK_ANSI_T, canonical: "T", isTypingKey: true),
        KeyMapping(aliases: ["u"], keyCode: kVK_ANSI_U, canonical: "U", isTypingKey: true),
        KeyMapping(aliases: ["v"], keyCode: kVK_ANSI_V, canonical: "V", isTypingKey: true),
        KeyMapping(aliases: ["w"], keyCode: kVK_ANSI_W, canonical: "W", isTypingKey: true),
        KeyMapping(aliases: ["x"], keyCode: kVK_ANSI_X, canonical: "X", isTypingKey: true),
        KeyMapping(aliases: ["y"], keyCode: kVK_ANSI_Y, canonical: "Y", isTypingKey: true),
        KeyMapping(aliases: ["z"], keyCode: kVK_ANSI_Z, canonical: "Z", isTypingKey: true),
        KeyMapping(aliases: ["0"], keyCode: kVK_ANSI_0, canonical: "0", isTypingKey: true),
        KeyMapping(aliases: ["1"], keyCode: kVK_ANSI_1, canonical: "1", isTypingKey: true),
        KeyMapping(aliases: ["2"], keyCode: kVK_ANSI_2, canonical: "2", isTypingKey: true),
        KeyMapping(aliases: ["3"], keyCode: kVK_ANSI_3, canonical: "3", isTypingKey: true),
        KeyMapping(aliases: ["4"], keyCode: kVK_ANSI_4, canonical: "4", isTypingKey: true),
        KeyMapping(aliases: ["5"], keyCode: kVK_ANSI_5, canonical: "5", isTypingKey: true),
        KeyMapping(aliases: ["6"], keyCode: kVK_ANSI_6, canonical: "6", isTypingKey: true),
        KeyMapping(aliases: ["7"], keyCode: kVK_ANSI_7, canonical: "7", isTypingKey: true),
        KeyMapping(aliases: ["8"], keyCode: kVK_ANSI_8, canonical: "8", isTypingKey: true),
        KeyMapping(aliases: ["9"], keyCode: kVK_ANSI_9, canonical: "9", isTypingKey: true),
    ]

    private static func mapKeyToken(_ token: String) -> (keyCode: UInt32, canonical: String)? {
        let lower = token.lowercased()
        guard let found = keyMappings.first(where: { $0.aliases.contains(lower) }) else {
            return nil
        }
        return (UInt32(found.keyCode), found.canonical)
    }

    private static func mapKeyCode(_ keyCode: UInt16) -> (canonical: String, isTypingKey: Bool)? {
        let code = Int(keyCode)
        // Escape is reserved to cancel recording / dismiss the board.
        guard code != kVK_Escape,
              let found = keyMappings.first(where: { $0.keyCode == code })
        else {
            return nil
        }
        return (found.canonical, found.isTypingKey)
    }
}

public enum HotkeyError: Error, Sendable, Equatable, LocalizedError {
    case invalidShortcut(String)
    case registrationFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidShortcut(let shortcut):
            return "Invalid shortcut syntax: '\(shortcut)'."
        case .registrationFailed(let status):
            return "Failed to register global hotkey (OSStatus \(status))."
        }
    }
}

/// Manages a Carbon global hotkey safely under Swift 6 concurrency.
@MainActor
public final class GlobalHotkeyManager {
    private static let signature: OSType = 0x54524E53 // 'TRNS'

    private struct HotKeyEntry: @unchecked Sendable {
        let ref: EventHotKeyRef
        let callback: @Sendable () -> Void
    }

    private struct RegistryState {
        var nextID: UInt32 = 1
        var handlerInstalled = false
        var entries: [UInt32: HotKeyEntry] = [:]
    }

    private nonisolated static let registry = OSAllocatedUnfairLock(initialState: RegistryState())

    private var registeredID: UInt32?

    public init() {}

    public func register(shortcut: String, handler: @escaping @Sendable () -> Void) throws {
        guard let descriptor = HotkeyDescriptor.parse(shortcut) else {
            throw HotkeyError.invalidShortcut(shortcut)
        }

        unregister()
        try Self.ensureCarbonEventHandlerInstalled()

        let hotKeyIDNumber: UInt32 = Self.registry.withLock { state in
            let id = state.nextID
            state.nextID &+= 1
            return id
        }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: hotKeyIDNumber)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            descriptor.keyCode,
            descriptor.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )

        guard status == noErr, let ref else {
            throw HotkeyError.registrationFailed(status)
        }

        let entry = HotKeyEntry(ref: ref, callback: handler)
        Self.registry.withLock { state in
            state.entries[hotKeyIDNumber] = entry
        }
        self.registeredID = hotKeyIDNumber
    }

    public func unregister() {
        if let id = registeredID {
            Self.unregisterEntry(id: id)
            registeredID = nil
        }
    }

    deinit {
        if let id = registeredID {
            Self.unregisterEntry(id: id)
        }
    }

    private nonisolated static func unregisterEntry(id: UInt32) {
        let entry = registry.withLock { state in
            state.entries.removeValue(forKey: id)
        }
        if let entry {
            UnregisterEventHotKey(entry.ref)
        }
    }

    private static func ensureCarbonEventHandlerInstalled() throws {
        let alreadyInstalled = registry.withLock { $0.handlerInstalled }
        guard !alreadyInstalled else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, eventRef, _ -> OSStatus in
            guard let eventRef else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard err == noErr, hotKeyID.signature == GlobalHotkeyManager.signature else {
                return OSStatus(eventNotHandledErr)
            }

            let matchedID = hotKeyID.id
            let action = GlobalHotkeyManager.registry.withLock { $0.entries[matchedID]?.callback }
            action?()
            return noErr
        }

        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            nil,
            &handlerRef
        )
        guard status == noErr else {
            throw HotkeyError.registrationFailed(status)
        }

        registry.withLock { $0.handlerInstalled = true }
    }
}
#endif
