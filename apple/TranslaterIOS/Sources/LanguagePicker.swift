import SwiftUI

struct LanguageOption: Identifiable, Hashable {
    let name: String
    let native: String
    var id: String { name }
}

enum Languages {
    static let all: [LanguageOption] = [
        ("English", "English"), ("Czech", "Čeština"), ("Slovak", "Slovenčina"), ("German", "Deutsch"),
        ("French", "Français"), ("Spanish", "Español"), ("Italian", "Italiano"), ("Portuguese", "Português"),
        ("Brazilian Portuguese", "Português (Brasil)"), ("Dutch", "Nederlands"), ("Polish", "Polski"),
        ("Ukrainian", "Українська"), ("Russian", "Русский"), ("Hungarian", "Magyar"), ("Romanian", "Română"),
        ("Bulgarian", "Български"), ("Croatian", "Hrvatski"), ("Serbian", "Српски"), ("Slovenian", "Slovenščina"),
        ("Greek", "Ελληνικά"), ("Turkish", "Türkçe"), ("Swedish", "Svenska"), ("Norwegian", "Norsk"),
        ("Danish", "Dansk"), ("Finnish", "Suomi"), ("Estonian", "Eesti"), ("Latvian", "Latviešu"),
        ("Lithuanian", "Lietuvių"), ("Arabic", "العربية"), ("Hebrew", "עברית"), ("Persian", "فارسی"),
        ("Hindi", "हिन्दी"), ("Bengali", "বাংলা"), ("Japanese", "日本語"), ("Korean", "한국어"),
        ("Chinese (Simplified)", "简体中文"), ("Chinese (Traditional)", "繁體中文"), ("Vietnamese", "Tiếng Việt"),
        ("Thai", "ไทย"), ("Indonesian", "Bahasa Indonesia"), ("Malay", "Bahasa Melayu"), ("Filipino", "Filipino"),
        ("Swahili", "Kiswahili"),
    ].map { LanguageOption(name: $0.0, native: $0.1) }

    /// Best guess from the device language, e.g. a Czech iPhone proposes "Czech".
    static var deviceDefault: String {
        guard let code = Locale.current.language.languageCode?.identifier,
              let english = Locale(identifier: "en").localizedString(forLanguageCode: code),
              let match = all.first(where: { $0.name.caseInsensitiveCompare(english) == .orderedSame })
        else { return "English" }
        return match.name
    }

    static func isKnown(_ name: String) -> Bool {
        all.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
}

/// Searchable target-language list with a "use any language" row.
/// Only presented from onboarding and Settings — never from the translate screen.
struct LanguagePickerList: View {
    let selection: String
    let onSelect: (String) -> Void

    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var filtered: [LanguageOption] {
        guard !trimmedQuery.isEmpty else { return Languages.all }
        return Languages.all.filter {
            $0.name.localizedStandardContains(trimmedQuery) || $0.native.localizedStandardContains(trimmedQuery)
        }
    }

    var body: some View {
        List {
            if !trimmedQuery.isEmpty && !Languages.isKnown(trimmedQuery) {
                Section {
                    row(name: trimmedQuery, subtitle: "Any language works — the AI understands it", systemImage: "wand.and.stars")
                }
            }
            if trimmedQuery.isEmpty && !Languages.isKnown(selection) && !selection.isEmpty {
                Section("Custom") {
                    row(name: selection, subtitle: "Custom language")
                }
            }
            Section {
                ForEach(filtered) { option in
                    row(name: option.name, subtitle: option.native)
                }
            } footer: {
                Text("The source language is always detected automatically.")
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search or type any language")
        .navigationTitle("Translate into")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(name: String, subtitle: String, systemImage: String? = nil) -> some View {
        Button {
            onSelect(name)
            dismiss()
        } label: {
            HStack {
                if let systemImage {
                    Image(systemName: systemImage).foregroundStyle(Color.accentColor)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if name.caseInsensitiveCompare(selection) == .orderedSame {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
    }
}
