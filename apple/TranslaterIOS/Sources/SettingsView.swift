import SwiftUI
import TranslaterCore

/// Deep settings — together with onboarding, the only place where the target language can change.
struct SettingsView: View {
    @Environment(AppState.self) private var app

    @State private var geminiKeyDraft = ""
    @State private var serverDraft = ""
    @State private var confirmRemoveKey = false

    var body: some View {
        NavigationStack {
            Form {
                healthSection
                if let settings = app.settings {
                    languageSection(settings)
                    engineSection(settings)
                    geminiSection(settings)
                    ollamaSection(settings)
                }
                serverSection
            }
            .navigationTitle("Settings")
            .refreshable { await app.refreshStatus() }
            .task { await app.refreshStatus() }
            .onAppear { serverDraft = app.backendURL }
        }
    }

    // MARK: - Health

    private var healthSection: some View {
        Section {
            HStack(spacing: 12) {
                Circle()
                    .fill(health.color)
                    .frame(width: 10, height: 10)
                    .background(Circle().fill(health.color.opacity(0.25)).frame(width: 20, height: 20))
                VStack(alignment: .leading, spacing: 2) {
                    Text(health.title).font(.headline)
                    if !health.detail.isEmpty {
                        Text(health.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    Task { await app.refreshStatus() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Refresh engine status")
            }
            .padding(.vertical, 4)
        }
    }

    private var health: (title: String, detail: String, color: Color) {
        guard let status = app.providerStatus else {
            return app.isConnected ? ("Checking engine…", "", .secondary) : ("Not connected", app.backendURL, .red)
        }
        let active = status.activeProvider ?? "unknown"
        let entry: ProviderStatusEntry? = switch active {
        case "gemini": status.gemini
        case "ollama": status.ollama
        default: status.mock
        }
        if active == "mock" {
            return ("Mock engine", "Demo answers. Add a Gemini key or start Ollama.", .orange)
        }
        if entry?.available == true {
            return ("\(active.capitalized) ready", entry?.activeModel ?? "", .green)
        }
        return ("\(active.capitalized) unavailable", entry?.error ?? "", .red)
    }

    // MARK: - Language

    private func languageSection(_ settings: AppSettings) -> some View {
        Section {
            NavigationLink {
                LanguagePickerList(selection: settings.targetLanguage) { name in
                    Task { await app.updateSettings(AppSettingsPatch(targetLanguage: name)) }
                }
            } label: {
                LabeledContent("Target language", value: settings.targetLanguage)
            }
        } header: {
            Text("Translate into")
        } footer: {
            Text("The source language is always detected automatically.")
        }
    }

    // MARK: - Engine

    private func engineSection(_ settings: AppSettings) -> some View {
        Section("AI engine") {
            Picker("Provider", selection: binding(settings.provider) { AppSettingsPatch(provider: $0) }) {
                Text("Automatic").tag(ProviderName.auto)
                Text("Gemini").tag(ProviderName.gemini)
                Text("Ollama").tag(ProviderName.ollama)
                Text("Mock").tag(ProviderName.mock)
            }
            Toggle("Fall back to Ollama", isOn: binding(settings.fallbackToOllama) { AppSettingsPatch(fallbackToOllama: $0) })
            Picker("Explanation style", selection: binding(settings.explanationStyle) { AppSettingsPatch(explanationStyle: $0) }) {
                Text("Concise").tag(ExplanationStyle.concise)
                Text("Detailed").tag(ExplanationStyle.detailed)
            }
            .pickerStyle(.segmented)
        }
    }

    private func geminiSection(_ settings: AppSettings) -> some View {
        Section {
            LabeledContent("API key", value: settings.hasGeminiApiKey ? (settings.geminiApiKeyHint ?? "Saved") : "Not set")
            HStack {
                SecureField(settings.hasGeminiApiKey ? "Replace key" : "Paste key (AIza…)", text: $geminiKeyDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save") {
                    let key = geminiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        var patch = AppSettingsPatch()
                        patch.geminiApiKey = .some(key)
                        if await app.updateSettings(patch) {
                            geminiKeyDraft = ""
                            await app.refreshStatus()
                        }
                    }
                }
                .disabled(geminiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if settings.hasGeminiApiKey {
                Button("Remove key", role: .destructive) { confirmRemoveKey = true }
                    .confirmationDialog("Remove the stored Gemini key?", isPresented: $confirmRemoveKey, titleVisibility: .visible) {
                        Button("Remove", role: .destructive) {
                            Task {
                                var patch = AppSettingsPatch()
                                patch.geminiApiKey = .some(nil) // explicit JSON null clears the key
                                await app.updateSettings(patch)
                                await app.refreshStatus()
                            }
                        }
                    }
            }
            Picker("Model", selection: binding(settings.geminiModel) { AppSettingsPatch(geminiModel: $0) }) {
                ForEach(modelOptions(current: settings.geminiModel, infos: app.providerStatus?.gemini?.modelInfos ?? []), id: \.id) { info in
                    Text(info.recommended == true ? "\(info.displayName) ★" : info.displayName).tag(info.id)
                }
            }
        } header: {
            Text("Gemini (free tier)")
        } footer: {
            Text("Get a free key at [aistudio.google.com](https://aistudio.google.com/apikey). It is stored on your Mac, not on this iPhone.")
        }
    }

    private func ollamaSection(_ settings: AppSettings) -> some View {
        Section {
            Picker("Model", selection: binding(settings.ollamaModel) { AppSettingsPatch(ollamaModel: $0) }) {
                ForEach(
                    modelOptions(
                        current: settings.ollamaModel,
                        infos: [ProviderModelInfo(id: "auto", displayName: "Automatic (best installed)")] + (app.providerStatus?.ollama?.modelInfos ?? [])
                    ),
                    id: \.id
                ) { info in
                    Text(info.recommended == true ? "\(info.displayName) ★" : info.displayName).tag(info.id)
                }
            }
            if let ollama = app.providerStatus?.ollama {
                LabeledContent("Status", value: ollama.available ? "Running" : (ollama.error ?? "Not running"))
            }
        } header: {
            Text("Ollama (local, offline)")
        }
    }

    // MARK: - Backend server

    private var serverSection: some View {
        Section {
            TextField("http://192.168.1.20:8787", text: $serverDraft)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button {
                Task {
                    if await app.connect(to: serverDraft) { serverDraft = app.backendURL }
                }
            } label: {
                HStack {
                    Text("Connect")
                    Spacer()
                    switch app.connection {
                    case .connecting: ProgressView()
                    case .connected: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                    case .idle: EmptyView()
                    }
                }
            }
            if case .failed(let message) = app.connection {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Backend on your Mac")
        } footer: {
            Text("Start the backend with HOST=0.0.0.0 and use your Mac’s Wi‑Fi address. The Share Extension uses the same address.")
        }
    }

    // MARK: - Helpers

    /// Binding that PATCHes the backend on change; the UI then reflects the server's answer.
    private func binding<Value>(_ value: Value, patch: @escaping (Value) -> AppSettingsPatch) -> Binding<Value> {
        Binding(
            get: { value },
            set: { newValue in Task { await app.updateSettings(patch(newValue)) } }
        )
    }

    private func modelOptions(current: String, infos: [ProviderModelInfo]) -> [ProviderModelInfo] {
        var options = infos
        if !options.contains(where: { $0.id == current }) {
            options.insert(ProviderModelInfo(id: current, displayName: current), at: 0)
        }
        return options
    }
}
