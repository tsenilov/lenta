import AVFoundation

/// Keep only the first channel, bounded by the recording limit. Never write microphone audio to disk.
final class DictationRecorder {
    private let audio = AVAudioEngine()
    private let lock = NSLock()
    private var samples = [Float]()
    private var rate = 0.0
    private var installed = false
    private var previewOffset = 0

    func start() throws {
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, (8000...192000).contains(format.sampleRate),
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else { throw Failure.format }
        rate = format.sampleRate
        let limit = Int(rate * 60)
        samples.reserveCapacity(limit)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self, let channel = buffer.floatChannelData?[0] else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            let length = min(Int(buffer.frameLength), limit - self.samples.count)
            if length > 0 { self.samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: length)) }
        }
        installed = true
        do { try audio.start() } catch { _ = stop(); throw error }
    }

    /// Copy only fresh audio. Retaining a slice of the recording here would force
    /// the audio tap to copy the entire buffer on its next append.
    func takePreview() -> ([Float], Double)? {
        lock.lock()
        defer { lock.unlock() }
        guard previewOffset < samples.count else { return nil }
        let end = min(samples.count, previewOffset + Int(rate / 2))
        defer { previewOffset = end }
        return (Array(samples[previewOffset..<end]), rate)
    }

    func stop() -> ([Float], Double) {
        if installed {
            audio.stop()
            audio.inputNode.removeTap(onBus: 0)
            installed = false
        }
        lock.lock()
        defer { samples = []; previewOffset = 0; lock.unlock() }
        return (samples, rate)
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
