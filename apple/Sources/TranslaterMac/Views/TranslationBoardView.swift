#if os(macOS)
import SwiftUI
import TranslaterCore

/// The active translation board. By design it has NO language controls: every lookup uses
/// `settings.targetLanguage` with an auto-detected source. The target can only be changed
/// during onboarding or in the Settings window.
struct TranslationBoardView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            BoardTopBar(model: model)
            if model.manualLookupOpen {
                ManualLookupView(model: model)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Divider().opacity(0.5)

            if model.libraryOpen {
                LibraryDrawerView(model: model)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        content
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)

                if model.phase == .lookup, let session = model.session {
                    ContextStripView(model: model, session: session)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                    Divider().opacity(0.5)
                    ActionFooter(model: model, session: session)
                }
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: model.libraryOpen)
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: model.manualLookupOpen)
        .animation(.easeOut(duration: 0.18), value: model.session?.isCancelled)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            IdleBoardView(model: model)
        case .capturing:
            CapturingView { model.cancelTranslation() }
        case .issue(let issue):
            IssueBanner(model: model, issue: issue)
        case .lookup:
            if let session = model.session {
                if let failure = session.failure {
                    IssueBanner(model: model, issue: failure)
                }
                if session.isCancelled {
                    CancelledBar(
                        onEdit: { model.editingContext = true },
                        onRetry: { model.retry() }
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
                TranslationResultView(session: session) { model.cancelTranslation() }
            } else {
                IdleBoardView(model: model)
            }
        }
    }
}

struct BoardTopBar: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 2) {
            AppMark(size: 16)
            Text("Translater")
                .font(.system(size: 12, weight: .semibold))
                .padding(.leading, 5)
            Spacer(minLength: 4)
            BoardIconButton(symbol: "character.cursor.ibeam", help: "Quick lookup", isActive: model.manualLookupOpen) {
                model.showManualLookup()
            }
            BoardIconButton(symbol: "books.vertical", help: "History & Wordbook", isActive: model.libraryOpen) {
                if model.libraryOpen { model.libraryOpen = false } else { model.openLibrary() }
            }
            BoardIconButton(
                symbol: model.isPinned ? "pin.fill" : "pin",
                help: model.isPinned ? "Unpin board" : "Pin board (stay open on outside clicks)",
                isActive: model.isPinned
            ) {
                model.isPinned.toggle()
            }
            BoardIconButton(symbol: "gearshape", help: "Settings…") { model.openSettings() }
            BoardIconButton(symbol: "xmark", help: "Close (Esc)") { model.presenter?.hideBoard() }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 9)
    }
}

struct ActionFooter: View {
    let model: AppModel
    let session: LookupSession

    var body: some View {
        HStack(spacing: 8) {
            Button {
                model.toggleSave()
            } label: {
                Label(session.isSaved ? "Saved" : "Save", systemImage: session.isSaved ? "bookmark.fill" : "bookmark")
            }
            .buttonStyle(BoardButtonStyle(prominent: session.isSaved))
            .disabled(!session.canSave || session.isTogglingSave)
            .help(session.isSaved ? "Remove from Wordbook" : "Save to Wordbook")

            Button {
                model.copyTranslation()
            } label: {
                let copied = model.copiedSessionID == session.id
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(BoardButtonStyle())
            .disabled(session.translation == nil)
            .keyboardShortcut("c", modifiers: [.command])

            Spacer(minLength: 4)

            if session.isStreaming {
                ProgressView().controlSize(.mini)
                Button {
                    model.cancelTranslation()
                } label: {
                    Label("Cancel", systemImage: "stop.fill")
                }
                .buttonStyle(BoardButtonStyle())
                .help("Stop this lookup (Esc)")
            } else if let payload = session.payload {
                Text(payload.model)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help("\(payload.provider) · \(payload.model)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
/// Calm notice shown after the user stops a lookup; keeps whatever already streamed in.
struct CancelledBar: View {
    let onEdit: () -> Void
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "stop.circle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Text("Cancelled")
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button(action: onEdit) {
                Label("Edit word", systemImage: "pencil")
            }
            .buttonStyle(BoardButtonStyle())
            .fixedSize()
            .help("Fix the word or sentence, then re-translate")
            Button(action: onRetry) {
                Label("Retry", systemImage: "arrow.clockwise")
            }
            .buttonStyle(BoardButtonStyle(prominent: true))
            .fixedSize()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Brand.tint))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Brand.hairline, lineWidth: 0.5))
    }
}
#endif
