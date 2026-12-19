import SwiftUI
import TranslaterCore

/// Library tab: searchable History and Wordbook, both synced with the Mac backend.
struct HistoryAndSavedView: View {
    enum Section: String, CaseIterable, Identifiable {
        case history = "History"
        case wordbook = "Wordbook"
        var id: Self { self }
    }

    @Environment(AppState.self) private var app
    @State private var section: Section = .history
    @State private var query = ""
    @State private var confirmClear = false
    @State private var editing: TranslationPayload?

    var body: some View {
        NavigationStack {
            List {
                switch section {
                case .history: historyRows
                case .wordbook: wordbookRows
                }
            }
            .overlay { emptyOverlay }
            .searchable(text: $query, prompt: section == .history ? "Search history" : "Search words and notes")
            .refreshable { await reload() }
            .task(id: "\(section.rawValue)|\(query)") {
                if !query.isEmpty {
                    try? await Task.sleep(for: .milliseconds(250)) // debounce typing
                    guard !Task.isCancelled else { return }
                }
                await reload()
            }
            .navigationTitle(section.rawValue)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Section", selection: $section) {
                        ForEach(Section.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 240)
                }
                if section == .history && !app.history.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear", role: .destructive) { confirmClear = true }
                    }
                }
            }
            .sheet(item: $editing) { entry in
                HistoryEditSheet(entry: entry)
            }
            .confirmationDialog("Clear all history?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) { Task { await app.clearHistory() } }
            } message: {
                Text("Saved words stay in your Wordbook.")
            }
        }
    }

    private func reload() async {
        switch section {
        case .history:
            async let history: Void = app.loadHistory(query: query)
            async let index: Void = app.refreshSavedIndex()
            _ = await (history, index)
        case .wordbook:
            await app.loadSaved(query: query)
        }
    }

    // MARK: - History

    private var historyRows: some View {
        ForEach(app.history) { entry in
            NavigationLink {
                HistoryDetailView(entry: entry)
            } label: {
                EntryRow(word: entry.word, translation: entry.directTranslation, context: entry.contextSentence, date: entry.createdAt, isSaved: app.isSaved(entry))
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    Task { await app.deleteHistory(entry) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                Button {
                    editing = entry
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .tint(.gray)
            }
            .contextMenu {
                Button {
                    editing = entry
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
            }
            .swipeActions(edge: .leading) {
                Button {
                    Task { await app.toggleSave(entry) }
                } label: {
                    Label(app.isSaved(entry) ? "Unsave" : "Save", systemImage: app.isSaved(entry) ? "bookmark.slash" : "bookmark")
                }
                .tint(Color(uiColor: .darkGray)) // swipe labels are always white: keep a dark fill in both modes
            }
        }
    }

    // MARK: - Wordbook

    private var wordbookRows: some View {
        ForEach(app.saved) { item in
            NavigationLink {
                SavedWordDetailView(item: item)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    EntryRow(word: item.word, translation: item.directTranslation, context: item.contextSentence, date: item.createdAt, isSaved: false)
                    if let notes = item.notes, !notes.isEmpty {
                        Label(notes, systemImage: "note.text")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    Task { await app.deleteSaved(item) }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder
    private var emptyOverlay: some View {
        let isEmpty = section == .history ? app.history.isEmpty : app.saved.isEmpty
        if isEmpty {
            if !query.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if section == .history {
                ContentUnavailableView("No lookups yet", systemImage: "clock", description: Text("Words you translate appear here."))
            } else {
                ContentUnavailableView("Your Wordbook is empty", systemImage: "bookmark", description: Text("Tap Save on a translation to keep it here."))
            }
        }
    }
}

private struct EntryRow: View {
    let word: String
    let translation: String
    let context: String
    let date: String
    let isSaved: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(word).fontWeight(.semibold)
                Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                Text(translation).foregroundStyle(Color.accentColor)
                Spacer(minLength: 4)
                if isSaved {
                    Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(Color.accentColor)
                }
                if let parsed = try? Date(date, strategy: .iso8601) {
                    Text(parsed, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            if !context.isEmpty {
                Text(context)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct HistoryDetailView: View {
    @Environment(AppState.self) private var app
    let entry: TranslationPayload

    @State private var edited: TranslationPayload?
    @State private var isEditing = false

    /// The freshest copy: the in-place updated list entry, else the last edit, else what we were opened with.
    private var shown: TranslationPayload {
        app.history.first(where: { $0.id == entry.id }) ?? edited ?? entry
    }

    var body: some View {
        let current = shown
        ScrollView {
            ResultCardView(
                result: StreamingResult(payload: current),
                isSaved: app.isSaved(current),
                onToggleSave: { Task { await app.toggleSave(current) } }
            )
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(current.word)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { isEditing = true }
            }
        }
        .sheet(isPresented: $isEditing) {
            HistoryEditSheet(entry: current) { edited = $0 }
        }
    }
}

/// Edit a History entry: fix the word, translation or context, or ask the AI to re-translate.
private struct HistoryEditSheet: View {
    private enum Work: Equatable { case saving, retranslating }
    private enum Field: Hashable { case word, translation, context }

    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    let entry: TranslationPayload
    var onUpdated: ((TranslationPayload) -> Void)? = nil

    @State private var word = ""
    @State private var directTranslation = ""
    @State private var contextSentence = ""
    @State private var didLoadDraft = false
    @State private var work: Work?
    @State private var task: Task<Void, Never>?
    @State private var notice: (text: String, isError: Bool)?
    @FocusState private var focus: Field?

    private var trimmedWord: String { word.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedTranslation: String { directTranslation.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedContext: String { contextSentence.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isBusy: Bool { work != nil }

    private var hasChanges: Bool {
        trimmedWord != entry.word || trimmedTranslation != entry.directTranslation || trimmedContext != entry.contextSentence
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Word") {
                    TextField("Word or phrase", text: $word)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .word)
                        .disabled(isBusy)
                }
                Section("Direct translation") {
                    TextField("Translation", text: $directTranslation)
                        .focused($focus, equals: .translation)
                        .disabled(isBusy)
                }
                Section {
                    TextField("Context sentence (optional)", text: $contextSentence, axis: .vertical)
                        .lineLimit(2...6)
                        .focused($focus, equals: .context)
                        .disabled(isBusy)
                } header: {
                    Text("Context sentence")
                } footer: {
                    Text("Save keeps your own translation. Re-translate asks the AI again with the word and context above.")
                }

                Section {
                    Button {
                        run(retranslate: true)
                    } label: {
                        HStack {
                            Label(work == .retranslating ? "Re-translating…" : "Re-translate", systemImage: "arrow.clockwise")
                            Spacer()
                            if work == .retranslating { ProgressView() }
                        }
                    }
                    .disabled(isBusy || trimmedWord.isEmpty)

                    if work == .retranslating {
                        Button("Stop re-translating") { task?.cancel() }
                            .foregroundStyle(.secondary)
                    }
                }

                if let notice {
                    Section {
                        Label(notice.text, systemImage: notice.isError ? "exclamationmark.triangle.fill" : "pause.circle")
                            .font(.subheadline)
                            .foregroundStyle(notice.isError ? Color.red : Color.secondary)
                    }
                }
            }
            .navigationTitle("Edit Entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        task?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if work == .saving {
                        ProgressView()
                    } else {
                        Button("Save") { run(retranslate: false) }
                            .fontWeight(.semibold)
                            .disabled(isBusy || !hasChanges || trimmedWord.isEmpty || trimmedTranslation.isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(isBusy)
            .onAppear {
                guard !didLoadDraft else { return }
                didLoadDraft = true
                word = entry.word
                directTranslation = entry.directTranslation
                contextSentence = entry.contextSentence
            }
            .onDisappear { task?.cancel() }
        }
    }

    private func run(retranslate: Bool) {
        task?.cancel()
        focus = nil
        notice = nil
        work = retranslate ? .retranslating : .saving
        task = Task {
            let updated = await app.updateHistory(
                entry,
                word: trimmedWord,
                contextSentence: trimmedContext,
                directTranslation: retranslate ? nil : trimmedTranslation,
                retranslate: retranslate
            )
            work = nil
            task = nil
            if let updated {
                onUpdated?(updated)
                dismiss()
            } else if Task.isCancelled {
                notice = ("Re-translate cancelled. Your entry is unchanged.", false)
            } else {
                notice = (app.errorMessage ?? "Could not update this entry.", true)
                app.errorMessage = nil // shown inline here, not as the app-wide alert
            }
        }
    }
}

private struct SavedWordDetailView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let item: SavedWord

    @State private var notes = ""
    @State private var isSaving = false

    private var notesChanged: Bool {
        notes.trimmingCharacters(in: .whitespacesAndNewlines) != (item.notes ?? "")
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.word).font(.title2.bold())
                    Text(item.directTranslation).font(.title3.weight(.semibold)).foregroundStyle(Color.accentColor)
                }
                .textSelection(.enabled)
                if !item.contextSentence.isEmpty {
                    Text(item.contextSentence)
                        .font(.system(.callout, design: .serif)).italic()
                        .foregroundStyle(.secondary)
                }
            }
            if !item.contextualExplanation.isEmpty {
                Section("In this context") {
                    Text(item.contextualExplanation).textSelection(.enabled)
                }
            }
            Section("Personal note") {
                TextField("Add a note, mnemonic, or example…", text: $notes, axis: .vertical)
                    .lineLimit(3...8)
                Button(isSaving ? "Saving…" : "Save note") {
                    Task {
                        isSaving = true
                        await app.updateNotes(for: item, notes: notes)
                        isSaving = false
                    }
                }
                .disabled(!notesChanged || isSaving)
            }
            Section {
                LabeledContent("Languages", value: "\(item.sourceLang) → \(item.targetLang)")
                Button("Delete from Wordbook", role: .destructive) {
                    Task {
                        await app.deleteSaved(item)
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle(item.word)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { notes = item.notes ?? "" }
    }
}
