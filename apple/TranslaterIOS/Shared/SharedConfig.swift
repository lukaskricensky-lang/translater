import Foundation
import TranslaterCore

/// Configuration shared between the app and the Share Extension through an App Group.
///
/// The backend runs on the user's Mac, so the only thing the phone must remember is where that Mac is.
enum SharedConfig {
    static let appGroup = "group.app.translater.ios"
    static let defaultPort = 8787
    static let defaultBackendURL = "http://127.0.0.1:\(defaultPort)"

    private static let backendURLKey = "backendURL"
    private static let targetLanguageKey = "lastKnownTargetLanguage"

    /// Falls back to standard defaults when the App Group is not provisioned (e.g. a free signing team).
    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    static var backendURL: String {
        get { defaults.string(forKey: backendURLKey) ?? defaultBackendURL }
        set { defaults.set(newValue, forKey: backendURLKey) }
    }

    /// Cached copy of `AppSettings.targetLanguage`, used only as a read-only label before the backend answers.
    static var lastKnownTargetLanguage: String? {
        get { defaults.string(forKey: targetLanguageKey) }
        set { defaults.set(newValue, forKey: targetLanguageKey) }
    }

    /// Accepts `192.168.1.20`, `my-mac.local:8787`, or a full URL and returns `http://host:port`.
    static func normalizedURL(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.contains("://") {
            value = "http://" + value
        }
        while value.hasSuffix("/") {
            value.removeLast()
        }
        if var components = URLComponents(string: value), components.port == nil, components.scheme == "http" {
            components.port = defaultPort
            value = components.string ?? value
        }
        return value
    }

    static func makeClient(_ raw: String = backendURL) throws -> TranslaterClient {
        try TranslaterClient(baseURLString: normalizedURL(raw))
    }
}
