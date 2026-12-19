#if os(macOS)
import SwiftUI
import TranslaterCore

/// First-run setup inside the side board: target language → free AI engine → shortcut & permissions.
struct OnboardingView: View {
    let model: AppModel

    @ViewState private var step = 0
    @ViewState private var language = ""
    @ViewState private var engine: ProviderName = .gemini
    @ViewState private var engineCheck: AppModel.EngineCheck?
    @ViewState private var shortcut = ShortcutFormatting.defaultShortcut
    @ViewState private var side: BoardSide = .right
    @ViewState private var finishing = false
    @ViewState private var finishError: String?

    private let stepTitles = ["Your language", "Free AI engine", "Shortcut & permissions"]

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch step {
                    case 0: LanguageStep(language: $language)
                    case 1: EngineStep(model: model, engine: $engine, check: $engineCheck)
                    default: ShortcutStep(model: model, shortcut: $shortcut, side: $side)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            Divider().opacity(0.5)
            footer
        }
        .onAppear {
            guard language.isEmpty, let settings = model.settings else { return }
            language = settings.targetLanguage
            shortcut = HotkeyDescriptor.parse(settings.shortcut)?.canonicalString ?? ShortcutFormatting.defaultShortcut
            side = settings.boardSide
            engine = settings.provider == .ollama ? .ollama : .gemini
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                AppMark(size: 22)
                Text("Welcome to Translater")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                BoardIconButton(symbol: "xmark", help: "Close (setup resumes next time)") { model.presenter?.hideBoard() }
            }
            HStack(spacing: 5) {
                ForEach(0..<3) { index in
                    Capsule()
                        .fill(index <= step ? Brand.accent : Color.primary.opacity(0.12))
                        .frame(height: 3)
                }
            }
            Text("Step \(step + 1) of 3 · \(stepTitles[step])")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let finishError {
                Label(finishError, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(Brand.warning)
            }
            HStack {
                if step > 0 {
                    Button("Back") { withAnimation { step -= 1 } }
                        .buttonStyle(BoardButtonStyle())
                }
                Spacer()
                if step == 1 && engineCheck?.ok != true {
                    Button("Skip for now") { withAnimation { step += 1 } }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                if step < 2 {
                    Button("Continue") { withAnimation { step += 1 } }
                        .buttonStyle(BoardButtonStyle(prominent: true))
                        .disabled(!canContinue)
                        .keyboardShortcut(.return, modifiers: [.command])
                } else {
                    Button {
                        finish()
                    } label: {
                        HStack(spacing: 5) {
                            if finishing { ProgressView().controlSize(.mini) }
                            Text("Start translating")
                        }
                    }
                    .buttonStyle(BoardButtonStyle(prominent: true))
                    .disabled(finishing || HotkeyDescriptor.parse(shortcut) == nil)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var canContinue: Bool {
        switch step {
        case 0: return !language.trimmingCharacters(in: .whitespaces).isEmpty
        case 1: return engineCheck?.ok == true
        default: return true
        }
    }

    private func finish() {
        guard let descriptor = HotkeyDescriptor.parse(shortcut) else { return }
        finishing = true
        finishError = nil
        Task {
            do {
                try await model.completeOnboarding(
                    targetLanguage: language.trimmingCharacters(in: .whitespacesAndNewlines),
                    shortcut: descriptor.canonicalString,
                    boardSide: side
                )
                if let error = model.hotkeyError { finishError = error }
            } catch {
                finishError = error.localizedDescription
            }
            finishing = false
        }
    }
}

// MARK: - Step 1

private struct LanguageStep: View {
    @Binding var language: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Translate into…")
                .font(.system(size: 20, weight: .bold, design: .serif))
            Text("Pick the language you want explanations in. The source language is always detected automatically, so the board stays free of language controls.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        TargetLanguageChooser(selection: $language, listHeight: 250)
        if !language.isEmpty {
            Label("Translating into \(language)", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Brand.accent)
        }
    }
}

// MARK: - Step 2

private struct EngineStep: View {
    let model: AppModel
    @Binding var engine: ProviderName
    @Binding var check: AppModel.EngineCheck?

    @ViewState private var apiKey = ""
    @ViewState private var ollamaModel = "auto"
    @ViewState private var testing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Pick a free AI engine")
                .font(.system(size: 20, weight: .bold, design: .serif))
            Text("Both options cost nothing. You can switch any time in Settings.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }

        EngineCard(
            title: "Google Gemini",
            subtitle: "Free tier · $0, no credit card required",
            symbol: "sparkles",
            selected: engine == .gemini
        ) { select(.gemini) }

        if engine == .gemini {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    NSWorkspace.shared.open(URL(string: "https://aistudio.google.com/apikey")!)
                } label: {
                    Label("Get a free API key", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(BoardButtonStyle())
                SecureField(keyPlaceholder, text: $apiKey)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onSubmit(test)
                testRow
            }
            .padding(.leading, 4)
            .onAppear { prefillExistingConnection() }
            .onChange(of: model.providers?.gemini?.available) { _, _ in prefillExistingConnection() }
        }

        EngineCard(
            title: "Local Ollama",
            subtitle: "100% free & offline, runs on your Mac",
            symbol: "desktopcomputer",
            selected: engine == .ollama
        ) { select(.ollama) }

        if engine == .ollama {
            VStack(alignment: .leading, spacing: 8) {
                if let ollama = model.providers?.ollama, ollama.available, !ollama.models.isEmpty {
                    Text("Installed models")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    FlowLayout(spacing: 5, lineSpacing: 5) {
                        ModelChip(id: "auto", label: "Auto", recommended: false, selected: ollamaModel == "auto") {
                            ollamaModel = "auto"
                        }
                        ForEach(ollama.modelInfos, id: \.id) { info in
                            ModelChip(
                                id: info.id,
                                label: info.displayName,
                                recommended: info.recommended == true,
                                selected: ollamaModel == info.id
                            ) { ollamaModel = info.id }
                        }
                    }
                } else {
                    Text(model.providers?.ollama?.error ?? "Ollama wasn't detected. Install it from ollama.com, then run `ollama pull qwen3.5:9b`.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("ollama.com") { NSWorkspace.shared.open(URL(string: "https://ollama.com/download")!) }
                            .buttonStyle(BoardButtonStyle())
                        Button("Detect again") { Task { await model.refreshProviders() } }
                            .buttonStyle(BoardButtonStyle())
                    }
                }
                testRow
            }
            .padding(.leading, 4)
            .onAppear { prefillExistingConnection() }
            .onChange(of: model.providers?.gemini?.available) { _, _ in prefillExistingConnection() }
        }
    }

    private var keyPlaceholder: String {
        if let settings = model.settings, settings.hasGeminiApiKey {
            return "Key saved (\(settings.geminiApiKeyHint ?? "••••")) — paste to replace"
        }
        return "Paste your Gemini API key"
    }

    private var testRow: some View {
        HStack(spacing: 8) {
            Button {
                test()
            } label: {
                HStack(spacing: 5) {
                    if testing { ProgressView().controlSize(.mini) }
                    Text("Test Connection")
                }
            }
            .buttonStyle(BoardButtonStyle(prominent: true))
            .disabled(testing || (engine == .gemini && apiKey.isEmpty && model.settings?.hasGeminiApiKey != true))
            if let check {
                Label(check.message, systemImage: check.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(check.ok ? Brand.success : Brand.warning)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func select(_ provider: ProviderName) {
        guard engine != provider else { return }
        engine = provider
        check = nil
        if provider == .ollama {
            Task {
                await model.refreshProviders()
                if let recommended = model.providers?.ollama?.modelInfos.first(where: { $0.recommended == true }) {
                    ollamaModel = recommended.id
                }
            }
        }
    }

    private func prefillExistingConnection() {
        guard check == nil,
              engine == .gemini,
              model.settings?.hasGeminiApiKey == true,
              let gemini = model.providers?.gemini,
              gemini.available,
              gemini.configured != false
        else { return }
        let suffix = gemini.activeModel.map { " · \($0)" } ?? ""
        check = AppModel.EngineCheck(ok: true, message: "Connected to Gemini\(suffix)")
    }

    private func test() {
        testing = true
        Task {
            check = engine == .gemini
                ? await model.connectGemini(apiKey: apiKey)
                : await model.connectOllama(model: ollamaModel)
            if check?.ok == true { apiKey = "" }
            testing = false
        }
    }
}

private struct EngineCard: View {
    let title: String
    let subtitle: String
    let symbol: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? Brand.accent : .secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Brand.accent : .secondary)
            }
            .card(tint: selected ? Brand.accent : nil, padding: 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ModelChip: View {
    let id: String
    let label: String
    let recommended: Bool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(label).font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                if recommended {
                    Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(Brand.warning)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(selected ? Brand.tintStrong : Color.primary.opacity(0.06)))
            .overlay(Capsule().strokeBorder(selected ? Brand.accent.opacity(0.5) : .clear, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .help(recommended ? "\(id) · recommended" : id)
    }
}

// MARK: - Step 3

private struct ShortcutStep: View {
    let model: AppModel
    @Binding var shortcut: String
    @Binding var side: BoardSide

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Shortcut & permissions")
                .font(.system(size: 20, weight: .bold, design: .serif))
            Text("Point at a word anywhere — even in fullscreen video — and press your shortcut.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "Global shortcut", symbol: "keyboard")
            ShortcutEditor(model: model, shortcut: $shortcut)
        }

        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "Board side", symbol: "sidebar.right")
            Picker("Board side", selection: $side) {
                Text("Left").tag(BoardSide.left)
                Text("Right").tag(BoardSide.right)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }

        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "Permissions", symbol: "lock.shield")
            PermissionChecklist(model: model, compact: false)
                .card(padding: 10)
        }
        .onAppear { model.boardDidShow() }
    }
}
#endif
