#if os(macOS)
import SwiftUI
import TranslaterCore

struct TranslationResultView: View {
    let session: LookupSession
    /// Stops the in-flight lookup; shown inline while streaming.
    var onCancel: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            wordForWordCard
            explanationBlock
            if let literal = session.translation?.literalVsContextual, !literal.isEmpty {
                Callout(symbol: "arrow.left.arrow.right", title: "Literal vs. contextual", text: literal)
            }
            if let grammar = session.translation?.grammarNote, !grammar.isEmpty {
                Callout(symbol: "text.book.closed", title: "Grammar note", text: grammar)
            }
        }
        .animation(.easeOut(duration: 0.18), value: session.translation)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(session.word)
                .font(.system(size: 30, weight: .bold, design: .serif))
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .textSelection(.enabled)

            FlowLayout(spacing: 4, lineSpacing: 4) {
                if let lemma = session.translation?.lemma, !lemma.isEmpty,
                   lemma.caseInsensitiveCompare(session.word) != .orderedSame {
                    Pill(text: lemma, symbol: "arrow.turn.down.right")
                }
                if let pos = session.translation?.partOfSpeech, !pos.isEmpty {
                    Pill(text: pos)
                }
                if let pronunciation = session.translation?.pronunciation, !pronunciation.isEmpty {
                    Pill(text: pronunciation, symbol: "speaker.wave.1")
                }
                if let source = session.translation?.sourceLang, !source.isEmpty, source != "auto" {
                    Pill(text: source.uppercased(), symbol: "globe")
                        .help("Source language, auto-detected")
                }
                Pill(text: session.origin.badge, symbol: session.origin.symbol)
                if session.cached {
                    Pill(text: "Cached", symbol: "bolt.fill", tint: Brand.success, filled: true)
                }
            }
        }
    }

    // MARK: Word for word

    private var wordForWordCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SectionLabel(title: "Word for word", symbol: "arrow.right")
                Spacer(minLength: 4)
                if session.isStreaming, let onCancel {
                    InlineCancelButton(action: onCancel)
                }
            }
            if let direct = session.translation?.directTranslation {
                Text(direct)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .leading)))
            } else if session.isStreaming {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Translating…").foregroundStyle(.secondary)
                }
                .frame(height: 28)
            } else if session.isCancelled {
                Text("Stopped before a translation arrived.")
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
                    .frame(minHeight: 28, alignment: .leading)
            } else {
                Text("—").foregroundStyle(.tertiary)
            }
        }
        .heroCard(padding: 13)
    }

    // MARK: In this context

    @ViewBuilder
    private var explanationBlock: some View {
        if session.translation != nil || !session.explanation.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(title: "In this context", symbol: "text.bubble")
                if session.explanation.isEmpty && session.isStreaming {
                    SkeletonLines()
                } else if session.isStreaming {
                    TimelineView(.periodic(from: .now, by: 0.5)) { context in
                        let on = Int(context.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
                        (Text(session.explanation) + Text(" ▍").foregroundStyle(Brand.accent.opacity(on ? 1 : 0.15)))
                            .font(.system(size: 13))
                            .lineSpacing(2.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if session.explanation.isEmpty && session.isCancelled {
                    Text("Stopped before the explanation arrived.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.tertiary)
                } else {
                    Text(session.explanation)
                        .font(.system(size: 13))
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 2)
        }
    }
}

struct Callout: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.system(size: 12))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .card(padding: 10)
    }
}

/// Compact "Cancel" chip for the streaming card.
private struct InlineCancelButton: View {
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "stop.fill").font(.system(size: 7.5, weight: .bold))
                Text("Cancel").font(.system(size: 10.5, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(.secondary)
            .background(Capsule().fill(hovering ? Brand.tintStrong : Brand.tint))
            .overlay(Capsule().strokeBorder(Brand.hairline, lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Stop this lookup (Esc)")
        .accessibilityLabel("Cancel translation")
    }
}

private struct SkeletonLines: View {
    @ViewState private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach([1.0, 0.92, 0.6], id: \.self) { fraction in
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.primary.opacity(pulse ? 0.10 : 0.05))
                    .frame(height: 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .scaleEffect(x: fraction, y: 1, anchor: .leading)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

// MARK: - Captured context strip

struct ContextStripView: View {
    let model: AppModel
    let session: LookupSession

    @ViewState private var draftWord = ""
    @ViewState private var draftSentence = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                SectionLabel(title: "Captured context", symbol: "text.quote")
                Spacer()
                Button {
                    if model.editingContext {
                        closeEditor()
                    } else {
                        model.editingContext = true
                    }
                } label: {
                    Image(systemName: model.editingContext ? "xmark.circle.fill" : "pencil")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(model.editingContext ? "Cancel edit" : "Fix a misread word or sentence")
            }

            if model.editingContext {
                editor
            } else if session.sentence.isEmpty {
                Text("No surrounding sentence was captured.")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            } else {
                tappableSentence
            }
        }
        .card(padding: 10)
        .onAppear { if model.editingContext { seedDrafts() } }
        .onChange(of: model.editingContext) { _, editing in
            if editing { seedDrafts() }
        }
    }

    /// The session is a history entry: Re-translate rewrites that entry in place.
    private var historyPayload: TranslationPayload? {
        session.origin == .history ? session.payload : nil
    }

    private var isSavingHistory: Bool {
        guard let id = historyPayload?.id else { return false }
        return model.savingHistoryID == id
    }

    private func seedDrafts() {
        draftWord = session.word
        draftSentence = session.sentence
    }

    private func closeEditor() {
        if isSavingHistory { model.cancelHistoryEdit() }
        model.editingContext = false
    }

    private func retranslate() {
        if let payload = historyPayload {
            let word = draftWord
            let sentence = draftSentence
            Task {
                let ok = await model.updateHistoryItem(
                    payload,
                    word: word,
                    contextSentence: sentence,
                    directTranslation: nil,
                    retranslate: true
                )
                if ok { model.editingContext = false }
            }
        } else {
            model.lookup(
                word: draftWord,
                sentence: draftSentence,
                contextType: session.contextType,
                origin: session.origin,
                forceRefresh: true
            )
        }
    }

    private var tappableSentence: some View {
        let tokens = ContextTokenizer.tokens(in: session.sentence)
        let highlighted = ContextTokenizer.highlightedTokenID(in: tokens, word: session.word)
        return FlowLayout(spacing: 0, lineSpacing: 2) {
            ForEach(tokens) { token in
                if token.isWord {
                    ContextWordButton(text: token.text, isTarget: token.id == highlighted) {
                        if token.id != highlighted {
                            model.lookupWordInContext(ContextTokenizer.normalizedWord(token.text))
                        }
                    }
                } else {
                    Text(token.text)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .help("Click any word to translate it in this sentence")
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Word", text: $draftWord)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, weight: .semibold))
            TextEditor(text: $draftSentence)
                .font(.system(size: 12.5))
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(height: 64)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Brand.hairline, lineWidth: 0.5))
            HStack(spacing: 8) {
                if historyPayload != nil {
                    Label("Updates this history entry", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer()
                if isSavingHistory {
                    ProgressView().controlSize(.mini)
                    Button("Cancel") { model.cancelHistoryEdit() }
                        .buttonStyle(BoardButtonStyle())
                }
                Button("Re-translate", action: retranslate)
                    .buttonStyle(BoardButtonStyle(prominent: true))
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(draftWord.trimmingCharacters(in: .whitespaces).isEmpty || isSavingHistory)
            }
        }
    }
}

private struct ContextWordButton: View {
    let text: String
    let isTarget: Bool
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 13, weight: isTarget ? .semibold : .regular))
                .foregroundStyle(isTarget ? AnyShapeStyle(Brand.onAccent) : AnyShapeStyle(.primary))
                .padding(.horizontal, isTarget ? 4 : 1)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isTarget ? AnyShapeStyle(Brand.buttonGradient) : AnyShapeStyle(Color.primary.opacity(hovering ? 0.08 : 0)))
                )
                .underline(hovering && !isTarget, color: .secondary.opacity(0.6))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
#endif
