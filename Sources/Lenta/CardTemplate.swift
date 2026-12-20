import AppKit
import LentaCore

/// Match only tokens in the original card, never those in a supplied value.
enum CardTemplate {
    static let maximumFields = 8
    private static let token = try! NSRegularExpression(
        pattern: #"\{\{([\p{L}_][\p{L}\p{M}\p{N}_ -]{0,39})\}\}"#
    )
    private static let builtins: Set<String> = ["date", "time", "clipboard"]

    static func hasToken(_ text: String) -> Bool {
        guard text.contains("{{") else { return false }
        return token.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// The ninth distinct field signals overflow. No fields are silently dropped.
    static func fields(in text: String) -> [String] {
        var names = [String]()
        var known = builtins
        let source = text as NSString
        token.enumerateMatches(in: text, range: NSRange(location: 0, length: source.length)) { match, _, stop in
            guard let match else { return }
            let name = source.substring(with: match.range(at: 1))
            if known.insert(name).inserted { names.append(name) }
            if names.count > maximumFields { stop.pointee = true }
        }
        return names
    }

    static func render(_ text: String, date: String, time: String, clipboard: String?,
                       values: [String: String], limit: Int) -> String? {
        let source = text as NSString
        var output = ""
        var start = 0
        var remaining = limit
        func append(_ value: String) -> Bool {
            let count = value.utf8.count
            guard count <= remaining else { return false }
            remaining -= count
            output.append(value)
            return true
        }
        var valid = true
        token.enumerateMatches(in: text, range: NSRange(location: 0, length: source.length)) { match, _, stop in
            guard let match else { return }
            let name = source.substring(with: match.range(at: 1))
            let value: String?
            switch name {
            case "date": value = date
            case "time": value = time
            case "clipboard": value = clipboard
            default: value = values[name] ?? source.substring(with: match.range)
            }
            guard let value, append(source.substring(with: NSRange(location: start, length: match.range.location - start))),
                  append(value) else {
                valid = false
                stop.pointee = true
                return
            }
            start = NSMaxRange(match.range)
        }
        guard valid, append(source.substring(from: start)) else { return nil }
        return output
    }

    @MainActor static func prompt(_ names: [String]) -> [String: String]? {
        guard !names.isEmpty else { return [:] }
        let alert = NSAlert()
        alert.messageText = L10n.tr("Вставить как шаблон…")
        let labels = names.map { NSTextField(labelWithString: $0) }
        let stacked = labels.contains { $0.fittingSize.width > 120 }
        let row: CGFloat = stacked ? 56 : 32
        let form = NSView(frame: NSRect(x: 0, y: 0, width: 364, height: CGFloat(names.count) * row))
        let fields = names.enumerated().map { index, name in
            let y = CGFloat(names.count - index - 1) * row
            let label = labels[index]
            label.frame = NSRect(x: 0, y: y + (stacked ? 26 : 4), width: stacked ? 364 : 120, height: 18)
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = name
            let input = NSTextField(frame: NSRect(x: stacked ? 0 : 128, y: y, width: stacked ? 364 : 236, height: 24))
            input.setAccessibilityLabel(name)
            input.cell?.isScrollable = true
            form.addSubview(label)
            form.addSubview(input)
            return input
        }
        alert.accessoryView = form
        alert.window.initialFirstResponder = fields.first
        alert.addButton(withTitle: L10n.tr("Вставить"))
        alert.addButton(withTitle: L10n.tr("Отмена"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return Dictionary(uniqueKeysWithValues: zip(names, fields.map(\.stringValue)))
    }
}
