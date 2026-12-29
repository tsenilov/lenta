import Foundation

/// Keep two command words and one word of lookahead across native commits.
/// Rendering a speculative tail copies this state, so corrections can undo a
/// command without reinterpreting the entire recording on every update.
struct DictationFormatting {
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
        "это", "эта", "та", "вот", "нужна", "нужен", "нужно", "здесь", "где", "стоит", "ставится",
        "слово", "слова", "знак", "символ", "команда", "моя", "наша", "его", "её", "есть",
        "a", "an", "the", "this", "that", "my", "your", "each", "every", "word", "symbol", "called",
        "same", "during"
    ]
    private static let periodModifiers: Set<String> = [
        "time", "trial", "grace", "long", "short", "first", "second", "last"
    ]
    private static let literalAfter: Set<String> = [
        "зрения", "доступа", "опоры", "отсчёта", "отсчета", "кипения", "назначения", "входа",
        "выхода", "продаж", "сборки", "невозврата", "таблицы", "текста", "кода", "начинается",
        "ставится", "нужна", "обозначает", "of", "in", "for", "is", "was", "between", "before"
    ]
    private static let punctuation = CharacterSet(charactersIn: ".,!?;:…")
    private let commands: [String: String]
    private var pending = [DictationWord]()
    private var output = ""
    private var previous = ""
    private var capitalizeNext = false

    init(language: String) {
        commands = language == "ru" ? Self.russian : language == "en" ? Self.english : [:]
    }

    mutating func append(_ word: DictationWord) {
        guard !word.text.isEmpty else { return }
        guard !commands.isEmpty else { word.append(to: &output); return }
        pending.append(word)
        if pending.count >= 3 { consume() }
    }

    var rendered: String {
        var copy = self
        while !copy.pending.isEmpty { copy.consume() }
        return copy.output
    }

    private func key(_ offset: Int) -> String {
        guard offset < pending.count else { return "" }
        return pending[offset].text.trimmingCharacters(in: Self.punctuation).lowercased()
    }

    private mutating func consume() {
        let first = key(0)
        let pair = first + " " + key(1)
        let count = commands[pair] == nil ? 1 : 2
        let next = key(count)
        // Do not turn the subject of a sentence or a common noun phrase into
        // punctuation. TinyASR can attach automatic punctuation to either word.
        if let command = commands[count == 2 ? pair : first],
           pending[0].join != true, (count == 1 || pending[1].join != true),
           (!output.isEmpty || next.isEmpty),
           !(first == "period" && Self.periodModifiers.contains(previous)),
           !Self.literalBefore.contains(previous), !Self.literalAfter.contains(next) {
            if command.hasPrefix("\n") {
                if output.last == "," { output.removeLast() }
            } else if let last = output.last, ".,!?;:…".contains(last) {
                output.removeLast()
            }
            output += command
            capitalizeNext = [".", "!", "?", "\n", "\n\n"].contains(command)
            previous = ""
            pending.removeFirst(count)
        } else {
            var word = pending.removeFirst()
            if capitalizeNext, let initial = word.text.first, initial.isLowercase,
               !word.text.dropFirst().contains(where: { $0.isUppercase }) {
                word = DictationWord(text: initial.uppercased() + String(word.text.dropFirst()), join: word.join)
            }
            word.append(to: &output)
            capitalizeNext = false
            previous = first
        }
    }
}
