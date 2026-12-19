import Observation
import SwiftUI
import TranslaterCore
import UIKit
import UniformTypeIdentifiers

/// Share Extension entry point: "Share → Translater" on highlighted text in Safari or any app.
///
/// The card translates immediately into the target language saved in the backend settings.
/// There is intentionally no language picker here.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()

        model.onClose = { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }

        let host = UIHostingController(rootView: ShareCardView(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)

        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        let inlineText = items.compactMap { $0.attributedContentText?.string }.first

        Task { await model.load(providers: providers, inlineText: inlineText) }
    }
}

@Observable
@MainActor
final class ShareModel {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var sharedText = ""
    private(set) var selectedTokenID: Int?
    private(set) var targetLanguage = SharedConfig.lastKnownTargetLanguage ?? "your language"
    private(set) var savedID: String?

    let session = TranslationSession()
    var onClose: () -> Void = {}

    private var client: TranslaterClient?

    /// Short selections are translated straight away; longer passages become a tap-any-word reader.
    var isPassage: Bool { sharedText.split(whereSeparator: \.isWhitespace).count > 4 }

    func load(providers: [NSItemProvider], inlineText: String?) async {
        var text = inlineText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.isEmpty {
            for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                if let loaded = await Self.loadText(from: provider), !loaded.isEmpty {
                    text = loaded.trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
        }

        guard !text.isEmpty else {
            phase = .failed("Select a word or sentence first, then share it to Translater.")
            return
        }
        sharedText = String(text.prefix(4000))

        do {
            client = try SharedConfig.makeClient()
        } catch {
            phase = .failed("Open the Translater app once to connect it to your Mac.")
            return
        }

        phase = .ready
        if !isPassage {
            translate(word: sharedText, context: "")
        }
        await refreshTargetLanguage()
    }

    func translate(word: String, context: String, tokenID: Int? = nil) {
        guard let client else { return }
        selectedTokenID = tokenID
        savedID = nil
        session.start(client: client, word: word, contextSentence: context, contextType: .browser)
    }

    func toggleSave() async {
        guard let client, let payload = session.result?.payload else { return }
        do {
            if let savedID {
                try await client.deleteSaved(id: savedID)
                self.savedID = nil
            } else {
                savedID = try await client.saveWord(SaveWordRequest(from: payload)).id
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func refreshTargetLanguage() async {
        guard let client, let settings = try? await client.getSettings() else { return }
        targetLanguage = settings.targetLanguage
        SharedConfig.lastKnownTargetLanguage = settings.targetLanguage
    }

    private static func loadText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { value, _ in
                continuation.resume(returning: value)
            }
        }
    }
}

struct ShareCardView: View {
    @Bindable var model: ShareModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 6) {
                        Text("Auto-detect").foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                        Text(model.targetLanguage).fontWeight(.semibold)
                    }
                    .font(.footnote)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.fill.tertiary, in: Capsule())

                    content
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Translater")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.onClose() }
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, minHeight: 120)
        case .failed(let message):
            ContentUnavailableView("Can’t translate", systemImage: "exclamationmark.bubble", description: Text(message))
        case .ready:
            if model.isPassage {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tap any word").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    ReaderTokensView(text: model.sharedText, selectedTokenID: model.selectedTokenID) { token, word, sentence in
                        model.translate(word: word, context: sentence, tokenID: token.id)
                    }
                }
                .padding(16)
                .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            if let result = model.session.result {
                ResultCardView(
                    result: result,
                    isSaved: model.savedID != nil,
                    onToggleSave: { Task { await model.toggleSave() } },
                    onCancel: { model.session.cancel() },
                    onRetry: { model.translate(word: result.word, context: result.contextSentence, tokenID: model.selectedTokenID) }
                )
            }
        }
    }
}
