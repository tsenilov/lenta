import AppKit

/// Heuristics are limited to the preview. Never change a card's kind or searchable text.
enum PreviewSyntax {
    enum Language: String, CaseIterable {
        case json = "JSON", python = "Python", shell = "Shell", sql = "SQL"
        case typescript = "TypeScript", swift = "Swift", javascript = "JavaScript"

        private var markers: String {
            switch self {
            case .json: return #"^\s*(?:\{\s*"[^"\n]+"\s*:|\[\s*(?:\{|"|true\b|false\b|null\b|\d))"#
            case .python: return #"(?m)^[ \t]*(?:(?:async )?def\s+\w+\s*\(|from\s+\S+\s+import\b|import\s+[a-z]\w*|class\s+\w+[(:]|print\(|if __name__|#!.*python)"#
            case .shell: return #"(?m)^[ \t]*(?:#!.*(?:ba|z|da)?sh\b|(?:export|echo|printf|source)\s+["'$]|\w+=\$\()"#
            case .sql: return #"(?im)^[ \t]*(?:select\s+(?:\*|[^\n;]{1,256}\bfrom\b|\d+;)|insert\s+into\b|update\s+\S+\s+set\b|delete\s+from\b|create\s+table\b|with\s+\w+\s+as\s*\()"#
            case .typescript: return #"(?m)^[ \t]*(?:export\s+)?(?:interface\s+\w+\s*\{|type\s+\w+\s*=|(?:const|let)\s+\w+\s*:\s*(?:string|number|boolean)\b)"#
            case .swift: return #"(?m)^[ \t]*(?:(?:public |private |static |final ){0,4}(?:func|struct|enum|protocol|extension)\s+\w+|import\s+[A-Z]\w*|(?:let|var)\s+\w+\s*(?::\s*[A-Z]|=[^;\n]*$)|@(?:State|MainActor)\b)"#
            case .javascript: return #"(?m)^[ \t]*(?:(?:export |async ){0,2}(?:function\s+\w+\s*\(|(?:const|let|var)\s+\w+\s*=)|(?:console\.log|require)\(|import\s+.*\bfrom\s+['"])"#
            }
        }

        private var keywords: String {
            switch self {
            case .json: return "true false null"
            case .python: return "import from as def class return if elif else for in while break continue pass with try except finally raise lambda yield async await True False None and or not is print"
            case .shell: return "if then else elif fi for do done in case esac while export local function echo printf exit return source set"
            case .sql: return "select from where join on inner left right outer as and or not null group by order limit asc desc having insert into values update set delete create table with distinct count sum case when then else end"
            case .swift: return "import func let var class struct enum case protocol extension public private static final self init if guard else switch return for in while break try catch throw throws async await true false nil some any actor"
            case .javascript, .typescript: return "const let var function class this new if else return for in of while break import export default from async await try catch throw true false null undefined interface type extends string number boolean"
            }
        }

        var detector: NSRegularExpression { try! NSRegularExpression(pattern: markers) }
        var tokenizer: NSRegularExpression {
            let comments: String
            switch self {
            case .json: comments = "(?!)"
            case .python, .shell: comments = "#[^\\n]*"
            case .sql: comments = #"--[^\n]*|/\*[\s\S]*?(?:\*/|\z)"#
            default: comments = #"//[^\n]*|/\*[\s\S]*?(?:\*/|\z)"#
            }
            let strings = #""(?:\\.|[^"\\\n])*+"|'(?:\\.|[^'\\\n])*+'"|\x60(?:\\.|[^\x60\\\n])*+\x60"#
            let words = keywords.split(separator: " ").joined(separator: "|")
            let pattern = "(\(comments))|(\(strings))|(\\b(?:\(words))\\b)|\\b[0-9]+(?:\\.[0-9]+)?\\b"
            return try! NSRegularExpression(pattern: pattern, options: self == .sql ? [.caseInsensitive] : [])
        }
    }

    struct Token: Sendable {
        enum Kind: Sendable { case comment, string, keyword, number }
        let range: NSRange
        let kind: Kind
    }

    static let maxLength = 128 * 1024
    private static let detectors = Language.allCases.map { ($0, $0.detector) }
    private static let tokenizers = Dictionary(uniqueKeysWithValues: Language.allCases.map { ($0, $0.tokenizer) })

    static func detect(_ text: String) -> Language? {
        guard text.utf16.count <= maxLength else { return nil }
        let sample = String(decoding: text.utf16.prefix(4096), as: UTF16.self)
        let range = NSRange(location: 0, length: sample.utf16.count)
        // Prefer a declaration near the beginning over e.g. print() inside a Swift function.
        var first = NSNotFound
        var detected: Language?
        for (language, detector) in detectors {
            let location = detector.rangeOfFirstMatch(in: sample, range: range).location
            if location < first {
                detected = language
                first = location
                if first == 0 { break }
            }
        }
        return detected
    }

    static func tokens(in text: String, language: Language) -> [Token] {
        let length = text.utf16.count
        guard length <= maxLength else { return [] }
        var result: [Token] = []
        tokenizers[language]?.enumerateMatches(in: text, range: NSRange(location: 0, length: length)) { match, _, stop in
            guard let match, result.count < 4096, !Task.isCancelled else { stop.pointee = true; return }
            let kind: Token.Kind
            if match.range(at: 1).location != NSNotFound { kind = .comment }
            else if match.range(at: 2).location != NSNotFound { kind = .string }
            else if match.range(at: 3).location != NSNotFound { kind = .keyword }
            else { kind = .number }
            result.append(Token(range: match.range, kind: kind))
        }
        return result
    }
}

extension PreviewSyntax.Token.Kind {
    var color: NSColor {
        switch self {
        case .comment: return .secondaryLabelColor
        case .string: return .systemRed
        case .keyword: return .systemPurple
        case .number: return .systemBlue
        }
    }
}
