import Foundation
#if LENTA_DICTATION
import CTinyASR
#endif

struct DictationWord: Decodable {
    let text: String
    let join: Bool?

    func append(to result: inout String) {
        guard let first = text.first else { return }
        if let last = result.last, !last.isWhitespace, !first.isWhitespace, join != true,
           !".,!?;:…)]}»".contains(first), !"([{«".contains(last) { result.append(" ") }
        result.append(text)
    }
}

/// A commit freezes a prefix. A partial replaces everything after that prefix,
/// including a previously shown tail that TinyASR has now corrected or removed.
struct DictationStreamText {
    private struct Event: Decodable {
        let type: String
        let words: [DictationWord]?
        let open: [DictationWord]?
        let tail: [DictationWord]?
    }

    private let language: String
    private var committed: DictationFormatting

    init(language: String = "") {
        self.language = language
        committed = DictationFormatting(language: language)
    }

    private var shown = ""

    mutating func update(_ data: Data) throws -> String? {
        var next: DictationFormatting?
        for event in try JSONDecoder().decode([Event].self, from: data) {
            switch event.type {
            case "commit", "replace":
                if event.type == "replace" { committed = DictationFormatting(language: language) }
                for word in event.words ?? [] { committed.append(word) }
                next = committed
            case "partial":
                next = committed
                for word in event.open ?? [] { next?.append(word) }
                for word in event.tail ?? [] { next?.append(word) }
            default:
                continue
            }
        }
        // Canonically equivalent strings can have different AX offsets.
        guard let next = next?.rendered, !next.utf16.elementsEqual(shown.utf16) else { return nil }
        shown = next
        return next
    }
}

/// One actor per recording. A pending preview cannot block the independent file
/// decoder when the user stops, and the session borrows its model until freed.
actor DictationStream {
    #if LENTA_DICTATION
    private let engine: DictationEngine
    private let session: OpaquePointer
    private var resampler: DictationResampler?
    private var level = DictationInputLevel()
    private var text: DictationStreamText

    init(engine: DictationEngine, session: OpaquePointer, language: String) {
        self.text = DictationStreamText(language: language)
        self.engine = engine
        self.session = session
    }

    deinit { tinyasr_session_free(session) }

    func push(_ samples: [Float], rate: Double) throws -> String? {
        try Task.checkCancellation()
        guard !samples.isEmpty else { return nil }
        if resampler == nil { resampler = try DictationResampler(rate: rate) }
        guard var pcm = try resampler?.convert(samples, final: false), !pcm.isEmpty else { return nil }
        guard pcm.allSatisfy(\.isFinite) else { throw DictationRecorder.Failure.format }
        try Task.checkCancellation()
        level.process(&pcm)
        guard let json = tinyasr_session_push(session, pcm, pcm.count) else { return nil }
        try Task.checkCancellation()
        return try text.update(Data(bytes: json, count: strlen(json)))
    }
    #else
    func push(_ samples: [Float], rate: Double) throws -> String? { throw CocoaError(.featureUnsupported) }
    #endif
}
