import AVFoundation

/// Two independent readers share one fixed allocation. Preview may lag, but
/// the final decoder must either receive every sample or explicitly fail.
struct DictationAudioBuffer {
    private var storage: [Float]
    private var written = 0
    private var preview = 0
    private var decoded = 0
    private var finished = false
    private(set) var failed = false
    private(set) var stopped = false
    let rate: Double

    init(rate: Double) {
        self.rate = rate
        storage = Array(repeating: 0, count: Int(rate * 10))
    }

    mutating func append(_ samples: UnsafeBufferPointer<Float>) {
        guard !stopped, !failed, let source = samples.baseAddress else { return }
        let capacity = storage.count
        guard samples.count <= capacity - (written - decoded) else { failed = true; return }
        let start = written % capacity
        let first = min(samples.count, capacity - start)
        storage.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            (base + start).update(from: source, count: first)
            if first < samples.count { base.update(from: source + first, count: samples.count - first) }
        }
        written += samples.count
    }

    var ready: Bool { stopped || failed || written - decoded > Int(rate / 2) }

    mutating func stop(interrupted: Bool = false) {
        if interrupted { failed = true }
        stopped = true
    }
    mutating func fail() { failed = true }

    private func copy(from offset: Int, count: Int) -> [Float] {
        let start = offset % storage.count
        let first = min(count, storage.count - start)
        var samples = Array(storage[start..<(start + first)])
        if first < count { samples += storage.prefix(count - first) }
        return samples
    }

    enum PreviewError: Error { case overrun }

    mutating func takePreview() throws -> ([Float], Double)? {
        // Do not feed discontiguous data to an existing preview session.
        guard !stopped, !failed, preview < written else { return nil }
        // Once overwritten, this gap can never close. End only the preview
        // task instead of polling an unrecoverable reader until Stop.
        guard written - preview <= storage.count else { throw PreviewError.overrun }
        let count = min(written - preview, Int(rate / 2))
        defer { preview += count }
        return (copy(from: preview, count: count), rate)
    }

    struct Chunk {
        let samples: [Float]
        let rate: Double
        let final: Bool
    }

    mutating func takeFinal() -> Chunk? {
        // Keep a short tail so the final conversion always flushes its filter
        // with real input, even if Stop coincides with a read boundary.
        let block = Int(rate / 2)
        let available = written - decoded
        guard ready, !finished else { return nil }
        let count = min(block, available)
        defer { decoded += count }
        finished = (stopped || failed) && count == available
        return Chunk(samples: copy(from: decoded, count: count), rate: rate, final: finished)
    }
}

protocol DictationAudioSource: AnyObject, Sendable {
    var available: AsyncStream<Void> { get }
    func takeFinal() -> DictationAudioBuffer.Chunk?
    func fail()
}

/// AVAudioEngine lifecycle stays on the main thread. The tap and both readers
/// only touch the locked buffer. Audio never goes to disk.
final class DictationRecorder: DictationAudioSource, @unchecked Sendable {
    private let audio = AVAudioEngine()
    private let lock = NSLock()
    private var buffer: DictationAudioBuffer?
    private var installed = false
    private let signal = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    var available: AsyncStream<Void> { signal.stream }

    func start() throws {
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, (8000...192000).contains(format.sampleRate),
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else { throw Failure.format }
        lock.withLock { buffer = DictationAudioBuffer(rate: format.sampleRate) }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] pcm, _ in
            guard let self, let channel = pcm.floatChannelData?[0] else { return }
            let notify = self.lock.withLock {
                let ready = self.buffer?.ready == true
                self.buffer?.append(UnsafeBufferPointer(start: channel, count: Int(pcm.frameLength)))
                return !ready && self.buffer?.ready == true
            }
            if notify { self.signal.continuation.yield(()) }
        }
        installed = true
        do { try audio.start() } catch { stop(); throw error }
    }

    // The existing session watchdog checks this on the main actor. An engine
    // stopped by the system must not commit a partial sentence as final.
    @MainActor var failed: Bool {
        (installed && !audio.isRunning) || lock.withLock { buffer?.failed == true }
    }
    func fail() { lock.withLock { buffer?.fail() } }
    func takePreview() throws -> ([Float], Double)? { try lock.withLock { try buffer?.takePreview() } }
    func takeFinal() -> DictationAudioBuffer.Chunk? {
        lock.withLock { buffer?.takeFinal() }
    }

    func stop() {
        let interrupted = installed && !audio.isRunning
        if installed {
            audio.stop()
            audio.inputNode.removeTap(onBus: 0)
            installed = false
        }
        lock.withLock { buffer?.stop(interrupted: interrupted) }
        signal.continuation.yield(())
        signal.continuation.finish()
    }

    enum Failure: Error { case format }
    static func convert(_ samples: [Float], rate: Double) throws -> [Float] {
        try Task.checkCancellation()
        guard !samples.isEmpty else { return [] }
        return try DictationResampler(rate: rate).convert(samples, final: true)
    }
}

/// Preview and final transcription each keep a separate filter across adjacent buffers.
struct DictationResampler {
    private let converter: AVAudioConverter?

    init(rate: Double) throws {
        if rate == 16_000 {
            converter = nil
            return
        }
        guard (8000...192000).contains(rate),
              let src = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let dst = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let converter = AVAudioConverter(from: src, to: dst) else { throw DictationRecorder.Failure.format }
        self.converter = converter
    }

    func convert(_ samples: [Float], final: Bool) throws -> [Float] {
        guard let converter, !samples.isEmpty else { return samples }
        let src = converter.inputFormat
        let dst = converter.outputFormat
        // Refill one bounded buffer even for a minute at 192 kHz.
        let capacity = min(samples.count, 16_384)
        guard let input = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: AVAudioFrameCount(capacity)),
              let output = AVAudioPCMBuffer(pcmFormat: dst, frameCapacity: AVAudioFrameCount(Double(samples.count) * 16000 / src.sampleRate) + 1024),
              let channel = input.floatChannelData?[0] else { throw DictationRecorder.Failure.format }
        var offset = 0
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { requested, flag in
            guard offset < samples.count, requested > 0, !Task.isCancelled else {
                flag.pointee = final ? .endOfStream : .noDataNow
                return nil
            }
            let count = min(capacity, Int(requested), samples.count - offset)
            input.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress! + offset, count: count) }
            offset += count
            flag.pointee = .haveData
            return input
        }
        try Task.checkCancellation()
        guard error == nil, status != .error, offset == samples.count,
              let result = output.floatChannelData?[0] else { throw DictationRecorder.Failure.format }
        return Array(UnsafeBufferPointer(start: result, count: Int(output.frameLength)))
    }
}

/// Keep normal speech unchanged. Lift quiet 100 ms blocks only, before
/// the speech detector. Work off the audio callback on 16 kHz PCM.
struct DictationInputLevel {
    private var hold = 0
    private var first = true

    mutating func process(_ pcm: inout [Float]) {
        guard !pcm.isEmpty else { return }
        if first {
            first = false
            // When speech starts on the very first frame, give the voice
            // detector 80 ms of silence without delaying microphone capture.
            if pcm.prefix(320).contains(where: { abs($0) > 0.02 }) {
                pcm.insert(contentsOf: repeatElement(0, count: 1280), at: 0)
            }
        }
        for start in stride(from: 0, to: pcm.count, by: 1600) {
            let end = min(start + 1600, pcm.count)
            var peak: Float = 0
            for i in start..<end { peak = max(peak, abs(pcm[i])) }
            // Leave consonants and short pauses inside normal speech alone.
            if peak >= 0.14 { hold = 4800 }
            if hold > 0 {
                if peak < 0.14 { hold = max(0, hold - (end - start)) }
                continue
            }
            guard peak >= 0.001 else { continue }
            let lift = min(16, 0.14 / peak) - 1
            // Fade to unity over 5 ms at each boundary to avoid clicks.
            for i in start..<end {
                let ramp = min(80, i - start, end - 1 - i)
                pcm[i] *= 1 + lift * Float(ramp) / 80
            }
        }
    }
}
