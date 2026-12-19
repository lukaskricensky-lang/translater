#if os(macOS)
import Carbon
import Foundation
import os

/// Claims the bare Escape key system-wide while the side board is on screen, so pressing Esc
/// dismisses the board instead of reaching (and exiting) a fullscreen video player underneath.
/// Uses its own Carbon hotkey signature so it coexists with `GlobalHotkeyManager`.
@MainActor
final class EscapeKeyInterceptor {
    private static let signature: OSType = 0x54_45_53_43 // 'TESC'
    private static let hotKeyID: UInt32 = 1

    private struct State: @unchecked Sendable {
        var handlerInstalled = false
        var onEscape: (@Sendable () -> Void)?
    }

    private nonisolated static let state = OSAllocatedUnfairLock(initialState: State())
    private var hotKeyRef: EventHotKeyRef?

    var isActive: Bool { hotKeyRef != nil }

    init(onEscape: @escaping @Sendable () -> Void) {
        Self.state.withLock { $0.onEscape = onEscape }
    }

    func activate() {
        guard hotKeyRef == nil else { return }
        Self.installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(kVK_Escape),
            0,
            EventHotKeyID(signature: Self.signature, id: Self.hotKeyID),
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr { hotKeyRef = ref }
    }

    func deactivate() {
        guard let ref = hotKeyRef else { return }
        UnregisterEventHotKey(ref)
        hotKeyRef = nil
    }

    private static func installHandlerIfNeeded() {
        guard !state.withLock({ $0.handlerInstalled }) else { return }

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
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
            guard err == noErr, hotKeyID.signature == EscapeKeyInterceptor.signature else {
                return OSStatus(eventNotHandledErr)
            }
            EscapeKeyInterceptor.state.withLock { $0.onEscape }?()
            return noErr
        }

        var handlerRef: EventHandlerRef?
        if InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec, nil, &handlerRef) == noErr {
            state.withLock { $0.handlerInstalled = true }
        }
    }
}
#endif
