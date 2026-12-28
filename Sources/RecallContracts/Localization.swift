import Foundation

package enum AppLanguage: String, CaseIterable, Sendable {
    case system
    case english = "en"
    case chinese = "zh-Hans"

    package static let preferenceKey = "recall.language"
    // A session keeps a single language, including feature metadata created at startup.
    package static let current: Self = {
        let override = ProcessInfo.processInfo.environment["RECALL_LANGUAGE"]
        let saved = override ?? UserDefaults.standard.string(forKey: preferenceKey)
        return resolve(saved, preferred: Locale.preferredLanguages)
    }()

    package static func resolve(_ saved: String?, preferred: [String]) -> Self {
        if let saved, let language = Self(rawValue: saved), language != .system { return language }
        for identifier in preferred {
            switch Locale(identifier: identifier).language.languageCode?.identifier {
            case "zh": return .chinese
            case "en": return .english
            default: continue
            }
        }
        return .english
    }

    package var locale: Locale { Locale(identifier: self == .chinese ? "zh-CN" : "en-US") }
    // Model instructions use Chinese grammar, with a target language for generated prose.
    package var writingLanguage: String { self == .chinese ? "中文" : "英文" }

    package var recognitionLanguages: [String] {
        self == .chinese ? ["zh-Hans", "en-US"] : ["en-US", "zh-Hans"]
    }
}

package enum L10n {
    // Use the original Chinese strings as lookup keys, including legacy enum values.
    private static let catalogs: [AppLanguage: Bundle] = {
        var result = [AppLanguage: Bundle]()
        for language in AppLanguage.allCases where language != .system {
            if let url = Bundle.module.url(forResource: language.rawValue, withExtension: "lproj") {
                result[language] = Bundle(url: url)
            }
        }
        return result
    }()

    package static func searchTerms(_ key: String) -> String {
        let english = text(key, language: .english)
        return english == key ? key : key + " " + english
    }

    package static func text(_ key: String, _ values: String..., language: AppLanguage = .current) -> String {
        let translated = catalogs[language]?.localizedString(forKey: key, value: key, table: nil) ?? key
        guard !values.isEmpty else { return translated }
        // Substitute once, so text supplied by a user can contain literal format tokens.
        let parts = translated.components(separatedBy: "%@")
        guard parts.count == values.count + 1 else { return translated }
        var result = parts[0]
        for (value, suffix) in zip(values, parts.dropFirst()) {
            result += value + suffix
        }
        return result
    }
}
