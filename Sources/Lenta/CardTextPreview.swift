import Combine
import Foundation
import LentaCore

/// Only short, independent strings are retained. The source remains intact for
/// copy, search, sharing, quick preview and export.
struct CardTextPreview {
    static let budget = 2048
    let body: String
    let label: String
    let composite: Bool

    func accessibleName(_ kind: ClipKind) -> String {
        if !label.isEmpty { return label }
        switch kind {
        case .image: return L10n.tr("Изображение")
        case .files: return L10n.tr("Файлы")
        case .link: return L10n.tr("Ссылки")
        case .code: return L10n.tr("Код")
        case .text: return L10n.tr("Текст")
        }
    }

    init(_ clip: Clip) {
        let content = clip.content?.value
        let text = Self.prefix(content?.text ?? "", limit: Self.budget)
        let title = Self.prefix(clip.title?.value ?? "", limit: 256)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        label = title.isEmpty ? String(text.drop(while: { $0.isWhitespace }).prefix(while: { !$0.isNewline }).prefix(256))
            .trimmingCharacters(in: .whitespaces) : title
        guard let content, content.additionalItems?.isEmpty == false || content.hasImages else {
            body = text
            composite = false
            return
        }

        var parts = [String]()
        var remaining = Self.budget
        func add(_ string: String?, _ representations: [String: Data], fallback: String? = nil) {
            if !parts.isEmpty { remaining -= 1 }
            guard remaining > 0 else { return }
            let snippet: String
            if let string { snippet = Self.prefix(string, limit: remaining) }
            else if let bytes = representations["public.utf8-plain-text"] {
                let decoded = bytes.count <= remaining
                    ? String(data: bytes, encoding: .utf8) : Self.decode(bytes.prefix(remaining))
                snippet = decoded ?? fallback ?? ""
            } else { return }
            if !snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parts.append(snippet)
                remaining -= snippet.utf8.count
            }
        }
        let primary: String? = [.text, .link, .code].contains(content.kind) ? text : nil
        add(content.representations["public.utf8-plain-text"] == nil ? primary : nil, content.representations, fallback: primary)
        for part in (content.additionalItems ?? []).prefix(128) {
            guard remaining > 1 else { break }
            add(part.text, part.representations)
        }
        composite = content.additionalItems?.isEmpty == false || content.rtfd != nil || !parts.isEmpty
        body = composite ? parts.joined(separator: "\n") : text
    }

    private static func prefix(_ value: String, limit: Int) -> String {
        if value.utf8.count <= limit { return value }
        return decode(value.utf8.prefix(limit)) ?? ""
    }

    private static func decode<Bytes: Collection>(_ bytes: Bytes) -> String? where Bytes.Element == UInt8 {
        // A byte boundary can fall in the middle of a Unicode scalar.
        var data = Array(bytes)
        for _ in 0..<4 {
            if let value = String(bytes: data, encoding: .utf8) { return value }
            if data.isEmpty { break }
            data.removeLast()
        }
        return nil
    }
}

/// Scoped to the visible card, so a deleted clip has no entry in a global cache.
@MainActor final class CardPreviewCache: ObservableObject {
    private struct Key: Equatable {
        let id: UUID
        let content: Stamp?
        let title: Stamp?
        let fingerprint: String?
    }
    private var last: (Key, CardTextPreview)?

    func preview(_ clip: Clip) -> CardTextPreview {
        let key = Key(id: clip.id, content: clip.content?.stamp, title: clip.title?.stamp,
                      fingerprint: clip.content?.value.fingerprint)
        if let last, last.0 == key { return last.1 }
        let value = CardTextPreview(clip)
        last = (key, value)
        return value
    }
}
