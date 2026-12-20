import Foundation

/// UI translation only. Persistent IDs, clipboard content and user names are
/// never passed through this catalog. Language is fixed for a process lifetime.
public enum L10n {
    public enum Language: String, CaseIterable, Identifiable, Sendable {
        case en, ru, de, fr, es, it
        case ptBR = "pt-BR", ja, ko, zhHans = "zh-Hans"
        case pl, nl, zhHant = "zh-Hant"
        case tr, indonesian = "id", vi, hi, cs, sv, da, nb, kk
        public var id: String { rawValue }
        public var nativeName: String {
            switch self {
            case .en: return "English"; case .ru: return "Русский"
            case .de: return "Deutsch"; case .fr: return "Français"
            case .es: return "Español"; case .it: return "Italiano"
            case .ptBR: return "Português (Brasil)"; case .ja: return "日本語"
            case .ko: return "한국어"; case .zhHans: return "简体中文"
            case .pl: return "Polski"; case .nl: return "Nederlands"; case .zhHant: return "繁體中文"
            case .tr: return "Türkçe"; case .indonesian: return "Bahasa Indonesia"
            case .vi: return "Tiếng Việt"; case .hi: return "हिन्दी"
            case .cs: return "Čeština"; case .sv: return "Svenska"
            case .da: return "Dansk"; case .nb: return "Norsk (bokmål)"
            case .kk: return "Қазақша"
            }
        }
    }
    public static let preferenceKey = "interface.language"
    public static let preferenceAtLaunch = UserDefaults.standard.string(forKey: preferenceKey) ?? "system"
    public static let language: Language = {
        if let forced = ProcessInfo.processInfo.environment["LENTA_LANGUAGE"] { return resolve([forced]) }
        return resolve(preferenceAtLaunch == "system" ? Locale.preferredLanguages : [preferenceAtLaunch])
    }()
    public static let locale = Locale(identifier: language.rawValue)
    public static func resolve(_ preferences: [String]) -> Language {
        for preference in preferences {
            let code = preference.replacingOccurrences(of: "_", with: "-").lowercased()
            if code == "no" || code.hasPrefix("no-") { return .nb }
            if code == "pt" || code.hasPrefix("pt-") { return .ptBR }
            let components = code.split(separator: "-")
            if components.first == "zh" {
                // An explicit script wins over region; Unicode extensions do
                // not turn a supported Chinese preference into English.
                if components.dropFirst().first == "hant" { return .zhHant }
                if components.dropFirst().first == "hans" { return .zhHans }
                return components.dropFirst().first.map { ["tw", "hk", "mo"].contains(String($0)) } == true ? .zhHant : .zhHans
            }
            if let value = Language(rawValue: String(code.split(separator: "-").first ?? "")) { return value }
        }
        return .en
    }
    private static let catalog: [String: [String: String]] = {
        var url = Bundle.main.url(forResource: "LentaLocalizations", withExtension: "json")
        #if SWIFT_PACKAGE
        if url == nil { url = Bundle.module.url(forResource: "LentaLocalizations", withExtension: "json") }
        #endif
        guard let url, let bytes = try? BoundedFile.read(url, maximumBytes: 4_000_000),
              let value = try? JSONDecoder().decode([String: [String: String]].self, from: bytes) else { return [:] }
        return value
    }()
    public static func tr(_ key: String, arguments: [String] = []) -> String {
        translated(key, language: language, arguments: arguments)
    }
    public static func translated(_ key: String, language: Language, arguments: [String] = []) -> String {
        let template = resolvedTemplate(key,language:language,values:catalog[key])
        guard !arguments.isEmpty else { return template }
        var result = ""
        var literalStart = template.startIndex
        var openingBrace: String.Index?
        for cursor in template.indices {
            switch template[cursor] {
            case "{":
                openingBrace = cursor
            case "}":
                if let openingBrace,
                   let index = Int(template[template.index(after: openingBrace)..<cursor]),
                   arguments.indices.contains(index) {
                    result += template[literalStart..<openingBrace]
                    result += arguments[index]
                    literalStart = template.index(after: cursor)
                }
                openingBrace = nil
            default:
                break
            }
        }
        result += template[literalStart...]
        return result
    }
    // Kept pure so fallback tests do not depend on a real message staying untranslated.
    static func resolvedTemplate(_ key:String, language:Language, values:[String:String]?) -> String {
        language == .ru ? key : values?[language.rawValue] ?? values?["en"] ?? key
    }
    public static let translatedKeys = Set(catalog.keys)
    private static let coverageCounts: [Language:Int] = Dictionary(uniqueKeysWithValues: Language.allCases.map { language in
        (language, language == .ru ? catalog.count : catalog.values.filter { $0[language.rawValue] != nil }.count)
    })
    public static func coverage(_ language: Language) -> Int {
        coverageCounts[language] ?? 0
    }
}
