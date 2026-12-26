import Foundation

/// A language online subtitles can be searched in, by its OpenSubtitles code.
struct SubtitleLanguage: Identifiable, Equatable, Sendable {
    let code: String
    let title: String
    var id: String { code }

    static let all: [SubtitleLanguage] = [
        .init(code: "zh-cn", title: "Chinese (Simplified)"),
        .init(code: "zh-tw", title: "Chinese (Traditional)"),
        .init(code: "ze", title: "Chinese (Bilingual)"),
        .init(code: "en", title: "English"),
        .init(code: "ja", title: "Japanese"),
        .init(code: "ko", title: "Korean"),
        .init(code: "ar", title: "Arabic"),
        .init(code: "cs", title: "Czech"),
        .init(code: "da", title: "Danish"),
        .init(code: "nl", title: "Dutch"),
        .init(code: "fi", title: "Finnish"),
        .init(code: "fr", title: "French"),
        .init(code: "de", title: "German"),
        .init(code: "el", title: "Greek"),
        .init(code: "he", title: "Hebrew"),
        .init(code: "hi", title: "Hindi"),
        .init(code: "hu", title: "Hungarian"),
        .init(code: "id", title: "Indonesian"),
        .init(code: "it", title: "Italian"),
        .init(code: "ms", title: "Malay"),
        .init(code: "no", title: "Norwegian"),
        .init(code: "pl", title: "Polish"),
        .init(code: "pt-pt", title: "Portuguese"),
        .init(code: "pt-br", title: "Portuguese (Brazil)"),
        .init(code: "ro", title: "Romanian"),
        .init(code: "ru", title: "Russian"),
        .init(code: "es", title: "Spanish"),
        .init(code: "sv", title: "Swedish"),
        .init(code: "th", title: "Thai"),
        .init(code: "tr", title: "Turkish"),
        .init(code: "uk", title: "Ukrainian"),
        .init(code: "vi", title: "Vietnamese")
    ]

    static func title(for code: String) -> String {
        all.first { $0.code == code.lowercased() }?.title ?? code
    }

    /// The viewer's system languages, or English when none can be searched.
    static func defaults(preferred: [String] = Locale.preferredLanguages) -> [String] {
        var codes: [String] = []
        for identifier in preferred {
            let locale = Locale(identifier: identifier)
            guard let language = locale.language.languageCode?.identifier else { continue }
            let code: String
            switch language {
            case "zh":
                let isTraditional = locale.language.script?.identifier == "Hant" || ["TW", "HK", "MO"].contains(locale.region?.identifier)
                code = isTraditional ? "zh-tw" : "zh-cn"
            case "pt": code = locale.region?.identifier == "BR" ? "pt-br" : "pt-pt"
            case "nb", "nn": code = "no"
            default: code = language
            }
            if all.contains(where: { $0.code == code }), !codes.contains(code) { codes.append(code) }
        }
        return codes.isEmpty ? ["en"] : codes
    }
}

/// The languages chosen for online subtitle searches.
struct SubtitleLanguageStore {
    static let key = "com.alist.tv.subtitle-search-languages-v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> [String] {
        let saved = (defaults.stringArray(forKey: Self.key) ?? []).filter { code in SubtitleLanguage.all.contains { $0.code == code } }
        return saved.isEmpty ? SubtitleLanguage.defaults() : saved
    }

    func save(_ codes: [String]) { defaults.set(codes, forKey: Self.key) }
}
