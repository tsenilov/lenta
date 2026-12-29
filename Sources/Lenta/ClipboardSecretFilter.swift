import Foundation
import LentaCore

/// Classifies the text extracted by RichClipboard. Never retain the match,
/// inspect files or images, or send content to a validation service.
enum ClipboardSecretFilter {
    private struct Rule {
        let pattern: NSRegularExpression
        let prefixes: [Data]
        let ignoresCase: Bool

        init(_ pattern: String, prefixes: [String], ignoresCase: Bool = false) {
            self.pattern = try! NSRegularExpression(pattern: pattern)
            self.prefixes = prefixes.map { Data($0.utf8) }
            self.ignoresCase = ignoresCase
        }
    }

    // The byte prefixes can rule out a format. Regex still verifies every match.
    // Keep each prefix mandatory for its corresponding branch of the expression.
    private static let rules = [
        Rule(#"-----BEGIN (?:(?:RSA|EC|DSA|OPENSSH|ENCRYPTED) )?PRIVATE KEY-----[ \t]*[\r\n]+(?:Proc-Type:[^\r\n]*[\r\n]+DEK-Info:[^\r\n]*[\r\n]+)?[A-Za-z0-9+/]{24}"#,
             prefixes: ["-----BEGIN "]),
        Rule(#"(?i:\bBearer[ \t]+[A-Za-z0-9._~+/-]{24})"#, prefixes: ["bearer"], ignoresCase: true),
        Rule(#"\bgh[pousr]_[A-Za-z0-9]{36,255}\b"#, prefixes: ["ghp_", "gho_", "ghu_", "ghs_", "ghr_"]),
        Rule(#"\bgithub_pat_[A-Za-z0-9_]{40,255}\b"#, prefixes: ["github_pat_"]),
        Rule(#"\bya29\.[A-Za-z0-9_-]{24,2048}\b"#, prefixes: ["ya29."]),
        Rule(#"\beyJ[A-Za-z0-9_-]{8,512}\.[A-Za-z0-9_-]{8,8192}\.[A-Za-z0-9_-]{16,2048}\b"#, prefixes: ["eyJ"]),
        Rule(#"(?i:\b(?:api[_-]?key|access[_-]?token|refresh[_-]?token)[\"']?[ \t]{0,16}[:=][ \t]{0,16}[\"']?[A-Za-z0-9._~+/-]{24})"#,
             prefixes: ["api", "access", "refresh"], ignoresCase: true),
    ]
    private static let combinedPattern = try! NSRegularExpression(
        pattern: rules.map(\.pattern.pattern).joined(separator: "|")
    )

    static func shouldSkip(_ items: [ClipItem]) -> Bool {
        items.contains { item in
            if let text = item.text, matches(text) { return true }
            // RichClipboard canonicalizes the plain representation from text.
            // A browser may separately offer an address alongside its title.
            if item.text == nil, let bytes = item.representations["public.utf8-plain-text"],
               let plain = String(data: bytes, encoding: .utf8), matches(plain) { return true }
            if let bytes = item.representations["public.url"],
               let url = String(data: bytes, encoding: .utf8), matches(url) { return true }
            return false
        }
    }

    // Every rule needs at least 16 consecutive payload bytes without
    // ASCII whitespace or controls (the shortest is the JWT signature).
    // Only rule out impossible matches. Leave punctuation, all Unicode
    // and non-contiguous strings to the existing matching logic.
    private static func mayContainPayload(_ text: String) -> Bool {
        text.utf8.withContiguousStorageIfAvailable { bytes in
            var length = 0
            for byte in bytes {
                if byte <= 0x20 { length = 0; continue }
                length += 1
                if length >= 16 { return true }
            }
            return false
        } ?? true
    }

    private static func matches(_ text: String) -> Bool {
        let count = text.utf8.count
        // The shortest recognized form is an OAuth prefix plus 24 characters.
        guard count >= 29, count < 4096 || mayContainPayload(text) else { return false }
        let range = NSRange(location: 0, length: text.utf16.count)
        // Keep the single ICU scan for small inputs and Unicode case folding.
        // The large-ASCII fast path applies only a conservative byte filter.
        guard count >= 4096, text.utf8.allSatisfy({ $0 < 128 }) else {
            return combinedPattern.firstMatch(in: text, range: range) != nil
        }

        let bytes = Data(text.utf8)
        let lowercase = Data(text.lowercased().utf8)
        return rules.contains { rule in
            let haystack = rule.ignoresCase ? lowercase : bytes
            guard let start = rule.prefixes.compactMap({ haystack.range(of: $0)?.lowerBound }).min()
            else { return false }
            // ASCII byte and UTF-16 offsets coincide. Keep the text before the
            // first prefix visible to the regex's word-boundary assertions.
            let suffix = NSRange(location: start, length: count - start)
            return rule.pattern.firstMatch(in: text, options: .withTransparentBounds, range: suffix) != nil
        }
    }
}
