import Foundation

/// A second, local lookup only. Never change the field, saved rules or clipboard.
enum SearchLayout {
    private static let english = Array("`qwertyuiop[]asdfghjkl;'zxcvbnm,.")
    private static let russian = Array("ёйцукенгшщзхъфывапролджэячсмитьбю")
    private static let toRussian = Dictionary(uniqueKeysWithValues: zip(english, russian))
    private static let toEnglish = Dictionary(uniqueKeysWithValues: zip(russian, english))

    static func alternative(for query: String) -> String? {
        guard (3...128).contains(query.utf8.count) else { return nil }
        let lower = query.lowercased()
        let reverse = lower.contains { toEnglish[$0] != nil }
        let map = reverse ? toEnglish : toRussian
        var letters = 0
        var result = ""
        for key in lower {
            if key == " " { result.append(key); continue }
            guard let replacement = map[key] else { return nil }
            if key.isLetter { letters += 1 }
            result.append(replacement)
        }
        // Exclude short, mixed-script, URL-like and programming queries.
        guard letters >= 3, !lower.contains("."), !result.contains("..") else { return nil }
        return result
    }
}
