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

    func testPreviewOverrunEndsOnlyPreviewAndFinalKeepsEverySample() throws {
        let rate = 8000
        var buffer = DictationAudioBuffer(rate: Double(rate))
        XCTAssertNil(try buffer.takePreview())
        var decoded = [Float]()
        let samples = (0..<(12 * rate)).map { Float($0) }
        func feed(_ part: ArraySlice<Float>) {
            part.withUnsafeBufferPointer { buffer.append($0) }
            while let chunk = buffer.takeFinal() { decoded += chunk.samples }
        }
        feed(samples.prefix(10 * rate))
        var atLimit = buffer
        XCTAssertEqual(try atLimit.takePreview()?.0, Array(samples.prefix(rate / 2)))
        feed(samples[10 * rate...10 * rate])
        XCTAssertThrowsError(try buffer.takePreview()) { error in
            XCTAssertTrue(error is DictationAudioBuffer.PreviewError)
        }
        feed(samples.dropFirst(10 * rate + 1))
        buffer.stop()
        let tail = try XCTUnwrap(buffer.takeFinal())
        XCTAssertTrue(tail.final)
        XCTAssertEqual(decoded + tail.samples, samples)
        XCTAssertFalse(buffer.failed)
        XCTAssertNil(buffer.takeFinal())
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

    func testExplicitSentenceEndDisambiguatesChainedBreaks() {
        XCTAssertEqual(render("Готово точка новая строка текста нет точка новая строка всё верно", "ru"),
                       "Готово.\nТекста нет.\nВсё верно")
        XCTAssertEqual(render("Done full stop new line in the morning period new paragraph is this ready question mark", "en"),
                       "Done.\nIn the morning.\n\nIs this ready?")
        for literal in ["Добавлена новая строка текста", "Видна. Новая строка таблицы"] {
            XCTAssertEqual(render(literal, "ru"), literal)
        }
        XCTAssertEqual(render("Done period Insert a new line in the file", "en"), "Done. Insert a new line in the file")
    }

    func testStandaloneLineAndParagraphCommands() {
        XCTAssertEqual(render("новая строка", "ru"), "\n")
        XCTAssertEqual(render("новый абзац", "ru"), "\n\n")
        XCTAssertEqual(render("new line", "en"), "\n")
        XCTAssertEqual(render("new paragraph", "en"), "\n\n")
    }

    func testCommandsAfterImperativesKeepLiteralCounterexamples() {
        XCTAssertEqual(render("Отправь это точка дальше", "ru"), "Отправь это. Дальше")
        XCTAssertEqual(render("Оставь это запятая пожалуйста", "ru"), "Оставь это, пожалуйста")
        XCTAssertEqual(render("Жди меня здесь точка", "ru"), "Жди меня здесь.")
        XCTAssertEqual(render("Send this period thank you", "en"), "Send this. Thank you")
        XCTAssertEqual(render("На схеме это точка А", "ru"), "На схеме это точка А")
        XCTAssertEqual(render("I remember that period well", "en"), "I remember that period well")
    }

    func testHereAfterPronounRequiresAnImperativeForVoiceCommands() {
        for phrase in ["У нас здесь точка А", "У меня здесь новая строка в таблице",
                       "Для нас здесь новый абзац", "Жди. Меня здесь точка А"] {
            XCTAssertEqual(render(phrase, "ru"), phrase)
        }
        XCTAssertEqual(render("Ждите нас здесь новая строка далее", "ru"), "Ждите нас здесь\nДалее")
        XCTAssertEqual(render("Встреть меня здесь запятая пожалуйста", "ru"), "Встреть меня здесь, пожалуйста")
    }

    func testCommandsAfterPronounsAndChainedBreaks() {
        XCTAssertEqual(render("Проверь это точка новая строка открой отчёт", "ru"), "Проверь это.\nОткрой отчёт")
        XCTAssertEqual(render("Проверь это новая строка дальше", "ru"), "Проверь это\nДальше")
        XCTAssertEqual(render("Я здесь точка новый абзац дальше", "ru"), "Я здесь.\n\nДальше")
        XCTAssertEqual(render("Привет запятая мир восклицательный знак новая строка сегодня хорошая погода точка", "ru"),
                       "Привет, мир!\nСегодня хорошая погода.")
        XCTAssertEqual(render("Я здесь запятая а ты где вопросительный знак", "ru"), "Я здесь, а ты где?")
        XCTAssertEqual(render("Check this period new line open the report", "en"), "Check this.\nOpen the report")
        XCTAssertEqual(render("Try that full stop new paragraph next", "en"), "Try that.\n\nNext")
        XCTAssertEqual(render("Проверь это , точка . Новая , строка : дальше", "ru"), "Проверь это.\nДальше")
        XCTAssertEqual(render("Really ... question , mark . new line now", "en"), "Really?\nNow")
    }

    func testCommandWordsInLiteralPhrasesStayIntact() {
        for phrase in ["На схеме это точка А", "Это точка.", "Это точка доступа", "Вот это точка на карте", "Я знаю что это точка",
                       "Здесь новая строка таблицы", "Добавленная здесь новая строка таблицы", "Появилась точка с запятой",
                       "Добавлен знак. Это точка", "Да, это точка.", "Найдена точка пересечения",
                       "Где вопросительный знак?", "А это точка?", "Нужна ли здесь запятая?", "Почему здесь новый абзац?",
                       "Если это новая строка, пропусти её", "Появилась новая строка", "Зачем здесь запятая?",
                       "Теперь это точка на карте", "Что это точка или запятая?", "А здесь новая строка?",
                       "Привет, мировосклицательный знак."] {
            XCTAssertEqual(render(phrase, "ru"), phrase)
        }
        for phrase in ["I remember that period well", "During this period we worked", "Read that new line of code", "A trial period",
                       "This new line is short", "Is that a question mark"] {
            XCTAssertEqual(render(phrase, "en"), phrase)
        }
        var formatter = DictationFormatting(language: "ru")
        formatter.append(DictationWord(text: "Двумя", join: nil))
        formatter.append(DictationWord(text: "точка", join: nil))
        formatter.append(DictationWord(text: "ми", join: true))
        XCTAssertEqual(formatter.rendered, "Двумя точками")
    }

    func testPreviewHoldsOnlyUnfinishedTwoWordCommands() {
        for draft in ["План Новая", "План Новая ст", "План новый. Аб", "План восклицательный зн"] {
            XCTAssertEqual(DictationFormatting.previewPrefix(draft, language: "ru"), "План")
        }
        for draft in ["План новая задача", "План новая строка таблицы", "План новая строка", "План точка"] {
            XCTAssertEqual(DictationFormatting.previewPrefix(draft, language: "ru"), draft)
        }
        XCTAssertEqual(DictationFormatting.previewPrefix("one exclamation p", language: "en"), "one")
        XCTAssertEqual(DictationFormatting.previewPrefix("one new line of", language: "en"), "one new line of")
        XCTAssertEqual(DictationFormatting.previewPrefix("one new l", language: "de"), "one new l")
    }

    func testPartialCanUndoACommandChainAcrossCommits() throws {
        var stream = DictationStreamText(language: "ru")
        let start = #"[{"type":"commit","words":[{"text":"Проверь"},{"text":"это"},{"text":"точка"}]}]"#
        XCTAssertEqual(try stream.update(Data(start.utf8)), "Проверь это.")
        let chain = #"[{"type":"partial","open":[{"text":"новая"}],"tail":[{"text":"строка"},{"text":"дальше"}]}]"#
        XCTAssertEqual(try stream.update(Data(chain.utf8)), "Проверь это.\nДальше")
        let correction = #"[{"type":"partial","tail":[{"text":"доступа"}]}]"#
        XCTAssertEqual(try stream.update(Data(correction.utf8)), "Проверь это точка доступа")
        XCTAssertEqual(try stream.update(Data(chain.utf8)), "Проверь это.\nДальше")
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
