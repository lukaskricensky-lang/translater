import SwiftUI
import TranslaterCore

/// First-run setup: 1) find the Mac, 2) pick the target language once, 3) set up a free AI engine.
struct OnboardingView: View {
    @Environment(AppState.self) private var app

    @State private var serverDraft = ""
    @State private var language = Languages.deviceDefault
    @State private var geminiKey = ""
    @State private var isConnecting = false
    @State private var isFinishing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    hero
                    serverStep
                    if app.isConnected {
                        languageStep
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                        engineStep
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                        startButton
                    }
                }
                .padding(20)
                .animation(.smooth, value: app.isConnected)
            }
            .background(Color(.systemGroupedBackground))
            .scrollDismissesKeyboard(.interactively)
            .toolbar(.hidden, for: .navigationBar)
        }
        .onAppear {
            serverDraft = app.backendURL
            if let current = app.settings?.targetLanguage, !current.isEmpty {
                language = current
            }
        }
        .onChange(of: app.settings?.targetLanguage) { _, newValue in
            if let newValue, !newValue.isEmpty { language = newValue }
        }
    }

    // MARK: - Sections

    private var hero: some View {
        VStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.accentGradient)
                .frame(width: 72, height: 72)
                .overlay(Text("T.").font(.system(size: 36, weight: .heavy, design: .rounded)).foregroundStyle(Color.onAccent))
                .shadow(color: .black.opacity(0.22), radius: 16, y: 8)
            Text("Welcome to Translater")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            Text("Tap any word in a subtitle, screenshot or article and see what it means in that exact sentence. Set it up once — after that, there is nothing to choose.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }

    private var serverStep: some View {
        StepSection(number: 1, title: "Connect to your Mac", note: "Run the Translater backend on your Mac with HOST=0.0.0.0, then enter its address (shown in System Settings → Wi‑Fi → Details).") {
            VStack(alignment: .leading, spacing: 10) {
                TextField("192.168.1.20:8787 or my-mac.local", text: $serverDraft)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(connect)
                    .padding(12)
                    .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack {
                    connectionLabel
                    Spacer()
                    Button(app.isConnected ? "Reconnect" : "Connect", action: connect)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .disabled(isConnecting || serverDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    @ViewBuilder
    private var connectionLabel: some View {
        switch app.connection {
        case .idle:
            EmptyView()
        case .connecting:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Connecting…") }
                .font(.footnote).foregroundStyle(.secondary)
        case .connected:
            Label("Connected", systemImage: "checkmark.circle.fill")
                .font(.footnote.weight(.semibold)).foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "wifi.exclamationmark")
                .font(.footnote).foregroundStyle(.red).lineLimit(3)
        }
    }

    private var languageStep: some View {
        StepSection(number: 2, title: "Translate into", note: "The source language is detected automatically, so you only pick the language you think in.") {
            NavigationLink {
                LanguagePickerList(selection: language) { language = $0 }
            } label: {
                HStack {
                    Text(language).font(.headline).foregroundStyle(.primary)
                    Spacer()
                    Text("Change").foregroundStyle(Color.accentColor)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(14)
                .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private var engineStep: some View {
        StepSection(number: 3, title: "Free AI engine", note: "Use either one — or both, with Ollama as an offline fallback.") {
            VStack(spacing: 12) {
                EngineCard(title: "Gemini", badge: geminiBadge) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Create a free key at Google AI Studio and paste it here. It is stored on your Mac only.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Link(destination: URL(string: "https://aistudio.google.com/apikey")!) {
                            Label("Open aistudio.google.com", systemImage: "arrow.up.right.square")
                                .font(.footnote.weight(.semibold))
                        }
                        SecureField(app.settings?.hasGeminiApiKey == true ? "Replace saved key (optional)" : "Paste API key (AIza…)", text: $geminiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                EngineCard(title: "Ollama", badge: ollamaBadge) {
                    Text(ollamaDetail).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var startButton: some View {
        Button {
            Task {
                isFinishing = true
                _ = await app.completeOnboarding(targetLanguage: language, geminiAPIKey: geminiKey)
                isFinishing = false
            }
        } label: {
            Group {
                if isFinishing { ProgressView().tint(Color.onAccent) } else { Text("Start Translating") }
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.monochromeProminent(.rounded(14)))
        .controlSize(.large)
        .disabled(isFinishing || language.isEmpty)
    }

    // MARK: - Engine status

    private var geminiBadge: (String, Color) {
        app.settings?.hasGeminiApiKey == true
            ? ("Key saved \(app.settings?.geminiApiKeyHint ?? "")", .green)
            : ("Free key", .accentColor)
    }

    private var ollamaBadge: (String, Color) {
        guard let ollama = app.providerStatus?.ollama else { return ("Checking…", .secondary) }
        if ollama.available { return ("Ready", .green) }
        return (ollama.models.isEmpty && ollama.error?.contains("no models") == true ? "No model" : "Not running", .orange)
    }

    private var ollamaDetail: String {
        guard let ollama = app.providerStatus?.ollama else { return "Runs fully offline on your Mac." }
        if ollama.available {
            return "\(ollama.activeModel ?? "A local model") is ready — offline and free forever."
        }
        let recommended = ollama.modelInfos.first(where: { $0.recommended == true })?.id ?? "qwen3.5:9b"
        return "Install Ollama from ollama.com on your Mac, then run “ollama pull \(recommended)”. Optional if you use Gemini."
    }

    private func connect() {
        Task {
            isConnecting = true
            await app.connect(to: serverDraft)
            if app.isConnected { serverDraft = app.backendURL }
            isConnecting = false
        }
    }
}

private struct StepSection<Content: View>: View {
    let number: Int
    let title: String
    let note: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("\(number)")
                    .font(.subheadline.bold())
                    .foregroundStyle(Color.onAccent)
                    .frame(width: 26, height: 26)
                    .background(Color.accentGradient, in: Circle())
                Text(title).font(.title3.bold())
            }
            Text(note).font(.footnote).foregroundStyle(.secondary)
            content
        }
    }
}

private struct EngineCard<Content: View>: View {
    let title: String
    let badge: (String, Color)
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text(badge.0)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .foregroundStyle(badge.1)
                    .background(badge.1.opacity(0.14), in: Capsule())
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
