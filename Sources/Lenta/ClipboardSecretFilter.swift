import Foundation
import LentaCore

/// Classifies the text extracted by RichClipboard. Never retain the match,
/// inspect files or images, or send content to a validation service.
enum ClipboardSecretFilter {
    // Match recognizable credential formats using bounded token lengths.
    // Generic API keys require an explicit credential field and a longer value.
    private static let pattern = try! NSRegularExpression(pattern: [
        #"-----BEGIN (?:(?:RSA|EC|DSA|OPENSSH|ENCRYPTED) )?PRIVATE KEY-----[ \t]*[\r\n]+(?:Proc-Type:[^\r\n]*[\r\n]+DEK-Info:[^\r\n]*[\r\n]+)?[A-Za-z0-9+/]{24}"#,
        #"(?i:\bBearer[ \t]+[A-Za-z0-9._~+/-]{24})"#,
        #"\bgh[pousr]_[A-Za-z0-9]{36,255}\b"#,
        #"\bgithub_pat_[A-Za-z0-9_]{40,255}\b"#,
        #"\bya29\.[A-Za-z0-9_-]{24,2048}\b"#,
        #"\beyJ[A-Za-z0-9_-]{8,512}\.[A-Za-z0-9_-]{8,8192}\.[A-Za-z0-9_-]{16,2048}\b"#,
        #"(?i:\b(?:api[_-]?key|access[_-]?token|refresh[_-]?token)[\"']?[ \t]{0,16}[:=][ \t]{0,16}[\"']?[A-Za-z0-9._~+/-]{24})"#
    ].joined(separator: "|"))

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

    private static func matches(_ text: String) -> Bool {
        guard text.utf8.count >= 31 else { return false }
        let range = NSRange(location: 0, length: text.utf16.count)
        return pattern.firstMatch(in: text, range: range) != nil
    }
}
