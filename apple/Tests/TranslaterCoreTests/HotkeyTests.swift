#if os(macOS)
import Carbon
import Testing
@testable import TranslaterCore

@Suite("HotkeyDescriptor & GlobalHotkeyManager")
struct HotkeyTests {
    @Test("isEquivalent normalizes modifier order")
    func equivalence() {
        #expect(HotkeyDescriptor.isEquivalent("Command+Shift+T", "Shift+Command+T"))
        #expect(HotkeyDescriptor.isEquivalent("⇧⌘T", "Command+Shift+T"))
        #expect(HotkeyDescriptor.isEquivalent("Option+Shift+K", "Shift+Option+K"))
        #expect(!HotkeyDescriptor.isEquivalent("Option+Space", "Control+Space"))
        #expect(!HotkeyDescriptor.isEquivalent("InvalidKey", "Option+Space"))
    }

    @Test("from(keyCode:...) maps Shift+Option+letter and presets reliably")
    func keyCodeMapping() {
        let optShiftA = HotkeyDescriptor.from(
            keyCode: UInt16(kVK_ANSI_A),
            control: false,
            option: true,
            shift: true,
            command: false
        )
        #expect(optShiftA?.canonicalString == "Option+Shift+A")
        #expect(optShiftA == HotkeyDescriptor.parse("Shift+Option+A"))

        let optShiftT = HotkeyDescriptor.from(
            keyCode: UInt16(kVK_ANSI_T),
            control: false,
            option: true,
            shift: true,
            command: false
        )
        #expect(optShiftT?.canonicalString == "Option+Shift+T")

        let optShiftZ = HotkeyDescriptor.from(
            keyCode: UInt16(kVK_ANSI_Z),
            control: false,
            option: true,
            shift: true,
            command: false
        )
        #expect(optShiftZ?.canonicalString == "Option+Shift+Z")

        let cmdShiftT = HotkeyDescriptor.from(
            keyCode: UInt16(kVK_ANSI_T),
            control: false,
            option: false,
            shift: true,
            command: true
        )
        #expect(cmdShiftT?.canonicalString == "Shift+Command+T")

        let optSpace = HotkeyDescriptor.from(
            keyCode: UInt16(kVK_Space),
            control: false,
            option: true,
            shift: false,
            command: false
        )
        #expect(optSpace?.canonicalString == "Option+Space")

        let ctrlSpace = HotkeyDescriptor.from(
            keyCode: UInt16(kVK_Space),
            control: true,
            option: false,
            shift: false,
            command: false
        )
        #expect(ctrlSpace?.canonicalString == "Control+Space")

        let optF5 = HotkeyDescriptor.from(
            keyCode: UInt16(kVK_F5),
            control: false,
            option: true,
            shift: false,
            command: false
        )
        #expect(optF5?.canonicalString == "Option+F5")

        let shiftF2 = HotkeyDescriptor.from(
            keyCode: UInt16(kVK_F2),
            control: false,
            option: false,
            shift: true,
            command: false
        )
        #expect(shiftF2?.canonicalString == "Shift+F2")
    }

    @Test("from(keyCode:...) rejects bare keys, bare Shift+letter/digit, and Escape")
    func rejectsUnsafeShortcuts() {
        #expect(HotkeyDescriptor.from(keyCode: UInt16(kVK_ANSI_A), control: false, option: false, shift: false, command: false) == nil)
        #expect(HotkeyDescriptor.from(keyCode: UInt16(kVK_Space), control: false, option: false, shift: false, command: false) == nil)
        #expect(HotkeyDescriptor.from(keyCode: UInt16(kVK_ANSI_A), control: false, option: false, shift: true, command: false) == nil)
        #expect(HotkeyDescriptor.from(keyCode: UInt16(kVK_ANSI_5), control: false, option: false, shift: true, command: false) == nil)
        #expect(HotkeyDescriptor.from(keyCode: UInt16(kVK_Escape), control: false, option: false, shift: false, command: true) == nil)
    }

    @MainActor
    @Test("GlobalHotkeyManager registers, re-registers, and unregisters cleanly")
    func registerLifecycle() throws {
        let manager = GlobalHotkeyManager()
        defer { manager.unregister() }

        try manager.register(shortcut: "Option+Space") {}
        try manager.register(shortcut: "Option+Shift+K") {}
        try manager.register(shortcut: "Shift+Command+T") {}
        manager.unregister()
    }
}
#endif
