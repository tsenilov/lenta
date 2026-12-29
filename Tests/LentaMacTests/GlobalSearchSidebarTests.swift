import XCTest
import AppKit
import Combine
import LentaCore
@testable import Lenta

final class GlobalSearchSidebarTests: XCTestCase {
    private actor RecognitionGate {
        var waiting: CheckedContinuation<String, Never>?
        var finished = false

        func recognize(started: XCTestExpectation) async -> String {
            if finished { return "image needle" }
            return await withCheckedContinuation { continuation in
                waiting = continuation
                started.fulfill()
            }
        }

        func finish() {
            finished = true
            waiting?.resume(returning: "image needle")
            waiting = nil
        }
    }

    @MainActor private func withWordSearch(_ exercise: @MainActor (AppModel) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        try await exercise(AppModel(testDirectory: directory, pasteboard: board, deviceID: "word-search"))
    }

    @MainActor func testEmptySectionExpandsWithoutResettingWordsOrFilters() async throws {
        try await withWordSearch { model in
            let target = UUID()
            for (id, source) in [(target, "Tickets"), (UUID(), "Notes")] {
                XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: "Berlin day pass 7842",
                    source: source, deviceName: "Mac", fingerprint: id.uuidString)), clip: id))
            }
            model.openSection("Избранное")
            model.query = "Berlin 7842"
            model.searchCurrentSection(true)
            model.filter.source = "Tickets"
            model.setSearchAllWords(true)
            XCTAssertTrue(model.clips.isEmpty)
            XCTAssertNotNil(model.sectionSearch)

            model.searchCurrentSection(false)
            XCTAssertTrue(model.isGlobalSearch)
            XCTAssertEqual(model.query, "Berlin 7842")
            XCTAssertEqual(model.filter.source, "Tickets")
            XCTAssertTrue(model.searchAllWords)
            XCTAssertEqual(model.clips.map(\.id), [target])
            XCTAssertEqual(model.selected, target)
        }
    }

    @MainActor func testAllWordsLayoutFallbackHighlightsCorrectedTerm() async throws {
        try await withWordSearch { model in
            let id = UUID()
            XCTAssertTrue(model.change(.insert(.init(kind: .text, text: "мир говорит привет", source: "Notes",
                deviceName: "Mac", fingerprint: "test")), clip: id))
            model.query = "ghbdtn vbh"
            XCTAssertTrue(model.canSearchAllWords)
            model.setSearchAllWords(true)
            XCTAssertEqual(model.clips.map(\.id), [id])
            XCTAssertEqual(model.layoutAlternative, "привет мир")
            XCTAssertEqual(model.highlightQuery(for: try XCTUnwrap(model.clips.first)), "привет")
            XCTAssertEqual(model.query, "ghbdtn vbh")
            model.setSearchAllWords(false)
            XCTAssertTrue(model.clips.isEmpty)
        }
    }

    @MainActor func testAllWordsIsExplicitAndKeepsSmartRuleLiteral() async throws {
        try await withWordSearch { model in
            @MainActor func insert(_ text: String) -> UUID {
                let id = UUID()
                XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: text, source: "Tickets",
                    deviceName: "Mac", fingerprint: id.uuidString)), clip: id))
                return id
            }
            let target = insert("day pass 7842, Berlin")
            _ = insert("pass day 7842, Berlin")
            _ = insert("day pass Berlin")
            _ = insert("hello world")
            model.query = "руддщ цщкдв"
            XCTAssertFalse(model.canSearchAllWords)
            model.setSearchAllWords(true)
            XCTAssertFalse(model.searchAllWords)
            let rule = SmartCollection(name: "Travel", query: "day pass", filter: ClipFilter())
            try model.saveRule(rule)
            model.query = "Tickets Berlin   7842"
            XCTAssertTrue(model.canSearchAllWords)
            model.setSearchAllWords(true)
            XCTAssertEqual(model.clips.map(\.id), [target])
            XCTAssertEqual(model.activeRule, rule)
            XCTAssertEqual(model.highlightQuery(for: try XCTUnwrap(model.focusedClip)), "Berlin")
            model.filter.type = .links
            XCTAssertTrue(model.clips.isEmpty)
            model.filter = ClipFilter()
            model.setSearchAllWords(false)
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            model.setSearchAllWords(true)
            model.query = "changed search"
            XCTAssertFalse(model.searchAllWords)
            XCTAssertEqual(model.activeRule, rule)
            XCTAssertTrue(AppModel.TextSearch.wordTerms(String(repeating: "abc ", count: 17)).isEmpty)
        }
    }

    @MainActor func testAllWordsLateOCRChecksScopeAndNewQuery() async throws {
        try await withOCRSearch { model, index, gate, started in
            insertUnrelatedCards(260, in: model)
            let image = UUID()
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .image, text: "Scan", source: "Fixture",
                deviceName: "Mac", fingerprint: "scan", representations: ["public.png": Data([1])])), clip: image))
            index.enabled = true
            index.schedule(model.library.visible)
            await fulfillment(of: [started], timeout: 3)
            model.query = "needle Fixture"
            model.searchCurrentSection(true)
            try await waitForSearch(model)
            XCTAssertTrue(model.canSearchAllWords)
            model.setSearchAllWords(true)
            try await waitForSearch(model)
            XCTAssertTrue(model.clips.isEmpty)
            try await finishOCR(gate, index)
            let deadline = Date().addingTimeInterval(3)
            while model.clips.isEmpty && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(model.clips.map(\.id), [image])
            XCTAssertNotNil(model.sectionSearch)
            model.setSearchAllWords(false)
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            try await waitForSearch(model)
            XCTAssertTrue(model.clips.isEmpty)
            model.setSearchAllWords(true)
            model.query = "missing"
            try await waitForSearch(model)
            XCTAssertTrue(model.clips.isEmpty)
            XCTAssertFalse(model.searchAllWords)
        }
    }

    @MainActor func testAllWordsDoesNotReusePhraseCache() async throws {
        try await withWordSearch { model in
            let count = ProcessInfo.processInfo.environment["LENTA_LARGE_SEARCH_QA"] == "1" ? 50_000 : 256
            insertUnrelatedCards(count - 1, in: model)
            let target = UUID()
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: "Бронь 7842, рейс в Берлин", source: "Mail",
                deviceName: "Mac", fingerprint: "booking")), clip: target))
            model.query = "Берлин 7842"
            try await waitForSearch(model)
            XCTAssertTrue(model.canSearchAllWords)
            let start = DispatchTime.now().uptimeNanoseconds
            model.setSearchAllWords(true)
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            try await waitForSearch(model)
            if count == 50_000 { print("ALL_WORDS_QA 50000 ms=\(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)") }
            XCTAssertEqual(model.clips.map(\.id), [target])
            model.setSearchAllWords(false)
            try await waitForSearch(model)
            XCTAssertTrue(model.clips.isEmpty)
            model.setSearchAllWords(true)
            try await waitForSearch(model)
            XCTAssertEqual(model.clips.map(\.id), [target])
            model.openSection("История")
            XCTAssertFalse(model.searchAllWords)
        }
    }

    @MainActor func testSearchMarksPartialResultsUntilTheImageIsIndexed() async throws {
        try await withOCRSearch { model, index, gate, started in
            let image = UUID(), text = UUID()
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .image, text: "Scan", source: "Fixture",
                deviceName: "Mac", fingerprint: "scan", representations: ["public.png": Data([1])])), clip: image))
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: "matching text", source: "Fixture",
                deviceName: "Mac", fingerprint: "text")), clip: text))

            model.query = "needle"
            XCTAssertTrue(model.clips.isEmpty)
            XCTAssertNil(model.incompleteImageSearchNotice)
            index.enabled = true
            index.schedule(model.library.visible)
            XCTAssertNotNil(model.incompleteImageSearchNotice, "The notice starts when the images are queued")
            await fulfillment(of: [started], timeout: 3)
            XCTAssertTrue(model.clips.isEmpty)
            XCTAssertEqual(model.incompleteImageSearchNotice, L10n.tr("Поиск по изображениям пока неполон"))

            model.query = "matching"
            XCTAssertEqual(model.clips.map(\.id), [text])
            XCTAssertNotNil(model.incompleteImageSearchNotice, "Existing text matches stay visible")
            model.filter.type = .text
            XCTAssertNil(model.incompleteImageSearchNotice, "The unfinished image is outside this search filter")
            model.filter = ClipFilter()
            model.query = ""
            XCTAssertNil(model.incompleteImageSearchNotice, "The notice belongs to search")

            model.query = "needle"
            let indexed = expectation(description: "published the OCR result to search")
            var fulfilled = false
            let observation = model.objectWillChange.sink {
                if !fulfilled, index.entries[image] != nil {
                    fulfilled = true
                    indexed.fulfill()
                }
            }
            await gate.finish()
            await fulfillment(of: [indexed], timeout: 3)
            withExtendedLifetime(observation) {}
            XCTAssertEqual(model.clips.map(\.id), [image])
            XCTAssertEqual(model.selected, image)
            XCTAssertNil(model.incompleteImageSearchNotice)
            model.query = "absent"
            XCTAssertTrue(model.clips.isEmpty)
            XCTAssertNil(model.incompleteImageSearchNotice, "An empty result is now final for this index")
        }
    }

    @MainActor func testPendingImageNoticeTracksScopeHistoryFiltersAndQueueReplacement() async throws {
        try await withOCRSearch { model, index, gate, started in
            let scanner = UUID(), camera = UUID()
            for id in [scanner, camera] {
                XCTAssertTrue(model.change(.insert(ClipContent(kind: .image, text: "Scan",
                    source: id == scanner ? "Scanner" : "Camera", deviceName: "Mac",
                    fingerprint: id.uuidString, representations: ["public.png": Data([1])])), clip: id))
            }
            index.enabled = true
            index.schedule(model.library.visible)
            await fulfillment(of: [started], timeout: 3)
            model.openSection("Избранное")
            model.query = "needle"
            model.filter.source = "Scanner"
            XCTAssertNotNil(model.incompleteImageSearchNotice)
            model.searchCurrentSection(true)
            XCTAssertNil(model.incompleteImageSearchNotice)
            model.query = "another"
            XCTAssertNil(model.incompleteImageSearchNotice)
            XCTAssertTrue(model.change(.favorite(true), clip: scanner))
            XCTAssertNotNil(model.incompleteImageSearchNotice)
            model.filter.source = "Camera"
            XCTAssertNil(model.incompleteImageSearchNotice)
            model.searchCurrentSection(false)
            XCTAssertNotNil(model.incompleteImageSearchNotice)

            // Replace one pending ID with another without changing the count,
            // history, or worker generation.
            index.schedule(model.library.visible.filter { $0.id == scanner })
            XCTAssertNil(model.incompleteImageSearchNotice)
            let coverage = index.coverageRevision
            index.schedule(model.library.visible.filter { $0.id == scanner })
            XCTAssertEqual(index.coverageRevision, coverage)
            index.schedule(model.library.visible.filter { $0.id == camera })
            XCTAssertNotNil(model.incompleteImageSearchNotice)
            index.schedule(model.library.visible)
            try await finishOCR(gate, index)
            XCTAssertNil(model.incompleteImageSearchNotice)
        }
    }

    @MainActor func testPendingImageNoticeUsesExactTemporaryAndSavedCutoffs() async throws {
        try await withOCRSearch { model, index, gate, started in
            let copied = Date(timeIntervalSince1970: 1_700_000_000)
            let cutoff = copied.addingTimeInterval(86_400)
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .image, text: "Scan", source: "Scanner",
                deviceName: "Mac", copiedAt: copied, fingerprint: "scan",
                representations: ["public.png": Data([1])])), clip: UUID()))
            index.enabled = true
            index.schedule(model.library.visible)
            await fulfillment(of: [started], timeout: 3)
            model.query = "needle"
            model.filter.period = .day
            XCTAssertTrue(model.hasPendingSearchImages(now: cutoff))
            XCTAssertFalse(model.hasPendingSearchImages(now: cutoff.addingTimeInterval(0.5)))
            let rule = SmartCollection(name: "Today", query: "needle", filter: model.filter)
            try model.saveRule(rule)
            XCTAssertEqual(model.filter.period, .all)
            XCTAssertFalse(model.hasPendingSearchImages(now: cutoff.addingTimeInterval(0.5)))
            XCTAssertTrue(model.hasPendingSearchImages(now: cutoff))
            try await finishOCR(gate, index)
        }
    }

    @MainActor private func withOCRSearch(
        _ exercise: (AppModel, LocalTextIndex, RecognitionGate, XCTestExpectation) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        let previous = UserDefaults.standard.object(forKey: "search.ocr.enabled")
        defer {
            pasteboard.releaseGlobally()
            UserDefaults.standard.set(previous, forKey: "search.ocr.enabled")
            try? FileManager.default.removeItem(at: directory)
        }
        UserDefaults.standard.set(false, forKey: "search.ocr.enabled")
        let gate = RecognitionGate()
        let started = expectation(description: "OCR waiting for the initial search")
        let index = LocalTextIndex(store: MemorySecretStore(), recognize: { _ in
            await gate.recognize(started: started)
        }, isLowPower: { false })
        defer { index.enabled = false; try? index.clear() }
        let model = AppModel(testDirectory: directory, pasteboard: pasteboard, deviceID: "search-fixture", testTextIndex: index)
        try await exercise(model, index, gate, started)
    }

    @MainActor private func insertUnrelatedCards(_ count: Int, in model: AppModel) {
        for i in 0..<count {
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: "Other", source: "Fixture",
                deviceName: "Mac", fingerprint: String(i))), clip: UUID()))
        }
    }

    @MainActor private func waitForSearch(_ model: AppModel) async throws {
        let deadline = Date().addingTimeInterval(3)
        while model.searching && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(model.searching)
    }

    @MainActor private func finishOCR(_ gate: RecognitionGate, _ index: LocalTextIndex) async throws {
        await gate.finish()
        let deadline = Date().addingTimeInterval(3)
        while !index.unindexedImageIDs.isEmpty && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(index.unindexedImageIDs.isEmpty)
    }

    @MainActor func testSearchKeepsResultsAcrossHistoryRevisionsAndThreshold() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "continuous-search")
        @MainActor func insert(_ text: String) -> UUID {
            let id = UUID()
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: text, source: "Fixture", deviceName: "Mac", fingerprint: id.uuidString)), clip: id))
            return id
        }
        let first = insert("continuous-needle first")
        let second = insert("continuous-needle second")
        let replacement = insert("replacement-needle")
        insertUnrelatedCards(252 - model.replica.clips.count, in: model)
        model.query = "continuous-needle"
        let original = model.clips.map(\.id)
        XCTAssertEqual(Set(original), [first, second])
        for count in 253...255 {
            _ = insert("unrelated \(count)")
            XCTAssertFalse(model.searching)
            XCTAssertEqual(model.clips.map(\.id), original)
        }

        var starts = 0
        let observation = model.$searching.sink { if $0 { starts += 1 } }
        defer { observation.cancel() }
        for count in 256...270 {
            _ = insert("unrelated \(count)")
            XCTAssertTrue(model.searching)
            XCTAssertEqual(model.clips.map(\.id), original)
        }
        XCTAssertEqual(starts, 1)
        model.filter.type = .images
        XCTAssertTrue(model.clips.isEmpty)
        model.filter.type = .text
        XCTAssertEqual(model.clips.map(\.id), original)
        let added = insert("continuous-needle added")
        try await waitForSearch(model)
        XCTAssertEqual(Set(model.clips.map(\.id)), [first, second, added])

        model.displayedShortcutIDs = model.clips.map(\.id)
        let removed = try XCTUnwrap(model.clipForShortcut(at: 0)?.id)
        model.selected = removed
        XCTAssertTrue(model.change(.delete, clip: removed))
        XCTAssertFalse(model.clips.contains { $0.id == removed })
        XCTAssertEqual(model.clips.count, 2)
        XCTAssertNil(model.clipForShortcut(at: 0))
        XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
        model.query = "replacement-needle"
        XCTAssertTrue(model.clips.isEmpty)
        XCTAssertNil(model.clipForShortcut(at: 0))
        let latest = insert("replacement-needle latest")
        for count in 1...12 { _ = insert("more unrelated \(count)") }
        try await waitForSearch(model)
        XCTAssertEqual(Set(model.clips.map(\.id)), [replacement, latest])
        XCTAssertEqual(model.selected, model.clips.first?.id)
        XCTAssertNil(model.clipForShortcut(at: 0))
        model.displayedShortcutIDs = model.clips.map(\.id)
        XCTAssertEqual(model.clipForShortcut(at: 0)?.id, model.clips.first?.id)
    }

    @MainActor func testSmartRuleAndRefinementShareLiveOCRAndCancelStaleBackgroundResults() async throws {
        try await withOCRSearch { model, index, gate, started in
            insertUnrelatedCards(254, in: model)
            let scanner = UUID(), camera = UUID()
            for id in [scanner, camera] {
                XCTAssertTrue(model.change(.insert(ClipContent(kind: .image, text: "Scan",
                    source: id == scanner ? "Scanner" : "Camera", deviceName: "Mac",
                    fingerprint: id.uuidString, representations: ["public.png": Data([1])])), clip: id))
            }
            index.enabled = true
            index.schedule(model.library.visible)
            await fulfillment(of: [started], timeout: 3)
            var filter = ClipFilter()
            filter.type = .images
            let rule = SmartCollection(name: "Pictures", query: "needle", filter: filter)
            let preview = SmartMatchPreview(rule, model: model)
            var result = try await preview.scan(model.replica.clips, recognized: index.entries, unindexed: index.unindexedImageIDs)
            XCTAssertEqual(result.count, 0)
            XCTAssertEqual(result.pending, [scanner, camera])
            try model.saveRule(rule)
            XCTAssertTrue(model.searching)
            XCTAssertNotNil(model.incompleteImageSearchNotice)
            model.query = "Camera"
            model.query = "Scanner"
            try await waitForSearch(model)
            XCTAssertTrue(model.clips.isEmpty)
            try await finishOCR(gate, index)
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [scanner])
            XCTAssertNil(model.incompleteImageSearchNotice)
            for id in [scanner, camera, camera] {
                result.include(id, entry: index.entries[id], clip: model.replica.clips[id], query: preview.query)
            }
            XCTAssertEqual(result.count, 2)
            XCTAssertTrue(result.pending.isEmpty)
            XCTAssertTrue(model.cancelPanelSelectionOrSearch())
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            try await waitForSearch(model)
            XCTAssertEqual(Set(model.clips.map(\.id)), [scanner, camera])
            model.query = "Scanner"
            index.enabled = false
            XCTAssertNotEqual(preview, SmartMatchPreview(rule, model: model))
            try await waitForSearch(model)
            XCTAssertTrue(model.clips.isEmpty)
            XCTAssertEqual(model.activeRule, rule)
        }
    }

    @MainActor func testLargeSearchKeepsMatchesAndSelectionAsOCRCompletes() async throws {
        try await withOCRSearch { model, index, gate, started in
            insertUnrelatedCards(253, in: model)
            let text = UUID(), image = UUID(), both = UUID()
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: "needle", source: "Fixture",
                deviceName: "Mac", fingerprint: "text")), clip: text))
            for id in [image, both] {
                XCTAssertTrue(model.change(.insert(ClipContent(kind: .image, text: "Scan",
                    source: id == both ? "needle" : "Fixture", deviceName: "Mac", fingerprint: id.uuidString,
                    representations: ["public.png": Data([1])])), clip: id))
            }
            index.enabled = true
            index.schedule(model.library.visible)
            await fulfillment(of: [started], timeout: 3)
            model.query = "needle"
            XCTAssertTrue(model.searching)
            try await waitForSearch(model)
            XCTAssertEqual(model.clips.map(\.id), [both, text])
            XCTAssertNotNil(model.incompleteImageSearchNotice)
            model.selected = text
            var restarts = 0
            let observation = model.$searching.sink { if $0 { restarts += 1 } }
            try await finishOCR(gate, index)
            observation.cancel()
            XCTAssertNil(model.incompleteImageSearchNotice)
            XCTAssertEqual(restarts, 0)
            XCTAssertEqual(model.clips.map(\.id), [both, image, text])
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [text])
            model.query = "image needle"
            try await waitForSearch(model)
            XCTAssertEqual(model.clips.map(\.id), [both, image])
            model.selected = image
            XCTAssertTrue(model.change(.delete, clip: image))
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            try await waitForSearch(model)
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [both])
            XCTAssertEqual(model.selected, both)
            index.enabled = false
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty, "A disabled OCR index must invalidate its results")
            try await waitForSearch(model)
            XCTAssertTrue(model.clips.isEmpty)
        }
    }

    @MainActor func testLargeSearchUsesCurrentQueryAndFiltersAndDropsStaleOCR() async throws {
        try await withOCRSearch { model, index, gate, started in
            let target = UUID()
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: "separate", source: "Fixture",
                deviceName: "Mac", fingerprint: "target")), clip: target))
            insertUnrelatedCards(255, in: model)
            let image = UUID()
            let copied = Date().addingTimeInterval(-2 * 86400)
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .image, text: "Scan", source: "Scanner",
                deviceName: "Mac", copiedAt: copied, fingerprint: "photo", representations: ["public.png": Data([1])])), clip: image))
            index.enabled = true
            index.schedule(model.library.visible)
            await fulfillment(of: [started], timeout: 3)
            model.query = "needle"
            try await waitForSearch(model)
            model.query = "separate"
            try await waitForSearch(model)
            XCTAssertEqual(model.clips.map(\.id), [target])
            try await finishOCR(gate, index)
            XCTAssertEqual(model.clips.map(\.id), [target])
            XCTAssertEqual(model.selected, target)
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [target])

            model.query = " needle "
            model.filter.type = .text
            try await waitForSearch(model)
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            model.filter.source = "Other app"
            model.filter.type = .images
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            model.filter.period = .day
            model.filter.source = "Scanner"
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            model.filter.period = .week
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [image])
            XCTAssertEqual(model.selected, image)

            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: "Other", source: "Scanner",
                deviceName: "Mac", fingerprint: "replaced")), clip: image))
            model.filter = ClipFilter()
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            try await waitForSearch(model)
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            XCTAssertNil(index.entries[image])
            XCTAssertNil(model.selected)
        }
    }

    @MainActor func testLargeSearchIgnoresLateOCRForDeletedImage() async throws {
        try await withOCRSearch { model, index, gate, started in
            insertUnrelatedCards(255, in: model)
            let kept = UUID(), deleted = UUID()
            let now = Date()
            for id in [kept, deleted] {
                XCTAssertTrue(model.change(.insert(ClipContent(kind: .image, text: "Scan", source: "Scanner",
                    deviceName: "Mac", copiedAt: id == kept ? now.addingTimeInterval(-1) : now,
                    fingerprint: id.uuidString, representations: ["public.png": Data([1])])), clip: id))
            }
            index.enabled = true
            XCTAssertEqual(model.library.visible.first?.id, deleted)
            index.schedule(model.library.visible)
            await fulfillment(of: [started], timeout: 3)
            model.query = "needle"
            try await waitForSearch(model)
            XCTAssertTrue(model.change(.delete, clip: deleted))
            try await waitForSearch(model)
            XCTAssertEqual(index.unindexedImageIDs, [kept])
            model.filter.type = .text
            // The serial worker can only process the remaining image after the deleted one's reply.
            try await finishOCR(gate, index)
            XCTAssertNil(index.entries[deleted])
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            XCTAssertNil(model.selected)
            model.filter.type = .images
            XCTAssertEqual(model.clips.map(\.id), [kept])
            XCTAssertEqual(model.selected, kept)
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [kept])
        }
    }

    @MainActor func testOCRPreservesFilteredCollectionWithoutAQuery() async throws {
        try await withOCRSearch { model, index, gate, started in
            let inside = UUID(), outside = UUID()
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: "Local", source: "Fixture",
                deviceName: "Mac", fingerprint: "text")), clip: inside))
            XCTAssertTrue(model.change(.collection("Work"), clip: inside))
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .image, text: "Scan", source: "Fixture",
                deviceName: "Mac", fingerprint: "scan", representations: ["public.png": Data([1])])), clip: outside))
            model.section = "Work"
            model.query = "  "
            model.filter.source = "Fixture"
            XCTAssertFalse(model.isGlobalSearch)
            XCTAssertEqual(model.clips.map(\.id), [inside])
            index.enabled = true
            index.schedule(model.library.visible)
            await fulfillment(of: [started], timeout: 3)
            try await finishOCR(gate, index)
            XCTAssertEqual(model.clips.map(\.id), [inside])
            XCTAssertEqual(model.selected, inside)
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [inside])
            model.query = "needle"
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [outside])
            model.query = ""
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [inside])
        }
    }

    @MainActor func testSectionSearchRestrictsBothLayoutsAndLateOCR() async throws {
        for background in [false, true] {
            try await withOCRSearch { model, index, gate, started in
                if background { insertUnrelatedCards(256, in: model) }
                let inside = UUID(), outside = UUID(), image = UUID()
                for (id, value) in [(inside, "привет"), (outside, "ghbdtn")] {
                    XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: value, source: "Fixture",
                        deviceName: "Mac", fingerprint: id.uuidString)), clip: id))
                }
                XCTAssertTrue(model.change(.collection("Work"), clip: inside))
                XCTAssertTrue(model.change(.insert(ClipContent(kind: .image, text: "Scan", source: "Fixture",
                    deviceName: "Mac", fingerprint: "scan", representations: ["public.png": Data([1])])), clip: image))
                model.openSection("Work")
                model.query = "ghbdtn"
                try await waitForSearch(model)
                XCTAssertEqual(model.clips.map(\.id), [outside])
                model.markAll()
                model.searchCurrentSection(true)
                XCTAssertTrue(model.marked.isEmpty)
                XCTAssertFalse(model.canReorderCards)
                if background { XCTAssertTrue(model.clipsForSelectedPaste.isEmpty) }
                try await waitForSearch(model)
                XCTAssertEqual(model.clips.map(\.id), [inside])
                XCTAssertEqual(model.effectiveSearchQuery, "привет")
                model.query = "needle"
                index.enabled = true
                index.schedule(model.library.visible)
                await fulfillment(of: [started], timeout: 3)
                try await waitForSearch(model)
                XCTAssertNil(model.incompleteImageSearchNotice)
                try await finishOCR(gate, index)
                XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
                model.searchCurrentSection(false)
                try await waitForSearch(model)
                XCTAssertEqual(model.clips.map(\.id), [image])
                model.searchCurrentSection(true)
                model.searchCurrentSection(false)
                model.searchCurrentSection(true)
                try await waitForSearch(model)
                XCTAssertTrue(model.clips.isEmpty)
                model.query = ""
                XCTAssertNil(model.sectionSearch)
                XCTAssertEqual(model.clips.map(\.id), [inside])
            }
        }
    }

    @MainActor func testSearchCrossesDevicesFavoritesAndCollectionsWithoutDuplicateCards() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let a = AppModel(testDirectory:root.appendingPathComponent("a"),deviceID:"a"), b = AppModel(testDirectory:root.appendingPathComponent("b"),deviceID:"b"), cloud = AccountCloud()
        a.provider = cloud; b.provider = cloud; a.auth.connected = true; b.auth.connected = true
        let local = UUID(), remote = UUID()
        a.change(.insert(ClipContent(kind:.text,text:"Global needle local",source:"Test",deviceName:"Work",fingerprint:"local")),clip:local)
        a.change(.favorite(true),clip:local); a.change(.collection("Work"),clip:local)
        b.change(.insert(ClipContent(kind:.text,text:"Global needle remote",source:"Test",deviceName:"Home",fingerprint:"remote")),clip:remote)
        for _ in 0..<3 { await a.synchronize(); await b.synchronize() }
        for section in ["История","Избранное","Work",AppModel.deviceSection("b")] {
            a.section = section; a.query = "needle"
            XCTAssertEqual(Set(a.clips.map(\.id)),Set([local,remote])); XCTAssertEqual(a.clips.count,2)
            XCTAssertFalse(a.canReorderCards,"Global results must not overwrite the current section's manual order")
            a.filter.source = "Test"
            a.searchCurrentSection(true)
            XCTAssertFalse(a.isGlobalSearch)
            XCTAssertEqual(a.clips.map(\.id), [section == AppModel.deviceSection("b") ? remote : local])
            a.searchCurrentSection(false)
            XCTAssertEqual(a.query, "needle")
            XCTAssertEqual(a.filter.source, "Test")
            XCTAssertEqual(Set(a.clips.map(\.id)), [local, remote])
        }
        a.query = ""; a.section = "История"; XCTAssertEqual(a.clips.map(\.id),[local])
        a.section = AppModel.deviceSection("b"); XCTAssertEqual(a.clips.map(\.id),[remote])
        b.change(.delete,clip:remote); await b.synchronize(); await a.synchronize()
        a.query = "needle"; XCTAssertEqual(a.clips.map(\.id),[local])
    }
    @MainActor func testLargeSearchNeverPastesResultsFromAnOlderQueryOrRevision() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: .withUniqueName(), deviceID: "search-test")
        let target = UUID()
        let count = ProcessInfo.processInfo.environment["LENTA_LARGE_SEARCH_QA"] == "1" ? 50_000 : 256
        for index in 0..<count {
            let content = ClipContent(kind: .text, text: index == count - 1 ? "latest target" : "earlier input",
                                      source: "Fixture", deviceName: "Mac", fingerprint: String(index))
            XCTAssertTrue(model.change(.insert(content), clip: index == count - 1 ? target : UUID()))
        }
        let inputStart = DispatchTime.now().uptimeNanoseconds
        model.query = "earlier"
        model.query = "latest"
        XCTAssertTrue(model.searching)
        XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
        let inputMS = Double(DispatchTime.now().uptimeNanoseconds - inputStart) / 1_000_000
        let deadline = Date().addingTimeInterval(30)
        while model.searching && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(model.clips.map(\.id), [target])
        XCTAssertEqual(model.selected, target)
        let resultMS = Double(DispatchTime.now().uptimeNanoseconds - inputStart) / 1_000_000
        if count == 50_000 { print("LENTA_SEARCH_QA records=50000 two_query_setters_ms=\(inputMS) latest_result_ms=\(resultMS)") }
        XCTAssertTrue(model.change(.delete, clip: target))
        XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
        model.query = ""
        XCTAssertFalse(model.searching)
        XCTAssertEqual(model.clips.count, count - 1)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(model.clips.count, count - 1)
    }

    @MainActor func testSidebarWidthIsBoundedPersistsAndSurvivesCollapse() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let old = UserDefaults.standard.object(forKey:"sidebar.width"), collapsed = UserDefaults.standard.object(forKey:"sidebar.collapsed")
        defer { try? FileManager.default.removeItem(at:root); UserDefaults.standard.set(old,forKey:"sidebar.width"); UserDefaults.standard.set(collapsed,forKey:"sidebar.collapsed") }
        let model = AppModel(testDirectory:root)
        model.setSidebarWidth(275); model.sidebarCollapsed = true; model.sidebarCollapsed = false
        XCTAssertEqual(model.sidebarWidth,275)
        XCTAssertEqual(AppModel(testDirectory:root).sidebarWidth,275)
        model.setSidebarWidth(10000); XCTAssertEqual(model.sidebarWidth,360)
        model.setSidebarWidth(1); XCTAssertEqual(model.sidebarWidth,176)
        model.setSidebarWidth(.nan); XCTAssertEqual(model.sidebarWidth,216)
    }

    @MainActor func testSidebarDoubleClickResetSurvivesDragAndMouseUp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = UserDefaults.standard
        let oldWidth = defaults.object(forKey: "sidebar.width")
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.set(oldWidth, forKey: "sidebar.width")
        }
        let model = AppModel(testDirectory: root, pasteboard: .withUniqueName())
        model.setSidebarWidth(300)
        let edge = SidebarResizeEdge()
        edge.model = model

        func mouse(_ type: NSEvent.EventType, clicks: Int) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [],
                                            timestamp: 0, windowNumber: 0, context: nil,
                                            eventNumber: 0, clickCount: clicks, pressure: 1))
        }

        edge.mouseDown(with: try mouse(.leftMouseDown, clicks: 1))
        edge.mouseUp(with: try mouse(.leftMouseUp, clicks: 1))
        edge.mouseDown(with: try mouse(.leftMouseDown, clicks: 2))
        XCTAssertEqual(model.sidebarWidth, 216)

        edge.mouseDragged(with: try mouse(.leftMouseDragged, clicks: 2))
        edge.mouseUp(with: try mouse(.leftMouseUp, clicks: 2))

        XCTAssertEqual(model.sidebarWidth, 216)
        XCTAssertEqual(AppModel(testDirectory: root, pasteboard: .withUniqueName()).sidebarWidth, 216)
    }
}
