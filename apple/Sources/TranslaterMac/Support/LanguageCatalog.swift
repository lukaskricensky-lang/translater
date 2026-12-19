import Foundation

/// A target language the user can pick during onboarding or in Settings.
/// The backend stores the target language as a free-form English name (e.g. "Czech"),
/// so `name` is the value persisted via `AppSettingsPatch.targetLanguage`.
struct LanguageOption: Identifiable, Hashable, Sendable {
    let name: String
    let nativeName: String
    let code: String

    var id: String { name }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        return name.localizedCaseInsensitiveContains(q)
            || nativeName.localizedCaseInsensitiveContains(q)
            || code.caseInsensitiveCompare(q) == .orderedSame
    }
}

enum LanguageCatalog {
    static let popular: [LanguageOption] = [
        LanguageOption(name: "English", nativeName: "English", code: "en"),
        LanguageOption(name: "Czech", nativeName: "Čeština", code: "cs"),
        LanguageOption(name: "Slovak", nativeName: "Slovenčina", code: "sk"),
        LanguageOption(name: "Spanish", nativeName: "Español", code: "es"),
        LanguageOption(name: "German", nativeName: "Deutsch", code: "de"),
        LanguageOption(name: "French", nativeName: "Français", code: "fr"),
        LanguageOption(name: "Italian", nativeName: "Italiano", code: "it"),
        LanguageOption(name: "Portuguese", nativeName: "Português", code: "pt"),
        LanguageOption(name: "Brazilian Portuguese", nativeName: "Português do Brasil", code: "pt-BR"),
        LanguageOption(name: "Polish", nativeName: "Polski", code: "pl"),
        LanguageOption(name: "Ukrainian", nativeName: "Українська", code: "uk"),
        LanguageOption(name: "Russian", nativeName: "Русский", code: "ru"),
        LanguageOption(name: "Dutch", nativeName: "Nederlands", code: "nl"),
        LanguageOption(name: "Swedish", nativeName: "Svenska", code: "sv"),
        LanguageOption(name: "Norwegian", nativeName: "Norsk", code: "no"),
        LanguageOption(name: "Danish", nativeName: "Dansk", code: "da"),
        LanguageOption(name: "Finnish", nativeName: "Suomi", code: "fi"),
        LanguageOption(name: "Hungarian", nativeName: "Magyar", code: "hu"),
        LanguageOption(name: "Romanian", nativeName: "Română", code: "ro"),
        LanguageOption(name: "Bulgarian", nativeName: "Български", code: "bg"),
        LanguageOption(name: "Croatian", nativeName: "Hrvatski", code: "hr"),
        LanguageOption(name: "Serbian", nativeName: "Српски", code: "sr"),
        LanguageOption(name: "Slovenian", nativeName: "Slovenščina", code: "sl"),
        LanguageOption(name: "Greek", nativeName: "Ελληνικά", code: "el"),
        LanguageOption(name: "Turkish", nativeName: "Türkçe", code: "tr"),
        LanguageOption(name: "Japanese", nativeName: "日本語", code: "ja"),
        LanguageOption(name: "Korean", nativeName: "한국어", code: "ko"),
        LanguageOption(name: "Chinese (Simplified)", nativeName: "简体中文", code: "zh-Hans"),
        LanguageOption(name: "Chinese (Traditional)", nativeName: "繁體中文", code: "zh-Hant"),
        LanguageOption(name: "Vietnamese", nativeName: "Tiếng Việt", code: "vi"),
        LanguageOption(name: "Thai", nativeName: "ไทย", code: "th"),
        LanguageOption(name: "Indonesian", nativeName: "Bahasa Indonesia", code: "id"),
        LanguageOption(name: "Hindi", nativeName: "हिन्दी", code: "hi"),
        LanguageOption(name: "Arabic", nativeName: "العربية", code: "ar"),
        LanguageOption(name: "Hebrew", nativeName: "עברית", code: "he"),
        LanguageOption(name: "Persian", nativeName: "فارسی", code: "fa"),
    ]

    static func search(_ query: String) -> [LanguageOption] {
        popular.filter { $0.matches(query) }
    }

    static func option(named name: String) -> LanguageOption? {
        popular.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
}
