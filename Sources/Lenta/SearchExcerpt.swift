import SwiftUI
import LentaCore

/// Ephemeral presentation data. Never retain a Substring of the original payload.
struct SearchMatch: Sendable {
    enum Field: Sendable {
        case title, text, url, application, image

        var label: String {
            switch self {
            case .title: return L10n.tr("Название карточки")
            case .text: return L10n.tr("Текст")
            case .url: return "URL"
            case .application: return L10n.tr("Приложение")
            case .image: return L10n.tr("Изображение")
            }
        }

        var symbol: String {
            switch self {
            case .title: return "textformat"
            case .text: return "text.alignleft"
            case .url: return "link"
            case .application: return "app"
            case .image: return "text.viewfinder"
            }
        }
    }

    let field: Field
    let before, hit, after: String

    static func find(_ clip: Clip, query: String, recognized: LocalTextIndex.Entry? = nil) -> Self? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, let content = clip.content?.value else { return nil }

        func match(_ value: String?, _ field: Field) -> Self? {
            guard !Task.isCancelled, let value, let range = value.localizedStandardRange(of: term) else { return nil }
            let left = value[..<range.lowerBound].suffix(10)
            let right = value[range.upperBound...].prefix(64)
            var lower = left.startIndex
            var upper = right.endIndex
            var link = field == .url

            // Inspect complete tokens at both edges. A delimiter or the @ after
            // a password may be far outside the excerpt. Trim the same context
            // for the visible text and VoiceOver, before copying any strings.
            let start = value[..<lower].lastIndex(where: { $0.isWhitespace }) ?? value.startIndex
            let end = value[upper...].firstIndex(where: { $0.isWhitespace }) ?? value.endIndex
            for token in value[start..<end].split(whereSeparator: { $0.isWhitespace }) {
                guard !Task.isCancelled else { return nil }
                let delimiter = token.firstIndex { $0 == "?" || $0 == "#" }
                let credentials = token[..<(delimiter ?? token.endIndex)].lastIndex(of: "@")
                let address = token.contains("://") || token.hasPrefix("www.") ||
                    (delimiter != nil && token.contains("."))
                if token.endIndex <= range.lowerBound {
                    if delimiter != nil || credentials != nil { lower = max(lower, token.endIndex) }
                } else if token.startIndex >= range.upperBound {
                    if delimiter != nil || credentials != nil { upper = min(upper, token.startIndex) }
                } else {
                    link = link || address
                    if let delimiter {
                        if delimiter < range.upperBound {
                            lower = range.lowerBound
                            upper = range.upperBound
                        } else {
                            upper = min(upper, delimiter)
                        }
                    }
                    if let credentials {
                        if credentials >= range.lowerBound {
                            lower = range.lowerBound
                            upper = range.upperBound
                        } else {
                            lower = max(lower, value.index(after: credentials))
                        }
                    }
                }
            }
            func compact(_ part: Substring) -> String {
                String(part.unicodeScalars.prefix(160)).map { $0.isWhitespace ? " " : String($0) }.joined()
            }
            let prefix = value[lower..<range.lowerBound]
            let middle = value[range].prefix(48)
            let suffix = value[range.upperBound..<upper]
            return Self(field: link && field == .text ? .url : field,
                        before: (prefix.startIndex == value.startIndex ? "" : "…") + compact(prefix),
                        hit: compact(middle),
                        after: middle.endIndex < range.upperBound ? "…" :
                            compact(suffix) + (suffix.endIndex == value.endIndex ? "" : "…"))
        }

        func plain(_ representations: [String: Data], excluding text: String?, field: Field) -> Self? {
            guard !Task.isCancelled, let data = representations["public.utf8-plain-text"],
                  text?.utf8.elementsEqual(data) != true else { return nil }
            return match(String(data: data, encoding: .utf8), field)
        }

        if let title = match(clip.title?.value, .title) { return title }
        let field: Field = content.kind == .link ? .url : .text
        if let body = match(content.text, field) ?? plain(content.representations, excluding: content.text, field: field) {
            return body
        }
        if field == .url, let data = content.representations["public.url"], data.count <= OperationCodec.maximumTextBytes,
           let url = match(String(data: data, encoding: .utf8), .url) { return url }
        for item in content.additionalItems ?? [] {
            if let body = match(item.text, .text) ?? plain(item.representations, excluding: item.text, field: .text) {
                return body
            }
        }
        if let app = match(content.source, .application) { return app }
        guard recognized?.fingerprint == content.fingerprint else { return nil }
        return match(recognized?.text, .image)
    }
}

struct SearchExcerpt: View {
    let clip: Clip
    let query: String
    let recognized: LocalTextIndex.Entry?
    var showsFieldIcon = true
    @Environment(\.colorSchemeContrast) private var contrast

    private struct Key: Equatable {
        let id: UUID
        let content, title: Stamp?
        let query, fingerprint: String
        let recognized: String?
    }
    @State private var result: (Key, SearchMatch)?

    var body: some View {
        let key = Key(id: clip.id, content: clip.content?.stamp, title: clip.title?.stamp,
                      query: query, fingerprint: clip.content?.value.fingerprint ?? "",
                      recognized: recognized?.fingerprint)
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let (submitted, match) = result, submitted == key {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if showsFieldIcon {
                        Image(systemName: match.field.symbol).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(highlight(match))
                }
                .help(match.field.label)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: match.field.label + " · " + match.before + match.hit + match.after))
            } else {
                Text(verbatim: "…")
            }
        }
        .privacySensitive()
        .task(id: key) { [clip, query, recognized] in
            let worker = Task.detached(priority: .userInitiated) {
                SearchMatch.find(clip, query: query, recognized: recognized)
            }
            let match = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled else { return }
            result = match.map { (key, $0) }
        }
    }

    private func highlight(_ match: SearchMatch) -> AttributedString {
        var hit = AttributedString(match.hit)
        hit.foregroundColor = Color.black
        hit.backgroundColor = Color(red: 1.0, green: 0.88, blue: 0.52)
        if contrast == .increased { hit.underlineStyle = .single }
        return AttributedString(match.before) + hit + AttributedString(match.after)
    }
}
