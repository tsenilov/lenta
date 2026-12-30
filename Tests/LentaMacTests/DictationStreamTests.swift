import XCTest
@testable import Lenta

final class DictationStreamTests: XCTestCase {
    func testCanonicalEquivalenceCannotHideChangedUTF16InStream() throws {
        var stream = DictationStreamText()
        var draft = DictationDraft()
        let context = try XCTUnwrap(DictationDestination.DraftContext(value: "", caret: .init(location: 0, length: 0)))
        for (event, expected) in [
            (#"[{"type":"partial","tail":[{"text":"ё"}]}]"#, "ё"),
            (#"[{"type":"replace","words":[{"text":"е\u0308"}]}]"#, "е\u{308}"),
            (#"[{"type":"replace","words":[{"text":"Å"}]}]"#, "Å"),
            (#"[{"type":"replace","words":[{"text":"Å"}]}]"#, "Å")
        ] {
            let words = try XCTUnwrap(stream.update(Data(event.utf8)))
            XCTAssertEqual(Array(words.utf16), Array(expected.utf16))
            if draft.confirmed.isEmpty {
                XCTAssertTrue(draft.observe(words))
                draft.completeWrite(true)
            } else {
                XCTAssertFalse(draft.observe(words))
                let edit = try XCTUnwrap(DictationDestination.DraftEdit(context: context, previous: draft.confirmed,
                                                                       text: words, value: draft.confirmed, web: false))
                XCTAssertEqual(Array(edit.removed.utf16), Array("ё".utf16))
                XCTAssertEqual(Array(edit.inserted.utf16), Array(expected.utf16))
            }
            XCTAssertEqual(Array(draft.confirmed.utf16), Array("ё".utf16))
            XCTAssertEqual(Array(draft.lastNonempty.utf16), Array(expected.utf16))
            XCTAssertNil(try stream.update(Data(event.utf8)))
        }
    }

    func testPartialCanCorrectOrClearItsTailWithoutRepeatingCommittedWords() throws {
        var stream = DictationStreamText()
        func update(_ events: String) throws -> String? {
            try stream.update(Data(events.utf8))
        }

        XCTAssertNil(try update(#"[{"type":"partial","open":[],"tail":[]}]"#))
        XCTAssertEqual(try update(#"[{"type":"partial","open":[{"text":"Мой"}],"tail":[{"text":"кот"}]}]"#), "Мой кот")
        XCTAssertNil(try update(#"[{"type":"eou","at":1.2,"p":0.1}]"#))
        XCTAssertEqual(try update(#"""
        [{"type":"commit","words":[{"text":"Мой"},{"text":"код."}]},
         {"type":"partial","open":[],"tail":[{"text":"Дальше"}]}]
        """#), "Мой код. Дальше")
        XCTAssertNil(try update(#"[{"type":"partial","open":[{"text":"Дальше"}],"tail":[]}]"#))
        XCTAssertEqual(try update(#"[{"type":"partial","open":[],"tail":[]}]"#), "Мой код.")
        XCTAssertEqual(try update(#"[{"type":"replace","words":[]}]"#), "")
        XCTAssertThrowsError(try update("["))
    }

    func testJoinIsPreservedAcrossCommitAndPreviewBoundaries() throws {
        var stream = DictationStreamText()
        let events = #"""
        [{"type":"commit","words":[{"text":"你"}]},
         {"type":"partial","open":[{"text":"好","join":true}],"tail":[{"text":"。","join":true}]}]
        """#
        XCTAssertEqual(try stream.update(Data(events.utf8)), "你好。")
    }

    func testStreamingResamplingMatchesFullRecordingAcrossUnevenBuffers() throws {
        for rate in [8_000, 16_000, 44_100, 48_000, 96_000] {
            let input = (0..<rate).map { Float(sin(2 * Double.pi * 440 * Double($0) / Double(rate))) }
            let expected = try DictationRecorder.convert(input, rate: Double(rate))
            let resampler = try DictationResampler(rate: Double(rate))
            var result = [Float]()
            for start in stride(from: 0, to: input.count, by: 2048) {
                let end = min(start + 2048, input.count)
                result += try resampler.convert(Array(input[start..<end]), final: end == input.count)
            }
            XCTAssertEqual(result.count, expected.count, "rate \(rate)")
            XCTAssertLessThan(zip(result, expected).map { abs($0 - $1) }.max() ?? .infinity, 0.0001, "rate \(rate)")
        }
    }
}
