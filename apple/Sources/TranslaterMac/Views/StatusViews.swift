#if os(macOS)
import SwiftUI
import TranslaterCore

// MARK: - Idle

struct IdleBoardView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Point at any word")
                    .font(.system(size: 22, weight: .bold, design: .serif))
                Text("Hover over a subtitle, article or app text and press")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                KeycapRow(shortcut: model.shortcut)
                Text("Translating into **\(model.targetLanguage)** · source language detected automatically")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 6)

            if !model.canCapture {
                PermissionChecklist(model: model, compact: true)
                    .card(tint: Brand.warning, padding: 10)
            }

            if let error = model.hotkeyError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Brand.warning)
            }

            HStack(spacing: 8) {
                Button {
                    model.showManualLookup()
                } label: {
                    Label("Type a word", systemImage: "character.cursor.ibeam")
                }
                .buttonStyle(BoardButtonStyle())
                Button {
                    model.openLibrary(.saved)
                } label: {
                    Label("Wordbook", systemImage: "bookmark")
                }
                .buttonStyle(BoardButtonStyle())
            }
        }
    }
}

struct KeycapRow: View {
    let shortcut: String

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.07))
                            .shadow(color: .black.opacity(0.18), radius: 0, x: 0, y: 1)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    )
            }
        }
        .accessibilityLabel(shortcut)
    }

    private var keys: [String] {
        guard let descriptor = HotkeyDescriptor.parse(shortcut) else { return [shortcut] }
        return descriptor.canonicalString.split(separator: "+").map { part in
            switch part {
            case "Control": return "⌃"
            case "Option": return "⌥"
            case "Shift": return "⇧"
            case "Command": return "⌘"
            default: return String(part)
            }
        }
    }
}

struct CapturingView: View {
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("Reading the word under your pointer…")
                    .font(.system(size: 12.5, weight: .medium))
                Text("Accessibility first, then on-screen OCR")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Button("Cancel", action: onCancel)
                .buttonStyle(BoardButtonStyle())
                .help("Stop reading (Esc)")
        }
        .card(padding: 12)
    }
}

// MARK: - Issues

struct IssueBanner: View {
    let model: AppModel
    let issue: BoardIssue

    var body: some View {
        switch issue {
        case .permissionsRequired:
            BannerShell(symbol: "lock.shield", title: "Permission required", tint: Brand.warning) {
                Text("Translater reads the word under your pointer with Accessibility, and video subtitles with Screen Recording.")
                PermissionChecklist(model: model, compact: false)
                Button("Type a word instead") { model.showManualLookup() }
                    .buttonStyle(BoardButtonStyle())
            }
        case .nothingUnderPointer:
            BannerShell(symbol: "text.viewfinder", title: "No text under the pointer", tint: .secondary) {
                Text("Hover directly over a word — for video, make sure the subtitle is on screen — then press the shortcut again.")
                HStack {
                    Button("Type it instead") { model.showManualLookup() }
                        .buttonStyle(BoardButtonStyle(prominent: true))
                    Button("Dismiss") { model.dismissIssue() }
                        .buttonStyle(BoardButtonStyle())
                }
            }
        case .nearbyWords(let candidates):
            BannerShell(symbol: "scope", title: "Pick the word you meant", tint: .secondary) {
                Text("Pointer was slightly off — click a nearby word to translate it:")
                    .foregroundStyle(.secondary)
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(candidates) { candidate in
                        NearbyWordChip(word: candidate.word) { model.selectNearbyCandidate(candidate) }
                    }
                }
                IssueActions {
                    Button("Type it instead") { model.showManualLookup() }
                        .buttonStyle(BoardButtonStyle())
                    Button("Dismiss") { model.dismissIssue() }
                        .buttonStyle(BoardButtonStyle())
                }
            }
        case .screenRecordingNeededForOCR:
            BannerShell(symbol: "rectangle.dashed.badge.record", title: "Screen Recording needed here", tint: Brand.warning) {
                Text("Accessibility couldn't read this text — video subtitles, images and some browser pages are only readable with on-screen OCR, which needs Screen Recording.")
                IssueActions {
                    Button("Grant Screen Recording") { Permissions.requestScreenRecording() }
                        .buttonStyle(BoardButtonStyle(prominent: true))
                    RelaunchButton()
                    Button("Type it instead") { model.showManualLookup() }
                        .buttonStyle(BoardButtonStyle())
                    Button("Dismiss") { model.dismissIssue() }
                        .buttonStyle(BoardButtonStyle())
                }
                Text("After switching Translater on in System Settings, relaunch it so macOS applies the change.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        case .captureFailed(let details):
            BannerShell(symbol: "eye.slash", title: "Screen capture blocked", tint: Brand.warning) {
                Text(details)
                Text("macOS may need you to re-approve Screen Recording, or the video is DRM-protected and can't be captured.")
                    .foregroundStyle(.secondary)
                IssueActions {
                    Button("Open Screen Recording") { Permissions.open(.screenRecording) }
                        .buttonStyle(BoardButtonStyle(prominent: true))
                    RelaunchButton()
                    Button("Type it instead") { model.showManualLookup() }
                        .buttonStyle(BoardButtonStyle())
                    Button("Dismiss") { model.dismissIssue() }
                        .buttonStyle(BoardButtonStyle())
                }
            }
        case .backendOffline:
            BackendOfflineCard(model: model)
        case .rateLimited(let message):
            BannerShell(symbol: "hourglass", title: "Rate limit reached", tint: Brand.warning) {
                Text(message)
                Text("Wait a moment, or switch to local Ollama in Settings for unlimited offline lookups.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Retry") { model.retry() }
                        .buttonStyle(BoardButtonStyle(prominent: true))
                    Button("Open Settings") { model.openSettings() }
                        .buttonStyle(BoardButtonStyle())
                }
            }
        case .providerNotConfigured(let message):
            BannerShell(symbol: "key", title: "AI engine not configured", tint: Brand.warning) {
                Text(message)
                Text("Add a free Gemini API key or pick a local Ollama model in Settings.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Open Settings") { model.openSettings() }
                        .buttonStyle(BoardButtonStyle(prominent: true))
                    Button("Retry") { model.retry() }
                        .buttonStyle(BoardButtonStyle())
                }
            }
        case .failed(let message):
            BannerShell(symbol: "exclamationmark.triangle", title: "Something went wrong", tint: Brand.danger) {
                Text(message)
                Button("Retry") { model.retry() }
                    .buttonStyle(BoardButtonStyle(prominent: true))
            }
        }
    }
}

/// Banner action row that wraps whole buttons onto the next line instead of squeezing labels.
private struct IssueActions<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) { content() }
    }
}

private struct RelaunchButton: View {
    var body: some View {
        Button {
            Permissions.relaunchApp()
        } label: {
            Label("Relaunch", systemImage: "arrow.clockwise.circle")
        }
        .buttonStyle(BoardButtonStyle())
        .disabled(!Bundle.main.bundlePath.hasSuffix(".app"))
    }
}

/// Monochrome pill for a near-miss candidate word.
private struct NearbyWordChip: View {
    let word: String
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(word)
                .lineLimit(1)
        }
        .buttonStyle(ChipStyle(hovering: hovering))
        .onHover { hovering = $0 }
        .help("Translate “\(word)”")
    }

    private struct ChipStyle: ButtonStyle {
        let hovering: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Brand.accent)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Capsule().fill(hovering || configuration.isPressed ? Brand.tintStrong : Brand.tint))
                .overlay(Capsule().strokeBorder(Brand.hairline, lineWidth: 0.5))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
                .contentShape(Capsule())
        }
    }
}

struct BannerShell<Content: View>: View {
    let symbol: String
    let title: String
    let tint: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(tint == .secondary ? Color.primary : tint)
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .font(.system(size: 12))
            .fixedSize(horizontal: false, vertical: true)
        }
        .card(tint: tint == .secondary ? nil : tint, padding: 12)
    }
}

struct BackendOfflineCard: View {
    let model: AppModel
    @ViewState private var working = false

    var body: some View {
        BannerShell(symbol: "bolt.horizontal.circle", title: title, tint: Brand.warning) {
            Text(message)
            HStack {
                Button {
                    run { await model.startBackend() }
                } label: {
                    Label("Start Local Backend", systemImage: "play.fill")
                }
                .buttonStyle(BoardButtonStyle(prominent: true))
                Button("Retry") {
                    run {
                        await model.launcher.refresh()
                        await model.loadSettings()
                        if model.session != nil { model.retry() } else { model.dismissIssue() }
                    }
                }
                .buttonStyle(BoardButtonStyle())
                if isPortConflict {
                    Button("Settings") { model.openSettings() }
                        .buttonStyle(BoardButtonStyle())
                }
                if working { ProgressView().controlSize(.small) }
            }
            .disabled(working)
        }
    }

    private var isPortConflict: Bool {
        if case .portConflict = model.launcher.status { return true }
        return false
    }

    private var title: String {
        isPortConflict ? "Backend port is busy" : "Backend offline"
    }

    private var message: String {
        model.launcher.status.detail
            ?? "The Translater backend at \(BackendConfig.urlString) isn't responding."
    }

    private func run(_ operation: @escaping @MainActor () async -> Void) {
        working = true
        Task {
            await operation()
            working = false
        }
    }
}

// MARK: - Permissions

struct PermissionChecklist: View {
    let model: AppModel
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            PermissionRow(
                title: "Accessibility",
                detail: "Reads text under the pointer in apps & browsers",
                granted: model.permissions.accessibilityGranted,
                compact: compact,
                grant: { Permissions.requestAccessibility() },
                openSettings: { Permissions.open(.accessibility) }
            )
            PermissionRow(
                title: "Screen Recording",
                detail: "OCR for video subtitles & images",
                granted: model.permissions.screenRecordingGranted,
                compact: compact,
                grant: { Permissions.requestScreenRecording() },
                openSettings: { Permissions.open(.screenRecording) }
            )
            HStack {
                Button {
                    model.refreshPermissions()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(BoardButtonStyle())
                if !compact && (!model.permissions.screenRecordingGranted || !model.permissions.accessibilityGranted) {
                    Button {
                        Permissions.relaunchApp()
                    } label: {
                        Label("Relaunch", systemImage: "arrow.clockwise.circle")
                    }
                    .buttonStyle(BoardButtonStyle())
                    .disabled(!Bundle.main.bundlePath.hasSuffix(".app"))
                }
            }
            if !compact && (!model.permissions.accessibilityGranted || !model.permissions.screenRecordingGranted) {
                Text("If Translater already looks ON in System Settings, select it, click − to remove the stale entry, then click Grant and Relaunch.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let compact: Bool
    let grant: () -> Void
    let openSettings: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(granted ? Brand.success : Brand.warning)
                .font(.system(size: 13))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium))
                if !compact {
                    Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if granted {
                Text("Granted").font(.system(size: 10.5)).foregroundStyle(.secondary)
            } else {
                Button("Grant", action: grant)
                    .buttonStyle(BoardButtonStyle(prominent: true))
                Button(action: openSettings) {
                    Image(systemName: "gear")
                }
                .buttonStyle(BoardButtonStyle())
                .help("Open System Settings")
            }
        }
    }
}
#endif
