import Foundation
import LentaCore

enum CleanLink {
    private static let tracking: Set<String> = [
        "gclid", "dclid", "gbraid", "wbraid", "fbclid", "msclkid", "yclid", "ttclid",
        "twclid", "igshid", "mc_cid", "mc_eid", "_ga", "_gl", "srsltid", "gad_source"
    ]
    private static let signatures: Set<String> = [
        "sig", "signature", "x-amz-signature", "x-goog-signature", "oauth_signature"
    ]

    static func from(_ content: ClipContent) -> String? {
        guard !content.isComposite, content.kind == .link || content.kind == .text else { return nil }
        if let result = removingTracking(from: content.text) { return result }
        guard content.kind == .link, let bytes = content.representations["public.url"],
              bytes.count <= 65_536, let url = String(data: bytes, encoding: .utf8) else { return nil }
        return removingTracking(from: url)
    }

    /// Validate the URL but retain the exact bytes of every surviving field.
    static func removingTracking(from text: String) -> String? {
        guard text.utf8.count <= 65_536, text.contains("?"),
              !text.contains(where: { $0.isWhitespace || $0.isNewline }),
              let url = URLComponents(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        let end = text.firstIndex(of: "#") ?? text.endIndex
        guard let start = text[..<end].firstIndex(of: "?") else { return nil }
        let fields = text[text.index(after: start)..<end].split(separator: "&", omittingEmptySubsequences: false)
        var kept: [Substring] = []
        for field in fields {
            let key = String(field.prefix(while: { $0 != "=" }))
            guard let name = key.removingPercentEncoding?.lowercased(), !signatures.contains(name) else { return nil }
            if !name.hasPrefix("utm_") && !tracking.contains(name) { kept.append(field) }
        }
        guard kept.count < fields.count else { return nil }
        let query = kept.isEmpty ? "" : "?" + kept.joined(separator: "&")
        return String(text[..<start]) + query + text[end...]
    }
}
