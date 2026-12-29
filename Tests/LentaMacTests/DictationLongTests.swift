import XCTest
@testable import Lenta

final class DictationLongTests: XCTestCase {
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
