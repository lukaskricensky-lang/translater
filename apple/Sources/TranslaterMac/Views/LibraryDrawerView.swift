#if os(macOS)
import SwiftUI
import TranslaterCore

/// History & Saved Wordbook drawer, sliding over the board.
struct LibraryDrawerView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                LibraryTabPicker(selection: $model.libraryTab)
                BoardIconButton(symbol: "chevron.down", help: "Close drawer") { model.libraryOpen = false }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11))
                TextField("Search words, translations, sentences", text: $model.librarySearch)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onChange(of: model.librarySearch) { model.librarySearchChanged() }
                if model.libraryLoading { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
            .padding(12)

            if let error = model.libraryError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .foregroundStyle(Brand.warning)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    switch model.libraryTab {
                    case .history:
                        if model.history.isEmpty && !model.libraryLoading {
                            EmptyLibraryView(symbol: "clock", text: "Words you look up appear here.")
                        }
                        ForEach(model.history) { item in
                            HistoryRow(model: model, item: item)
                        }
                    case .saved:
                        if model.saved.isEmpty && !model.libraryLoading {
                            EmptyLibraryView(symbol: "bookmark", text: "Save words from the board to build your wordbook.")
                        }
                        ForEach(model.saved) { item in
                            SavedRow(model: model, item: item)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task { await model.loadLibrary() }
    }
}

/// Monochrome segmented control: the selected tab uses the CTA gradient with `Brand.onAccent`,
/// so it stays legible in both appearances (the system segmented style inherits the board tint).
private struct LibraryTabPicker: View {
    @Binding var selection: LibraryTab

    var body: some View {
        HStack(spacing: 2) {
            ForEach(LibraryTab.allCases) { tab in
                let selected = tab == selection
                Button {
                    selection = tab
                } label: {
                    Text(tab == .saved ? "Wordbook" : "History")
                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .foregroundStyle(selected ? AnyShapeStyle(Brand.onAccent) : AnyShapeStyle(.secondary))
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Brand.buttonGradient)
                                    .shadow(color: .black.opacity(0.12), radius: 1, x: 0, y: 0.5)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Brand.hairline, lineWidth: 0.5))
        .animation(.easeOut(duration: 0.14), value: selection)
    }
}

private struct EmptyLibraryView: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(.tertiary)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }
}

private struct HistoryRow: View {
    let model: AppModel
    let item: TranslationPayload
    @ViewState private var hovering = false
    @ViewState private var draftWord = ""
    @ViewState private var draftTranslation = ""
    @ViewState private var draftSentence = ""

    private var isEditing: Bool { model.editingHistoryID == item.id }
    private var isSaving: Bool { model.savingHistoryID == item.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.word).font(.system(size: 13, weight: .semibold))
                        Text("→ \(item.directTranslation)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !item.contextSentence.isEmpty, !isEditing {
                        Text(item.contextSentence)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                if hovering || isEditing {
                    Button(action: toggleEditor) {
                        Image(systemName: isEditing ? "xmark.circle.fill" : "pencil").font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(isEditing ? "Close editor" : "Edit entry")
                    Button {
                        Task { await model.deleteHistoryItem(item) }
                    } label: {
                        Image(systemName: "trash").font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Brand.danger.opacity(hovering ? 0.9 : 0.6))
                    .help("Delete from history")
                    .disabled(isSaving)
                }
            }
            if isEditing {
                editor
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .libraryRow(hovering: hovering || isEditing)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isEditing ? Brand.hairline : .clear, lineWidth: 0.5)
        )
        .onHover { hovering = $0 }
        .onTapGesture { if !isEditing { model.showHistoryItem(item) } }
        .animation(.easeOut(duration: 0.16), value: isEditing)
        .onAppear { if isEditing { seedDrafts() } }
        .onChange(of: isEditing) { _, editing in
            if editing { seedDrafts() }
        }
    }

    private func seedDrafts() {
        draftWord = item.word
        draftTranslation = item.directTranslation
        draftSentence = item.contextSentence
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 7) {
            EditorField(label: "Word") {
                TextField("Word", text: $draftWord)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, weight: .semibold))
            }
            EditorField(label: "Translation") {
                TextField("Translation", text: $draftTranslation)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5))
            }
            EditorField(label: "Context sentence") {
                TextEditor(text: $draftSentence)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(height: 56)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.05)))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Brand.hairline, lineWidth: 0.5))
            }
            HStack(spacing: 6) {
                Button("Cancel") { model.cancelHistoryEdit() }
                    .buttonStyle(BoardButtonStyle())
                    .help(isSaving ? "Stop and close the editor" : "Close without saving (Esc)")
                Spacer(minLength: 4)
                if isSaving {
                    ProgressView().controlSize(.mini)
                }
                Button {
                    submit(retranslate: true)
                } label: {
                    Label("Re-translate", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(BoardButtonStyle())
                .disabled(!canSubmit)
                .help("Translate the edited word in this sentence again, in place")
                Button("Save") { submit(retranslate: false) }
                    .buttonStyle(BoardButtonStyle(prominent: true))
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(!canSubmit)
            }
        }
    }

    private var canSubmit: Bool {
        !isSaving && !draftWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func toggleEditor() {
        if isEditing {
            model.cancelHistoryEdit()
        } else {
            model.cancelHistoryEdit()
            seedDrafts()
            model.editingHistoryID = item.id
        }
    }

    private func submit(retranslate: Bool) {
        let word = draftWord
        let sentence = draftSentence
        let translation = draftTranslation
        Task {
            _ = await model.updateHistoryItem(
                item,
                word: word,
                contextSentence: sentence,
                directTranslation: retranslate ? nil : translation,
                retranslate: retranslate
            )
        }
    }
}

private struct EditorField<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
            content()
        }
    }
}

private struct SavedRow: View {
    let model: AppModel
    let item: SavedWord
    @ViewState private var hovering = false
    @ViewState private var editingNote = false
    @ViewState private var noteDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: "bookmark.fill").font(.system(size: 9)).foregroundStyle(Brand.accentStrong)
                        Text(item.word).font(.system(size: 13, weight: .semibold))
                        Text("→ \(item.directTranslation)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let notes = item.notes, !notes.isEmpty, !editingNote {
                        Text(notes)
                            .font(.system(size: 11.5))
                            .italic()
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                }
                Spacer(minLength: 4)
                if hovering || editingNote {
                    Button {
                        noteDraft = item.notes ?? ""
                        editingNote.toggle()
                    } label: {
                        Image(systemName: "square.and.pencil").font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Edit note")
                    Button {
                        Task { await model.deleteSavedItem(item) }
                    } label: {
                        Image(systemName: "trash").font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Remove from Wordbook")
                }
            }
            if editingNote {
                HStack(spacing: 6) {
                    TextField("Add a note", text: $noteDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .onSubmit(saveNote)
                    Button("Save", action: saveNote)
                        .buttonStyle(BoardButtonStyle(prominent: true))
                }
            }
        }
        .libraryRow(hovering: hovering)
        .onHover { hovering = $0 }
        .onTapGesture { if !editingNote { model.showSavedItem(item) } }
    }

    private func saveNote() {
        let draft = noteDraft
        editingNote = false
        Task { await model.updateNote(for: item, note: draft) }
    }
}

private extension View {
    func libraryRow(hovering: Bool) -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.08 : 0.04))
            )
            .contentShape(Rectangle())
    }
}
#endif
