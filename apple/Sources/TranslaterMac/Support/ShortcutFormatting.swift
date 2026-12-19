#if os(macOS)
import AppKit
import Carbon
import TranslaterCore

/// What a single key press means while the shortcut recorder is listening.
enum ShortcutCaptureOutcome: Equatable {
    case cancelled
    case recorded(HotkeyDescriptor)
    case rejected(String)
}

enum ShortcutFormatting {
    /// Canonical (`HotkeyDescriptor.canonicalString`) spellings, so they match saved settings.
    static let presets = ["Option+Space", "Shift+Command+T", "Option+T", "Control+Space"]
    static let defaultShortcut = "Option+Space"
    static let rejectionMessage = "Hold ⌥ Option, ⌘ Command, or ⌃ Control with a key (e.g. ⇧⌥T)."

    /// The modifiers a global hotkey can use, in display order.
    static let hotkeyModifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    /// Turns one recorded key press into a shortcut. Uses the physical `keyCode`, so Option
    /// dead keys (⌥⇧A types "Å") and non-US layouts can't corrupt the result.
    static func capture(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> ShortcutCaptureOutcome {
        let modifiers = flags.intersection(hotkeyModifiers)
        if keyCode == UInt16(kVK_Escape), modifiers.isDisjoint(with: [.control, .option, .command]) {
            return .cancelled
        }
        if let descriptor = HotkeyDescriptor.from(
            keyCode: keyCode,
            control: modifiers.contains(.control),
            option: modifiers.contains(.option),
            shift: modifiers.contains(.shift),
            command: modifiers.contains(.command)
        ) {
            return .recorded(descriptor)
        }
        return .rejected(rejectionMessage)
    }

    /// Held modifiers as glyphs in canonical order: `[.shift, .option]` -> "⌥⇧".
    static func glyphs(for modifiers: NSEvent.ModifierFlags) -> String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        return result
    }

    /// Keycap label with the key set apart from its modifiers: "Shift+Command+T" -> "⇧⌘ T".
    static func keycapLabel(for shortcut: String) -> String {
        guard let descriptor = HotkeyDescriptor.parse(shortcut) else { return shortcut }
        var parts = descriptor.canonicalString.split(separator: "+").map(String.init)
        let key = parts.removeLast()
        return parts.map(glyph(for:)).joined() + " " + key
    }

    private static func glyph(for part: String) -> String {
        switch part {
        case "Control": return "⌃"
        case "Option": return "⌥"
        case "Shift": return "⇧"
        case "Command": return "⌘"
        default: return part
        }
    }

    /// "Control+Option+Space" -> "⌃⌥Space"
    static func glyphs(for shortcut: String) -> String {
        guard let descriptor = HotkeyDescriptor.parse(shortcut) else { return shortcut }
        return descriptor.canonicalString.split(separator: "+").map { glyph(for: String($0)) }.joined()
    }

    /// Key equivalent + modifier mask for displaying the shortcut in an `NSMenuItem`.
    static func menuKeyEquivalent(for shortcut: String) -> (key: String, modifiers: NSEvent.ModifierFlags)? {
        guard let descriptor = HotkeyDescriptor.parse(shortcut) else { return nil }
        let parts = descriptor.canonicalString.split(separator: "+").map(String.init)
        guard let keyPart = parts.last else { return nil }

        var modifiers: NSEvent.ModifierFlags = []
        for part in parts.dropLast() {
            switch part {
            case "Control": modifiers.insert(.control)
            case "Option": modifiers.insert(.option)
            case "Shift": modifiers.insert(.shift)
            case "Command": modifiers.insert(.command)
            default: break
            }
        }

        let key: String
        switch keyPart {
        case "Space": key = " "
        case "Return": key = "\r"
        case "Tab": key = "\t"
        case "Escape": key = "\u{1B}"
        default:
            if keyPart.count > 1, keyPart.hasPrefix("F"), let number = Int(keyPart.dropFirst()), (1...12).contains(number) {
                key = String(UnicodeScalar(NSF1FunctionKey + number - 1).map(Character.init) ?? " ")
            } else {
                key = keyPart.lowercased()
            }
        }
        return (key, modifiers)
    }
}
#endif
