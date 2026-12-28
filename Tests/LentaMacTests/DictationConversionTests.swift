import AVFoundation
import XCTest
@testable import Lenta

final class DictationConversionTests: XCTestCase {
    // Independent reference for the previous one-shot, end-of-stream conversion.
    private func reference(_ samples: [Float], rate: Int) throws -> [Float] {
        if rate == 16_000 { return samples }
        let src = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1))
        let dst = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let converter = try XCTUnwrap(AVAudioConverter(from: src, to: dst))
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: src, frameCapacity: AVAudioFrameCount(samples.count)))
        let frames = AVAudioFrameCount(samples.count * 16_000 / rate + 1_024)
        let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: dst, frameCapacity: frames))
        let channel = try XCTUnwrap(input.floatChannelData?[0])
        input.frameLength = input.frameCapacity
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        var sent = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, flag in
            if sent { flag.pointee = .endOfStream; return nil }
            sent = true
            flag.pointee = .haveData
            return input
        }
        XCTAssertNil(error)
        XCTAssertNotEqual(status, .error)
        let result = try XCTUnwrap(output.floatChannelData?[0])
        return Array(UnsafeBufferPointer(start: result, count: Int(output.frameLength)))
    }

    private func compare(_ samples: [Float], rate: Int) throws {
        let expected = try reference(samples, rate: rate)
        let actual = try DictationRecorder.convert(samples, rate: Double(rate))
        XCTAssertEqual(actual.count, expected.count)
        XCTAssertTrue(actual.withUnsafeBytes { bytes in
            expected.withUnsafeBytes { bytes.elementsEqual($0) }
        }, "Different PCM at \(rate) Hz for \(samples.count) frames")
    }

    func testFinalConversionMatchesOriginalAcrossBlockBoundaries() throws {
        for rate in [8_000, 16_000, 22_050, 44_100, 48_000, 96_000, 192_000] {
            for count in [1, 16_383, 16_384, 16_385, rate * 2 + 23] {
                let samples = (0..<count).map { Float(($0 * 37) % 509 - 254) / 256 }
                try compare(samples, rate: rate)
            }
        }
    }

    func testFinalFilterTailMatchesWhenLastBlockIsShort() throws {
        for rate in [8_000, 44_100, 48_000, 192_000] {
            var samples = [Float](repeating: 0, count: 32_769)
            samples[32_767] = 0.5
            samples[32_768] = 1
            try compare(samples, rate: rate)
        }
    }

    func testCancelledConversionDoesNotReturnSamples() async {
        for rate in [8_000, 16_000, 44_100, 48_000, 192_000] {
            let cancelled = await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                do {
                    _ = try DictationRecorder.convert([Float](repeating: 1, count: 32_769), rate: Double(rate))
                    return false
                } catch { return error is CancellationError }
            }.value
            XCTAssertTrue(cancelled, "rate \(rate)")
        }
    }
}
