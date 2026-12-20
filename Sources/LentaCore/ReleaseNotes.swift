import Foundation

/// The update UI has two note languages, independent of the system's preferred
/// languages: Russian for Russian UI, English for every other supported UI.
public enum ReleaseNotes {
    public static func localized(_ text: String, language: L10n.Language) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
        if let firstLine = lines.first, firstLine.unicodeScalars.first == "\u{FEFF}" {
            lines[0] = String(firstLine.unicodeScalars.dropFirst())
        }
        var headings: [(Int, L10n.Language)] = []
        var openFence: (marker: Character, length: Int, listIndent: Int)?
        var inHTMLComment = false
        for (index, line) in lines.enumerated() {
            if let fence = openFence {
                let listPadding = line.prefix(fence.listIndent)
                if listPadding.count == fence.listIndent, listPadding.allSatisfy({ $0 == " " }) {
                    if let run = fenceRun(in: line.dropFirst(fence.listIndent)),
                       run.marker == fence.marker, run.length >= fence.length,
                       run.tail.allSatisfy({ $0 == " " || $0 == "\t" }) {
                        openFence = nil
                    }
                    continue
                }
                // A blank line can remain in the item. Other outdented
                // lines end the item and must be considered as notes again.
                if line.allSatisfy({ $0 == " " || $0 == "\t" }) { continue }
                openFence = nil
            }
            // Inside a fence, a comment marker is literal. Inside a comment,
            // neither headings nor fences affect the surrounding section.
            let indent = line.prefix(3).prefix(while: { $0 == " " }).count
            if inHTMLComment || line.dropFirst(indent).hasPrefix("<!--") {
                inHTMLComment = !line.contains("-->")
                continue
            }
            let listIndent = listContentIndent(in: line)
            if let run = fenceRun(in: line.dropFirst(listIndent)),
               run.marker != "`" || !run.tail.contains("`") {
                openFence = (run.marker, run.length, listIndent)
                continue
            }
            if let code = headingLanguage(line) { headings.append((index, code)) }
        }
        guard !headings.isEmpty else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let wanted: L10n.Language = language == .ru ? .ru : .en
        guard let position = headings.firstIndex(where: { $0.1 == wanted }) else { return "" }
        let end = position + 1 < headings.count ? headings[position + 1].0 : lines.count
        return lines[headings[position].0..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Only strip a list marker when the fence begins the item's content;
    // a fence embedded in ordinary list text is not a block opener.
    private static func listContentIndent(in line: String) -> Int {
        let indent = line.prefix(4).prefix(while: { $0 == " " }).count
        guard indent < 4 else { return 0 }
        let content = line.dropFirst(indent)
        let markerLength: Int
        if let first = content.first, first == "-" || first == "+" || first == "*" {
            markerLength = 1
        } else {
            let digits = content.prefix(10).prefix(while: { $0.isASCII && $0.isNumber }).count
            guard (1...9).contains(digits), let delimiter = content.dropFirst(digits).first,
                  delimiter == "." || delimiter == ")" else { return 0 }
            markerLength = digits + 1
        }
        let rest = content.dropFirst(markerLength)
        let padding = rest.prefix(5).prefix(while: { $0 == " " }).count
        guard (1...4).contains(padding) else { return 0 }
        return indent + markerLength + padding
    }

    private static func fenceRun(in line: Substring) -> (marker: Character, length: Int, tail: Substring)? {
        let indent = line.prefix(4).prefix(while: { $0 == " " }).count
        guard indent < 4 else { return nil }
        let content = line.dropFirst(indent)
        guard let marker = content.first, marker == "`" || marker == "~" else { return nil }
        let run = content.prefix(while: { $0 == marker })
        let length = run.count
        guard length >= 3 else { return nil }
        return (marker, length, content[run.endIndex...])
    }

    private static func headingLanguage(_ line: String) -> L10n.Language? {
        let indent = line.prefix(4).prefix(while: { $0 == " " || $0 == "\t" })
        guard indent.count < 4, !indent.contains("\t") else { return nil }
        let content = line[indent.endIndex...]
        guard content.first != "\u{00A0}", content.first != "\u{202F}" else { return nil }
        var words = content.split(maxSplits: 7, whereSeparator: {
            $0 == " " || $0 == "\t" || $0 == "\u{00A0}" || $0 == "\u{202F}"
        })[...]
        if let opening = words.first, opening.count <= 6, opening.allSatisfy({ $0 == "#" }) {
            words.removeFirst()
            if let closing = words.last, closing.allSatisfy({ $0 == "#" }) { words.removeLast() }
        }
        let language: L10n.Language
        switch words.popFirst() {
        case "Lenta": language = .en
        case "Лента": language = .ru
        default: return nil
        }
        guard let version = words.popFirst(), ReleaseVersion(String(version)) != nil else { return nil }
        if words.isEmpty { return language }
        guard words.count == 3, words.popFirst() == "·",
              words.popFirst() == (language == .ru ? "сборка" : "build"),
              let number = words.first, number.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return language
    }
}
