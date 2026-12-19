#if os(macOS)
import AppKit
import SwiftUI
import TranslaterCore

/// Shortcut picker shared by onboarding and Settings: a live key recorder, a 2×2 grid of
/// presets, and a tucked-away typed fallback.
struct ShortcutEditor: View {
    let model: AppModel
    @Binding var shortcut: String

    @ViewState private var showsTypedEntry = false
    @ViewState private var custom = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ShortcutRecorderButton(model: model, shortcut: $shortcut)

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 8
            ) {
                ForEach(ShortcutFormatting.presets, id: \.self) { preset in
                    PresetKeycapButton(
                        preset: preset,
                        selected: HotkeyDescriptor.isEquivalent(shortcut, preset)
                    ) {
                        shortcut = preset
                        custom = ""
                    }
                }
            }

            typedEntry
        }
    }

    @ViewBuilder
    private var typedEntry: some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { showsTypedEntry.toggle() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: showsTypedEntry ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                Text("Or type it manually")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        if showsTypedEntry {
            HStack(spacing: 6) {
                TextField("e.g. Control+Option+L", text: $custom)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onSubmit(applyCustom)
                Button("Use", action: applyCustom)
                    .buttonStyle(BoardButtonStyle())
                    .disabled(HotkeyDescriptor.parse(custom) == nil)
            }
            if !custom.isEmpty {
                if let parsed = HotkeyDescriptor.parse(custom) {
                    Label("\(ShortcutFormatting.glyphs(for: parsed.canonicalString)) — \(parsed.canonicalString)", systemImage: "checkmark.circle")
                        .font(.system(size: 11)).foregroundStyle(Brand.success)
                } else {
                    Label("Needs a modifier (⌃ ⌥ ⇧ ⌘) plus a letter, digit, Space or F-key.", systemImage: "exclamationmark.circle")
                        .font(.system(size: 11)).foregroundStyle(Brand.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func applyCustom() {
        guard let parsed = HotkeyDescriptor.parse(custom) else { return }
        shortcut = parsed.canonicalString
    }
}

/// One full-width keycap preset in the 2×2 grid.
private struct PresetKeycapButton: View {
    let preset: String
    let selected: Bool
    let action: () -> Void

    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(ShortcutFormatting.keycapLabel(for: preset))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(selected ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary))
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Brand.accent)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(fill)
                    .shadow(color: .black.opacity(selected ? 0 : 0.14), radius: 0, x: 0, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(selected ? Brand.accent.opacity(0.65) : Color.primary.opacity(hovering ? 0.2 : 0.1), lineWidth: selected ? 1 : 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .frame(maxWidth: .infinity)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: selected)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(preset)
        .accessibilityLabel(preset)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var fill: Color {
        if selected { return Brand.tintStrong }
        return Color.primary.opacity(hovering ? 0.10 : 0.06)
    }
}

/// Plain button that dips slightly while pressed, so a click always feels registered.
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Click, then press the real key combination. Reads physical key codes, so ⇧⌥ + letter works
/// on every keyboard layout even though Option turns those keys into dead-key characters.
struct ShortcutRecorderButton: View {
    let model: AppModel
    @Binding var shortcut: String

    private enum Feedback: Equatable {
        case recorded(String)
        case rejected(String)
    }

    /// Holds the `NSEvent` local monitor token across view updates.
    private final class MonitorBox {
        var token: Any?
    }

    @ViewState private var recording = false
    @ViewState private var heldModifiers: NSEvent.ModifierFlags = []
    @ViewState private var feedback: Feedback?
    @ViewState private var hovering = false
    @ViewState private var monitor = MonitorBox()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                well
            }
            .buttonStyle(PressableStyle())
            .onHover { hovering = $0 }
            .accessibilityLabel(recording ? "Recording shortcut. Press keys, or Escape to cancel." : "Record a new shortcut. Current: \(shortcut)")

            if let feedback {
                switch feedback {
                case .recorded(let value):
                    Label("Shortcut set to \(ShortcutFormatting.glyphs(for: value))", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Brand.success)
                case .rejected(let message):
                    Label(message, systemImage: "exclamationmark.circle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Brand.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onDisappear { stop() }
        .onChange(of: model.isRecordingShortcut) { _, isRecording in
            // Something else ended recording (board hidden, another recorder): drop our monitor.
            if !isRecording, recording { stop() }
        }
    }

    // MARK: Appearance

    private var well: some View {
        HStack(spacing: 10) {
            if recording {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Press your shortcut…")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Brand.accent)
                    HStack(spacing: 4) {
                        ForEach(Self.modifierKeys, id: \.glyph) { key in
                            ModifierGlyph(glyph: key.glyph, held: heldModifiers.contains(key.flag))
                        }
                        Text("+ key")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Text("Esc to cancel")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    KeycapRow(shortcut: shortcut)
                    Text("Click to record shortcut")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Circle().fill(Brand.accent).frame(width: 6, height: 6)
                    Text("Record")
                }
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(hovering ? Brand.tintStrong : Brand.tint))
                .foregroundStyle(Brand.accent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(recording ? Brand.tint : Color.primary.opacity(hovering ? 0.07 : 0.045))
        )
        .overlay { border }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var border: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        if recording {
            TimelineView(.animation) { context in
                let phase = context.date.timeIntervalSinceReferenceDate * 3.2
                shape.strokeBorder(Brand.accent.opacity(0.45 + 0.45 * (0.5 + 0.5 * sin(phase))), lineWidth: 1.5)
            }
        } else {
            shape.strokeBorder(Color.primary.opacity(hovering ? 0.18 : 0.08), lineWidth: 0.5)
        }
    }

    private static let modifierKeys: [(glyph: String, flag: NSEvent.ModifierFlags)] = [
        ("⌃", .control), ("⌥", .option), ("⇧", .shift), ("⌘", .command),
    ]

    // MARK: Recording

    private func toggle() {
        recording ? stop() : start()
    }

    private func start() {
        guard !recording else { return }
        recording = true
        feedback = nil
        heldModifiers = []
        model.setShortcutRecording(true)
        monitor.token = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            MainActor.assumeIsolated { handle(event) } ? nil : event
        }
    }

    private func stop() {
        if let token = monitor.token {
            NSEvent.removeMonitor(token)
            monitor.token = nil
        }
        guard recording else { return }
        recording = false
        heldModifiers = []
        model.setShortcutRecording(false)
    }

    /// Returns `true` when the event was consumed.
    private func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .flagsChanged:
            heldModifiers = event.modifierFlags.intersection(ShortcutFormatting.hotkeyModifiers)
            return false
        case .keyDown:
            switch ShortcutFormatting.capture(keyCode: event.keyCode, flags: event.modifierFlags) {
            case .cancelled:
                feedback = nil
                stop()
            case .recorded(let descriptor):
                shortcut = descriptor.canonicalString
                feedback = .recorded(descriptor.canonicalString)
                stop()
            case .rejected(let message):
                feedback = .rejected(message)
            }
            return true
        default:
            return false
        }
    }
}

private struct ModifierGlyph: View {
    let glyph: String
    let held: Bool

    var body: some View {
        Text(glyph)
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .frame(width: 22, height: 20)
            .foregroundStyle(held ? AnyShapeStyle(Brand.onAccent) : AnyShapeStyle(.tertiary))
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(held ? AnyShapeStyle(Brand.buttonGradient) : AnyShapeStyle(Color.primary.opacity(0.06)))
            )
            .animation(.easeOut(duration: 0.08), value: held)
    }
}
#endif
