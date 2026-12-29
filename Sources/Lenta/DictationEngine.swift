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
            // TinyASR requires the pool to be configured before opening any
            // session. Never reconfigure it under a running decoder.
            tinyasr_set_threads(loaded, Self.threadCount(performanceCores: cores,
                                                         lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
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
        return DictationStream(engine: self, session: session, language: language)
    }

    /// One sequential consumer per file. TinyASR retains only a sliding
    /// window when each push is drained before the next one.
    private final class FileDecoder {
        private let engine: DictationEngine
        private let file: OpaquePointer
        private let decoder = JSONDecoder()
        private var text: DictationFormatting
        var draft: String { text.rendered }

        init(_ engine: DictationEngine) throws {
            try Task.checkCancellation()
            var error = [CChar](repeating: 0, count: 512)
            guard let loaded = tinyasr_file_new(engine.models, engine.language, 4, &error, error.count) else {
                throw Failure(String(cString: error))
            }
            self.engine = engine
            file = loaded
            text = DictationFormatting(language: engine.language)
        }

        deinit { tinyasr_file_free(file) }

        private func drain() throws {
            while true {
                try Task.checkCancellation()
                guard let json = tinyasr_file_next(file) else { break }
                let data = Data(bytes: json, count: strlen(json))
                for word in try decoder.decode([DictationWord].self, from: data) { text.append(word) }
            }
        }

        func push(_ pcm: [Float]) throws {
            guard pcm.allSatisfy(\.isFinite) else { throw DictationRecorder.Failure.format }
            try pcm.withUnsafeBufferPointer { buffer in
                guard let start = buffer.baseAddress else { return }
                try DictationEngine.forEachChunk(count: buffer.count) { offset, length in
                    tinyasr_file_push(file, start + offset, length)
                    try drain()
                }
            }
        }

        func finish() throws -> String {
            try Task.checkCancellation()
            tinyasr_file_finish(file)
            try drain()
            return draft
        }
    }

    func transcribe(_ pcm: [Float]) throws -> String {
        let decoder = try FileDecoder(self)
        try decoder.push(pcm)
        return try decoder.finish()
    }

    /// The readiness signal holds no PCM. A slow consumer catches up by
    /// draining the ring independently of preview writes to the recipient.
    func recognize(_ audio: any DictationAudioSource) async throws -> String {
        var active: FileDecoder?
        do {
            let decoder = try FileDecoder(self)
            active = decoder
            var resampler: DictationResampler?
            var level = DictationInputLevel()
            for await _ in audio.available {
                while let chunk = audio.takeFinal() {
                    try Task.checkCancellation()
                    if resampler == nil { resampler = try DictationResampler(rate: chunk.rate) }
                    guard let resampler else { throw DictationRecorder.Failure.format }
                    var pcm = try resampler.convert(chunk.samples, final: chunk.final)
                    level.process(&pcm)
                    try decoder.push(pcm)
                    if chunk.final { return try decoder.finish() }
                }
            }
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            audio.fail()
            if let draft = active?.draft, !draft.isEmpty { return draft }
            throw error
        }
    }
}

#else
import Foundation

// Source-only development builds can run clipboard tests without a Rust toolchain.
final class DictationEngine {
    init(model: URL, vad: URL, language: String) throws { throw CocoaError(.featureUnsupported) }
    func makeStream() throws -> DictationStream { throw CocoaError(.featureUnsupported) }
    func transcribe(_ pcm: [Float]) throws -> String { throw CocoaError(.featureUnsupported) }
    func recognize(_ audio: any DictationAudioSource) async throws -> String { throw CocoaError(.featureUnsupported) }
}
#endif

extension DictationEngine {
    static func threadCount(performanceCores: UInt32, lowPower: Bool) -> UInt32 {
        lowPower ? 1 : min(2, max(1, performanceCores))
    }

    static func forEachChunk(count: Int, push: (Int, Int) throws -> Void) throws {
        let chunk = 16_000 * 5
        for offset in stride(from: 0, to: count, by: chunk) {
            try Task.checkCancellation()
            try push(offset, min(chunk, count - offset))
        }
    }
}
