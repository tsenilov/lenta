import XCTest
@testable import Lenta

final class DictationLongTests: XCTestCase {
    func testDecoderParallelismRespectsPowerModeAtModelLoad() {
        for cores: UInt32 in [0, 1, 2, 8, .max] {
            XCTAssertEqual(DictationEngine.threadCount(performanceCores: cores, lowPower: true), 1)
            XCTAssertEqual(DictationEngine.threadCount(performanceCores: cores, lowPower: false), cores < 2 ? 1 : 2)
        }
    }

    func testImmediateSpeechGetsOneShortLeadInButSilenceDoesNot() {
        var level = DictationInputLevel()
        var empty: [Float] = []
        level.process(&empty)
        let signal = [Float](repeating: 0.3, count: 1600)
        var first = signal
        level.process(&first)
        XCTAssertEqual(first, [Float](repeating: 0, count: 1280) + signal)
        var next = signal
        level.process(&next)
        XCTAssertEqual(next, signal)
        var quietStart = DictationInputLevel()
        var delayed = [Float](repeating: 0, count: 1600) + signal
        quietStart.process(&delayed)
        XCTAssertEqual(delayed.count, 3200)
    }

    func testQuietContinuationAfterPauseKeepsTimingAndLoudOnsets() {
        let normal = [Float](repeating: 0.3, count: 1600)
        let silence = [Float](repeating: 0, count: 32_000)
        let quiet = (0..<1600).map { $0.isMultiple(of: 2) ? Float(0.004) : -0.004 }
        let loud: [Float] = [1, -1, 0.5]
        var pcm = normal + silence + quiet + loud
        var level = DictationInputLevel()
        var silenceBeforeSpeech: [Float] = [0]
        level.process(&silenceBeforeSpeech)
        level.process(&pcm)
        XCTAssertEqual(pcm.count, 35_203)
        XCTAssertEqual(Array(pcm.prefix(33_600)), normal + silence)
        XCTAssertGreaterThan(pcm[34_400], 0.04)
        XCTAssertLessThan(pcm[34_401], -0.04)
        XCTAssertEqual(Array(pcm.suffix(3)), loud)
        XCTAssertEqual(pcm[33_600], quiet.first)
        XCTAssertEqual(pcm[35_199], quiet.last)
    }

    func testNormalSpeechProtectsNearbyQuietBlocksAcrossReads() {
        var level = DictationInputLevel()
        var onset: [Float] = [0.5]
        level.process(&onset)
        let quiet = [Float](repeating: 0.006, count: 1600)
        for _ in 0..<3 {
            var block = quiet
            level.process(&block)
            XCTAssertEqual(block, quiet)
        }
        var continued = quiet
        level.process(&continued)
        XCTAssertGreaterThan(continued[800], quiet[800])
    }

    func testLevelDoesNotAmplifyNoiseFloorOrClip() {
        var floor = [Float](repeating: 0.0002, count: 1601)
        let original = floor
        var level = DictationInputLevel()
        level.process(&floor)
        XCTAssertEqual(floor, original)
        for count in [0, 1, 79, 160, 1599, 1600, 1601, 8000] {
            var samples = [Float](repeating: -0.03, count: count)
            level.process(&samples)
            XCTAssertEqual(samples.count, count)
            XCTAssertTrue(samples.allSatisfy { $0 >= -0.141 && $0 <= -0.03 })
        }
    }

    func testIndependentReadersAcrossManyWrapsAndShortFinalBlock() throws {
        let rate = 8000
        var buffer = DictationAudioBuffer(rate: Double(rate))
        var finalCount = 0
        var previewCount = 0
        let total = rate * 130 + 13
        for start in stride(from: 0, to: total, by: 2047) {
            let input = (start..<min(start + 2047, total)).map { Float($0) }
            input.withUnsafeBufferPointer { buffer.append($0) }
            let preview = try XCTUnwrap(buffer.takePreview())
            XCTAssertEqual(preview.0, input)
            previewCount += preview.0.count
            if let chunk = buffer.takeFinal() {
                XCTAssertFalse(chunk.final)
                XCTAssertEqual(chunk.samples, (finalCount..<(finalCount + rate / 2)).map { Float($0) })
                finalCount += chunk.samples.count
            }
        }
        buffer.stop()
        let tail = try XCTUnwrap(buffer.takeFinal())
        XCTAssertTrue(tail.final)
        XCTAssertEqual(tail.samples, (finalCount..<total).map { Float($0) })
        XCTAssertNil(buffer.takeFinal())
        XCTAssertEqual(previewCount, total)
        XCTAssertFalse(buffer.failed)
    }

    func testEngineInterruptionPreservesTheTailOnlyAsADraft() throws {
        var buffer = DictationAudioBuffer(rate: 16000)
        let samples: [Float] = [0.2, 0.1, 0.3]
        samples.withUnsafeBufferPointer { buffer.append($0) }
        buffer.stop(interrupted: true)
        buffer.stop()
        XCTAssertTrue(buffer.failed)
        let tail = try XCTUnwrap(buffer.takeFinal())
        XCTAssertTrue(tail.final)
        XCTAssertEqual(tail.samples, samples)
        XCTAssertNil(buffer.takeFinal())
    }

    func testOverrunDrainsContiguousPrefixExactlyOnce() {
        var buffer = DictationAudioBuffer(rate: 8000)
        let input = (0..<80000).map { Float($0) }
        input.withUnsafeBufferPointer { buffer.append($0) }
        [Float(1)].withUnsafeBufferPointer { buffer.append($0) }
        XCTAssertTrue(buffer.failed)
        var drained = [Float]()
        var endings = 0
        while let chunk = buffer.takeFinal() {
            drained += chunk.samples
            if chunk.final { endings += 1 }
        }
        XCTAssertEqual(endings, 1)
        XCTAssertEqual(drained, input)
    }

    private func render(_ input: String, _ language: String) -> String {
        var formatter = DictationFormatting(language: language)
        for word in input.split(separator: " ") {
            formatter.append(DictationWord(text: String(word), join: nil))
        }
        return formatter.rendered
    }

    func testCommandsAndAutomaticPunctuation() {
        XCTAssertEqual(render("Привет, запятая мир. Новый абзац. как дела вопросительный знак.", "ru"),
                       "Привет, мир.\n\nКак дела?")
        XCTAssertEqual(render("Hello comma world full stop new line iPhone exclamation mark", "en"),
                       "Hello, world.\niPhone!")
        XCTAssertEqual(render("Один новая строка два точка три", "ru"), "Один\nДва. Три")
        XCTAssertEqual(render("First new paragraph next", "en"), "First\n\nNext")
        XCTAssertEqual(render("A comma is a mark", "en"), "A comma is a mark")
        XCTAssertEqual(render("Test new line", "de"), "Test new line")
        XCTAssertEqual(render("Hello , world !", "en"), "Hello, world!")
        for phrase in ["Наша точка зрения", "Работает точка доступа", "Добавлена новая строка таблицы",
                       "Нужна запятая перед союзом", "Точка опоры"] {
            XCTAssertEqual(render(phrase, "ru"), phrase)
        }
    }

    func testCommandSpanningCommitCanBeCorrectedByTail() throws {
        var stream = DictationStreamText(language: "ru")
        let initial = #"[{"type":"commit","words":[{"text":"Раз"},{"text":"новая"}]}]"#
        XCTAssertEqual(try stream.update(Data(initial.utf8)), "Раз новая")
        let command = #"[{"type":"partial","tail":[{"text":"строка"},{"text":"два"}]}]"#
        XCTAssertEqual(try stream.update(Data(command.utf8)), "Раз\nДва")
        let literal = #"[{"type":"partial","tail":[{"text":"строка"},{"text":"таблицы"}]}]"#
        XCTAssertEqual(try stream.update(Data(literal.utf8)), "Раз новая строка таблицы")
    }
}
