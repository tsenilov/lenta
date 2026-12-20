import AppKit
import LentaCore

/// Only single, complete values are actionable. Never hand off arbitrary clipboard URLs.
enum CardDestination: Equatable {
    case email(String), phone(String), address(String)

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue)

    static func detect(_ content: ClipContent) -> Self? {
        guard content.kind == .text || content.kind == .link,
              content.text.utf8.count <= 512,
              (content.representations["public.utf8-plain-text"]?.count ?? 0) <= 512,
              content.additionalItems?.isEmpty != false, !content.hasImages else { return nil }
        let text = content.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil else { return nil }
        if text.contains("@") {
            guard text.range(of: #"^[a-zA-Z0-9_+-]+(?:\.[a-zA-Z0-9_+-]+)*@[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?)+$"#, options: .regularExpression) != nil else { return nil }
            return .email(text)
        }
        if text.range(of: #"^\+?(?:[0-9]{1,4}[ -]?)?(?:\([0-9]{2,5}\)[ -]?)?[0-9]+(?:[ -][0-9]+)*$"#, options: .regularExpression) != nil {
            let digits = text.filter(\.isNumber)
            guard (7...15).contains(digits.count), text.hasPrefix("+") || digits.count >= 10 else { return nil }
            return .phone((text.hasPrefix("+") ? "+" : "") + digits)
        }
        guard text.contains(where: \.isNumber), text.contains(where: \.isLetter),
              !text.contains("://"), !text.contains("?") else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        if let match = detector?.firstMatch(in: text, range: range), match.range == range,
           match.addressComponents?[.street] != nil { return .address(text) }
        // The system detector may not recognize Cyrillic street prefixes in other locales.
        if text.range(of: #"(?i)^(?:[\p{L} .-]+,\s*)?(?:ул(?:ица|\.)?|проспект|пр-т|переулок|пер\.|шоссе|наб\.)\s+[\p{L} .-]+,?\s+(?:д(?:ом|\.)?\s*)?[0-9]+[а-я]?$"#, options: .regularExpression) != nil {
            return .address(text)
        }
        return nil
    }

    var label: String {
        switch self {
        case .email: return L10n.tr("Написать письмо…")
        case .phone: return L10n.tr("Позвонить…")
        case .address: return L10n.tr("Открыть в Картах…")
        }
    }

    var url: URL? {
        switch self {
        case .email(let email): return URL(string: "mailto:" + email)
        case .phone(let number): return URL(string: "tel:" + number)
        case .address(let address):
            var components = URLComponents()
            components.scheme = "https"
            components.host = "maps.apple.com"
            components.path = "/"
            components.queryItems = [URLQueryItem(name: "q", value: address)]
            return components.url
        }
    }

    @MainActor func open() -> Bool {
        guard let url else { return false }
        switch self {
        case .email: break
        case .phone(let value), .address(let value):
            let alert = NSAlert()
            alert.messageText = value
            alert.addButton(withTitle: L10n.tr("Отмена"))
            alert.addButton(withTitle: label)
            guard alert.runModal() == .alertSecondButtonReturn else { return true }
        }
        return NSWorkspace.shared.open(url)
    }
}
