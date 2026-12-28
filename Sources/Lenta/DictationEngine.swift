#if LENTA_DICTATION
import CTinyASR
import Foundation

/// TinyASR models are immutable after configuration and can serve concurrent
/// decoders. Each file or streaming session has its own mutable state.
final class DictationEngine: @unchecked Sendable {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    private let models: OpaquePointer
    private let language: String

    init(model: URL, vad: URL, language: String) throws {
        guard language != "uk", tinyasr_version() == 10, model.isFileURL, vad.isFileURL else {
            throw Failure("Проверьте версию TinyASR и пути к локальным моделям.")
        }
        var error = [CChar](repeating: 0, count: 512)
        guard let loaded = tinyasr_load_file(model.path, vad.path, &error, error.count) else {
            throw Failure(String(cString: error))
        }
        let supported = (0..<tinyasr_lang_count(loaded)).compactMap { index in
            tinyasr_lang(loaded, index).map { String(cString: $0) }
        }
        guard supported.contains(language) else {
            tinyasr_free(loaded)
            throw Failure("Модель не поддерживает выбранный язык.")
        }
        models = loaded
        self.language = language
        var cores: UInt32 = 1
        var size = MemoryLayout.size(ofValue: cores)
        if sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0) == 0 {
            // Bound parallelism for short, frequent preview passes. The models
            // share this pool with final recognition for their entire lifetime.
            tinyasr_set_threads(loaded, min(2, max(1, cores)))
        }
    }

    deinit { tinyasr_free(models) }

    func makeStream() throws -> DictationStream {
        try Task.checkCancellation()
        var error = [CChar](repeating: 0, count: 512)
        // Greedy, low-CPU preview only. Never finish this session or use it for insertion.
        guard let session = tinyasr_session_new(models, language, nil, 1, 1, &error, error.count) else {
            throw Failure(String(cString: error))
        }
        return DictationStream(engine: self, session: session)
    }

    /// Normalized mono PCM at 16 kHz. A fresh decoder keeps recordings independent.
    func transcribe(_ pcm: [Float]) throws -> String {
        try Task.checkCancellation()
        guard !pcm.isEmpty else { return "" }
        guard pcm.allSatisfy({ $0.isFinite }) else { throw Failure("Повреждены данные аудио.") }
        var error = [CChar](repeating: 0, count: 512)
        guard let file = tinyasr_file_new(models, language, 4, &error, error.count) else {
            throw Failure(String(cString: error))
        }
        defer { tinyasr_file_free(file) }

        let decoder = JSONDecoder()
        var text = ""
        func drain() throws {
            while true {
                try Task.checkCancellation()
                guard let json = tinyasr_file_next(file) else { break }
                try Task.checkCancellation()
                let data = Data(bytes: json, count: strlen(json))
                for word in try decoder.decode([DictationWord].self, from: data) { word.append(to: &text) }
            }
        }

        try pcm.withUnsafeBufferPointer { buffer in
            guard let start = buffer.baseAddress else { return }
            try Self.forEachChunk(count: buffer.count) { offset, length in
                tinyasr_file_push(file, start + offset, length)
                try drain()
            }
        }
        try Task.checkCancellation()
        tinyasr_file_finish(file)
        try drain()
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

#else
import Foundation

// Source-only development builds can run clipboard tests without a Rust toolchain.
final class DictationEngine {
    init(model: URL, vad: URL, language: String) throws { throw CocoaError(.featureUnsupported) }
    func makeStream() throws -> DictationStream { throw CocoaError(.featureUnsupported) }
    func transcribe(_ pcm: [Float]) throws -> String { throw CocoaError(.featureUnsupported) }
}
#endif

extension DictationEngine {
    static func forEachChunk(count: Int, push: (Int, Int) throws -> Void) throws {
        let chunk = 16_000 * 5
        for offset in stride(from: 0, to: count, by: chunk) {
            try Task.checkCancellation()
            try push(offset, min(chunk, count - offset))
        }
    }
}
