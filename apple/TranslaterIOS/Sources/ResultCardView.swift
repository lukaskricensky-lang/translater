import SwiftUI
import UIKit
import TranslaterCore

/// Streaming translation card: word-for-word translation first, then the contextual explanation
/// as it streams in, then the optional literal-vs-contextual and grammar notes.
/// Shared by the app and the Share Extension.
struct ResultCardView: View {
    let result: StreamingResult
    var isSaved: Bool = false
    var onToggleSave: (() -> Void)?
    /// Shown as a Cancel button while the result streams.
    var onCancel: (() -> Void)? = nil
    /// Shown as a Retry button once the user cancelled.
    var onRetry: (() -> Void)? = nil

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            translation
            if !result.contextSentence.isEmpty {
                contextQuote
            }
            explanation
            if let literal = result.literalVsContextual, !literal.isEmpty {
                NoteCard(title: "Literal vs. contextual", text: literal)
            }
            if let grammar = result.grammarNote, !grammar.isEmpty {
                NoteCard(title: "Grammar note", text: grammar)
            }
            if let error = result.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
            if result.isCancelled {
                Label("Stopped before it finished.", systemImage: "pause.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Divider()
            actions
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.background)
                .overlay {
                    // Subtle alabaster/graphite sheen and hairline border.
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(LinearGradient(colors: [Color.primary.opacity(0.0), Color.primary.opacity(0.035)], startPoint: .top, endPoint: .bottom))
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                }
        }
        .shadow(color: .black.opacity(0.06), radius: 14, y: 6)
        .animation(.smooth(duration: 0.25), value: result.isStreaming)
        .animation(.smooth(duration: 0.25), value: result.isCancelled)
        .animation(.smooth(duration: 0.3), value: result.header)
        .animation(.smooth(duration: 0.3), value: result.payload)
        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 12)), removal: .opacity))
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(result.word)
                    .font(.system(.title, design: .default, weight: .bold))
                    .textSelection(.enabled)
                metaLine
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if result.isCancelled {
                    Badge(text: "Cancelled")
                }
                if let source = result.sourceLang, source != "auto" {
                    Badge(text: source)
                }
                if result.cached {
                    Badge(text: "Cached", prominent: true)
                }
            }
        }
    }

    @ViewBuilder
    private var metaLine: some View {
        let parts: [Text] = [
            result.lemma.flatMap { lemma in
                lemma.caseInsensitiveCompare(result.word) == .orderedSame ? nil : Text("from \(lemma)")
            },
            result.partOfSpeech.map { Text($0).italic() },
            result.pronunciation.map { Text($0).monospaced() },
        ].compactMap { $0 }

        if !parts.isEmpty {
            HStack(spacing: 8) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in part }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var translation: some View {
        if let direct = result.directTranslation {
            Text(direct)
                .font(.system(.title, design: .default, weight: .bold))
                .foregroundStyle(Color.accentColor)
                .textSelection(.enabled)
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .leading)))
        } else if result.isStreaming {
            ShimmerBar(width: 180, height: 30)
        }
    }

    private var contextQuote: some View {
        HStack(spacing: 10) {
            Capsule().fill(.quaternary).frame(width: 3)
            Text(highlighted(result.contextSentence, word: result.word))
                .font(.system(.callout, design: .serif))
                .italic()
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("IN THIS CONTEXT")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if result.explanation.isEmpty && result.isStreaming {
                VStack(alignment: .leading, spacing: 8) {
                    ShimmerBar(width: 260, height: 13)
                    ShimmerBar(width: 190, height: 13)
                }
            } else if result.explanation.isEmpty && result.isCancelled {
                Text("No explanation yet.")
                    .font(.body)
                    .foregroundStyle(.tertiary)
            } else {
                (Text(result.explanation) + Text(result.isStreaming ? " ▍" : "").foregroundColor(.accentColor))
                    .font(.body)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.15), value: result.explanation)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            if result.isStreaming, let onCancel {
                Button(action: onCancel) {
                    Label("Cancel", systemImage: "stop.fill")
                }
                .buttonStyle(.bordered)
                .tint(.primary)
                .accessibilityHint("Stops this translation and keeps what arrived so far.")
            }
            if result.isCancelled, let onRetry {
                Button(action: onRetry) {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.monochromeProminent(.capsule))
            }
            if let onToggleSave {
                Button(action: onToggleSave) {
                    Label(isSaved ? "Saved" : "Save", systemImage: isSaved ? "bookmark.fill" : "bookmark")
                }
                .buttonStyle(.bordered)
                .tint(isSaved ? .accentColor : .secondary)
                .disabled(result.payload == nil)
                .sensoryFeedback(.success, trigger: isSaved)
            }
            Button {
                copyToPasteboard()
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .tint(.secondary)
            .disabled(result.directTranslation == nil)

            Spacer(minLength: 4)
            if let provider = result.providerLabel {
                Text(provider)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .controlSize(.small)
        .buttonBorderShape(.capsule)
    }

    private func copyToPasteboard() {
        guard let direct = result.directTranslation else { return }
        var text = "\(result.word) → \(direct)"
        if !result.explanation.isEmpty {
            text += "\n\n\(result.explanation)"
        }
        UIPasteboard.general.string = text
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private func highlighted(_ sentence: String, word: String) -> AttributedString {
        var attributed = AttributedString(sentence)
        if let range = attributed.range(of: word, options: .caseInsensitive) {
            attributed[range].foregroundColor = .primary
            attributed[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return attributed
    }
}

private struct NoteCard: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .transition(.opacity.combined(with: .offset(y: 6)))
    }
}

struct Badge: View {
    let text: String
    var prominent = false

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(prominent ? Color.accentColor : .secondary)
            .background(prominent ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.14), in: Capsule())
    }
}

private struct ShimmerBar: View {
    let width: CGFloat
    let height: CGFloat
    @State private var phase = false

    var body: some View {
        RoundedRectangle(cornerRadius: height / 3, style: .continuous)
            .fill(.fill.tertiary)
            .frame(width: width, height: height)
            .opacity(phase ? 0.45 : 1)
            .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: phase)
            .onAppear { phase = true }
            .accessibilityLabel("Loading")
    }
}
