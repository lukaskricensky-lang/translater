#if os(macOS)
import SwiftUI
import TranslaterCore

/// Deep settings (separate window). The only place besides onboarding where the target
/// language can change.
struct SettingsView: View {
    let model: AppModel

    @ViewState private var apiKeyDraft = ""
    @ViewState private var shortcutDraft = ShortcutFormatting.defaultShortcut
    @ViewState private var backendURLDraft = BackendConfig.urlString
    @ViewState private var backendMessage: String?
    @ViewState private var errorMessage: String?
    @ViewState private var showLanguageChooser = false
    @ViewState private var busy = false

    var body: some View {
        Form {
            if let settings = model.settings {
                translationSection(settings)
                engineSection(settings)
                shortcutSection(settings)
            } else {
                Section {
                    Label("Settings are unavailable while the backend is offline.", systemImage: "bolt.horizontal.circle")
                        .foregroundStyle(.secondary)
                }
            }
            backendSection
            permissionsSection
        }
        .formStyle(.grouped)
        .tint(Brand.accent)
        .frame(minWidth: 480, minHeight: 560)
        .overlay(alignment: .bottom) {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .padding()
                    .onTapGesture { self.errorMessage = nil }
            }
        }
        .task {
            shortcutDraft = HotkeyDescriptor.parse(model.shortcut)?.canonicalString ?? model.shortcut
            await model.refreshProviders()
        }
        .onAppear { model.refreshPermissions() }
    }

    // MARK: Translation

    private func translationSection(_ settings: AppSettings) -> some View {
        Section("Translation") {
            LabeledContent("Target language") {
                HStack {
                    Text(settings.targetLanguage).fontWeight(.medium)
                    Button(showLanguageChooser ? "Done" : "Change…") { showLanguageChooser.toggle() }
                }
            }
            if showLanguageChooser {
                TargetLanguageChooser(
                    selection: Binding(
                        get: { model.settings?.targetLanguage ?? "" },
                        set: { value in save(AppSettingsPatch(targetLanguage: value)) }
                    ),
                    listHeight: 200
                )
                .padding(.vertical, 4)
            }
            Text("The source language is always detected automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Explanation style", selection: binding(\.explanationStyle) { AppSettingsPatch(explanationStyle: $0) }) {
                Text("Concise").tag(ExplanationStyle.concise)
                Text("Detailed").tag(ExplanationStyle.detailed)
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: AI engine

    private func engineSection(_ settings: AppSettings) -> some View {
        Section {
            Picker("Provider", selection: binding(\.provider) { AppSettingsPatch(provider: $0) }) {
                Text("Auto").tag(ProviderName.auto)
                Text("Gemini").tag(ProviderName.gemini)
                Text("Ollama").tag(ProviderName.ollama)
                Text("Mock (testing)").tag(ProviderName.mock)
            }

            LabeledContent("Gemini API key") {
                HStack(spacing: 6) {
                    StatusDot(ok: settings.hasGeminiApiKey)
                    Text(settings.hasGeminiApiKey ? (settings.geminiApiKeyHint ?? "Saved") : "Not set")
                        .foregroundStyle(.secondary)
                        .monospaced()
                }
            }
            HStack {
                SecureField("Gemini API key", text: $apiKeyDraft, prompt: Text("Paste a free key from AI Studio"))
                    .labelsHidden()
                Button("Save") {
                    let key = apiKeyDraft
                    apiKeyDraft = ""
                    save(AppSettingsPatch(geminiApiKey: .some(key))) { await model.refreshProviders() }
                }
                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Clear", role: .destructive) {
                    save(AppSettingsPatch(geminiApiKey: .some(nil))) { await model.refreshProviders() }
                }
                .disabled(!settings.hasGeminiApiKey)
            }
            Link("Get a free Gemini API key ($0, no credit card) ↗", destination: URL(string: "https://aistudio.google.com/apikey")!)
                .font(.caption)

            Picker("Gemini model", selection: binding(\.geminiModel) { AppSettingsPatch(geminiModel: $0) }) {
                ForEach(modelOptions(base: "auto-flash", available: model.providers?.gemini?.models ?? [], current: settings.geminiModel), id: \.self) {
                    Text($0 == "auto-flash" ? "Auto (best Flash)" : $0).tag($0)
                }
            }
            Picker("Ollama model", selection: binding(\.ollamaModel) { AppSettingsPatch(ollamaModel: $0) }) {
                ForEach(modelOptions(base: "auto", available: model.providers?.ollama?.models ?? [], current: settings.ollamaModel), id: \.self) {
                    Text($0 == "auto" ? "Auto" : $0).tag($0)
                }
            }
            Toggle("Fall back to Ollama when Gemini fails", isOn: binding(\.fallbackToOllama) { AppSettingsPatch(fallbackToOllama: $0) })
                .tint(Brand.success)

            ProviderStatusRow(name: "Gemini", entry: model.providers?.gemini)
            ProviderStatusRow(name: "Ollama", entry: model.providers?.ollama)
            Button("Refresh provider status") { Task { await model.refreshProviders() } }
        } header: {
            Text("AI engine")
        }
    }

    // MARK: Shortcut & board

    private func shortcutSection(_ settings: AppSettings) -> some View {
        Section("Shortcut & board") {
            LabeledContent("Current shortcut") {
                KeycapRow(shortcut: settings.shortcut)
            }
            ShortcutEditor(model: model, shortcut: Binding(
                get: { shortcutDraft },
                set: { value in
                    shortcutDraft = value
                    guard let parsed = HotkeyDescriptor.parse(value),
                          !HotkeyDescriptor.isEquivalent(parsed.canonicalString, model.shortcut)
                    else { return }
                    save(AppSettingsPatch(shortcut: parsed.canonicalString))
                }
            ))
            if let hotkeyError = model.hotkeyError {
                Label(hotkeyError, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Brand.warning)
                    .font(.caption)
            }
            Picker("Board side", selection: binding(\.boardSide) { AppSettingsPatch(boardSide: $0) }) {
                Text("Left").tag(BoardSide.left)
                Text("Right").tag(BoardSide.right)
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: Backend

    private var backendSection: some View {
        Section("Backend") {
            LabeledContent("Status") {
                HStack(spacing: 6) {
                    StatusDot(ok: model.launcher.status.isConnected)
                    Text(model.launcher.status.menuTitle.replacingOccurrences(of: "Backend: ", with: ""))
                }
            }
            if let detail = model.launcher.status.detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                TextField("Backend URL", text: $backendURLDraft, prompt: Text(BackendConfig.defaultURLString))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                Button("Apply") {
                    busy = true
                    Task {
                        backendMessage = await model.reconnect(toBackend: backendURLDraft)
                        busy = false
                    }
                }
                .disabled(busy)
            }
            if let backendMessage {
                Text(backendMessage).font(.caption).foregroundStyle(Brand.warning)
            }
            HStack {
                Button("Restart backend") {
                    busy = true
                    Task {
                        await model.restartBackend()
                        busy = false
                    }
                }
                .disabled(busy)
                if let log = model.launcher.logFileURL {
                    Button("Show log") { NSWorkspace.shared.activateFileViewerSelecting([log]) }
                }
                if busy { ProgressView().controlSize(.small) }
            }
        }
    }

    private var permissionsSection: some View {
        Section("Privacy permissions") {
            PermissionChecklist(model: model, compact: false)
        }
    }

    // MARK: Helpers

    private func binding<Value: Equatable>(
        _ keyPath: KeyPath<AppSettings, Value>,
        patch: @escaping (Value) -> AppSettingsPatch
    ) -> Binding<Value> {
        Binding(
            get: { model.settings![keyPath: keyPath] },
            set: { newValue in
                guard model.settings?[keyPath: keyPath] != newValue else { return }
                save(patch(newValue))
            }
        )
    }

    private func modelOptions(base: String, available: [String], current: String) -> [String] {
        var seen = Set<String>()
        return ([base] + available + [current]).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func save(_ patch: AppSettingsPatch, then follow: (@MainActor () async -> Void)? = nil) {
        Task {
            do {
                try await model.updateSettings(patch)
                errorMessage = nil
                await follow?()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct ProviderStatusRow: View {
    let name: String
    let entry: ProviderStatusEntry?

    var body: some View {
        LabeledContent(name) {
            HStack(spacing: 6) {
                StatusDot(ok: entry?.available == true)
                Text(summary).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private var summary: String {
        guard let entry else { return "Unknown" }
        if entry.available {
            let active = entry.activeModel.map { " · \($0)" } ?? ""
            return "Available\(active)"
        }
        return entry.error ?? "Unavailable"
    }
}
#endif
