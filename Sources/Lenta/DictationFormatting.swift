import Foundation

/// Keep two command words and one word of lookahead across native commits.
/// Rendering a speculative tail copies this state, so corrections can undo a
/// command without reinterpreting the entire recording on every update.
struct DictationFormatting {
    static func isStandaloneBreak(_ text: String) -> Bool {
        text == "\n" || text == "\n\n"
    }

    private static let russian = [
        "новая строка": "\n", "новый абзац": "\n\n",
        "точка": ".", "запятая": ",", "двоеточие": ":", "многоточие": "…",
        "восклицательный знак": "!", "вопросительный знак": "?"
    ]
    private static let english = [
        "new line": "\n", "new paragraph": "\n\n",
        "period": ".", "full stop": ".", "comma": ",", "colon": ":", "semicolon": ";",
        "question mark": "?", "exclamation mark": "!", "exclamation point": "!"
    ]
    private static let literalBefore: Set<String> = [
        "эта", "та", "вот", "нужна", "нужен", "нужно", "где", "стоит", "ставится",
        "слово", "слова", "знак", "символ", "команда", "моя", "наша", "его", "её", "есть",
        "или", "появилась", "появился",
        "a", "an", "the", "my", "your", "each", "every", "word", "symbol", "called",
        "same", "during"
    ]
    // “Это точка” introduces a noun, but “проверь это” can end a clause.
    private static let commandPredecessors: [String: Set<String>] = [
        "это": ["проверь", "проверьте", "сделай", "сделайте", "запиши", "запомни", "прочитай",
                "отправь", "отправьте", "оставь", "оставьте", "сохрани", "сохраните"],
        "здесь": ["я", "мы", "они", "ты", "вы", "он", "она", "буду", "остановись"],
        "this": ["check", "try", "do", "read", "save", "send", "leave"],
        "that": ["check", "try", "do", "read", "save", "send", "leave"]
    ]
    private static let hereImperatives: Set<String> = [
        "жди", "ждите", "подожди", "подождите", "встреть", "встретьте", "оставь", "оставьте"
    ]
    private static let periodModifiers: Set<String> = [
        "time", "trial", "grace", "long", "short", "first", "second", "last"
    ]
    private static let literalAfter: Set<String> = [
        "зрения", "доступа", "опоры", "отсчёта", "отсчета", "кипения", "назначения", "входа",
        "выхода", "продаж", "сборки", "невозврата", "пересечения", "таблицы", "текста", "кода", "начинается",
        "ставится", "нужна", "обозначает", "of", "in", "for", "is", "was", "between", "before"
    ]
    private static let punctuation = CharacterSet(charactersIn: ".,!?;:…")
    private let commands: [String: String]
    private var pending: [(word: DictationWord, key: String)] = []
    private var output = ""
    private var previous = ""
    private var previousIsImperativeObject = false
    private var literalContext = false
    private var capitalizeNext = false
    private var followsSpokenTerminator = false

    init(language: String) {
        commands = Self.commands(for: language)
    }

    private static func commands(for language: String) -> [String: String] {
        language == "ru" ? russian : language == "en" ? english : [:]
    }

    private static func key(_ text: String) -> String {
        text.trimmingCharacters(in: punctuation).lowercased()
    }

    // An automatic punctuation mark can be followed by the name of the
    // same mark, or by an unfinished line command. Only guard a short
    // suffix of the current sentence. Never cross an actual line break.
    static func commandBoundary(_ text: String, language: String) -> String? {
        let commands = commands(for: language)
        guard !commands.isEmpty else { return nil }
        let window = text.suffix(96)
        var prefix = window
        for _ in 0..<4 {
            guard let gap = prefix.lastIndex(where: \.isWhitespace), !prefix[gap].isNewline else { break }
            prefix = prefix[..<gap]
            guard let mark = prefix.last, ".,!?…".contains(mark) else { continue }
            let tail = text[gap...].split { !$0.isLetter && !$0.isNumber }.map { $0.lowercased() }
            guard let head = tail.first, head.count >= 2, tail.count <= 3 else { continue }
            for (name, symbol) in commands {
                let parts = name.split(separator: " ")
                guard parts.count == 2 else { continue }
                if symbol == String(mark), head.hasPrefix(parts[0].prefix(max(4, parts[0].count / 2))),
                   tail.count == 1 || (tail.count == 2 && parts[1].hasPrefix(tail[1])) {
                    return String(text[..<gap])
                }
                guard symbol.hasPrefix("\n"), parts[0].hasPrefix(head) else { continue }
                if tail.count == 1 || parts[1].hasPrefix(tail[tail.count - 1])
                    || (tail.count == 2 && parts[0] == head && parts[1].first == tail[1].first) {
                    return String(text[..<gap])
                }
            }
        }
        return nil
    }

    /// Delay just the unfinished two-word command in the live draft. The
    /// final transcript always uses rendered, including any literal words.
    static func previewPrefix(_ text: String, language: String) -> String {
        let commands = commands(for: language)
        guard !commands.isEmpty else { return text }
        var prefix = text[...]
        func popWord() -> String {
            while prefix.last?.isWhitespace == true { prefix.removeLast() }
            let start = prefix.lastIndex(where: \.isWhitespace).map { prefix.index(after: $0) } ?? prefix.startIndex
            let word = String(prefix[start...])
            prefix = prefix[..<start]
            return key(word)
        }
        let last = popWord()
        guard !last.isEmpty else { return text }
        let start = last + " "
        if !commands.keys.contains(where: { $0.hasPrefix(start) }) {
            let partial = popWord() + " " + last
            guard commands[partial] == nil, commands.keys.contains(where: { $0.hasPrefix(partial) }) else {
                return text
            }
        }
        while prefix.last?.isWhitespace == true { prefix.removeLast() }
        return String(prefix)
    }

    mutating func append(_ word: DictationWord) {
        guard !word.text.isEmpty else { return }
        guard !commands.isEmpty else { word.append(to: &output); return }
        let key = Self.key(word.text)
        // A separate punctuation token belongs to the preceding word. It
        // must not use up the lookahead or split a two-word command.
        if key.isEmpty, let last = pending.last?.word {
            pending[pending.count - 1].word = DictationWord(text: last.text + word.text, join: last.join)
            return
        }
        pending.append((word, key))
        if pending.count >= 3 { consume() }
    }

    var rendered: String {
        var copy = self
        while !copy.pending.isEmpty { copy.consume() }
        return copy.output
    }

    private mutating func consume() {
        let first = pending[0].key
        let pair = first + " " + (pending.count > 1 ? pending[1].key : "")
        let count = commands[pair] == nil ? 1 : 2
        let next = pending.count > count ? pending[count].key : ""
        // Do not turn the subject of a sentence or a common noun phrase into
        // punctuation. TinyASR can attach automatic punctuation to either word.
        if let command = commands[count == 2 ? pair : first],
           pending[0].word.join != true, (count == 1 || pending[1].word.join != true),
           (pending.count == count || pending[count].word.join != true),
           (!output.isEmpty || next.isEmpty),
           !(first == "period" && Self.periodModifiers.contains(previous)),
           !(first == "точка" && next == "с" && pending.count > 2 && pending[2].key == "запятой"),
           !literalContext,
           (!Self.literalAfter.contains(next) || (followsSpokenTerminator && command.hasPrefix("\n"))) {
            if command.hasPrefix("\n") {
                if output.last == "," { output.removeLast() }
            } else {
                while let last = output.last, ".,!?;:…".contains(last) {
                    output.removeLast()
                }
            }
            output += command
            // An explicit end-of-sentence command disambiguates a following
            // break even when its next sentence starts with e.g. “in” or
            // “текста”. Automatic punctuation alone is not that evidence.
            followsSpokenTerminator = [".", "!", "?", "…"].contains(command)
            capitalizeNext = [".", "!", "?", "\n", "\n\n"].contains(command)
            previous = ""
            previousIsImperativeObject = false
            literalContext = false
            pending.removeFirst(count)
        } else {
            var word = pending.removeFirst().word
            // “Где вопросительный знак” names it. “Ты где” ends a question.
            let endsQuestion = first == "где" && (previous == "ты" || previous == "вы")
            // “Жди меня здесь” can end a request. “У меня здесь” introduces a noun.
            let endsRequest = first == "здесь" && previousIsImperativeObject
            let followsPunctuation = output.last.map { ".,!?;:…".contains($0) } == true
            literalContext = (Self.literalBefore.contains(first) && !endsQuestion) ||
                (Self.commandPredecessors[first].map { predecessors in
                    followsPunctuation || (!endsRequest && !predecessors.contains(previous))
                } ?? false)
            previousIsImperativeObject = (first == "меня" || first == "нас") &&
                Self.hereImperatives.contains(previous) && !followsPunctuation
            if capitalizeNext, let initial = word.text.first, initial.isLowercase,
               !word.text.dropFirst().contains(where: { $0.isUppercase }) {
                word = DictationWord(text: initial.uppercased() + String(word.text.dropFirst()), join: word.join)
            }
            word.append(to: &output)
            capitalizeNext = false
            followsSpokenTerminator = false
            previous = first
        }
    }
}
