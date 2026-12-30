import AppKit
import os
import XCTest
import LentaCore
@testable import Lenta

final class SearchLayoutTests: XCTestCase {
    func testPhysicalKeyboardAlternatives() {
        XCTAssertEqual(SearchLayout.alternative(for: "GHBDTN"), "привет")
        XCTAssertEqual(SearchLayout.alternative(for: "руддщ цщкдв"), "hello world")
        XCTAssertEqual(SearchLayout.alternative(for: "ghbdtn vbh"), "привет мир")
        for value in ["", "ab", "aбc", "example.org", "https://example", "abc123", "hello!", String(repeating: "a", count: 129)] {
            XCTAssertNil(SearchLayout.alternative(for: value), value)
        }
    }

    @MainActor func testFallbackPreservesQueryAndSavedRules() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "layout", updateChannelEnabled: false)
        func add(_ text: String) -> UUID {
            let id = UUID()
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: text, source: "Test", deviceName: "Mac",
                fingerprint: id.uuidString)), clip: id))
            return id
        }
        let russian = add("привет")
        let english = add("hello world")
        model.query = "GHBDTN"
        XCTAssertEqual(model.clips.map(\.id), [russian])
        XCTAssertEqual(model.layoutAlternative, "привет")
        XCTAssertEqual(model.effectiveSearchQuery, "привет")
        XCTAssertEqual(model.query, "GHBDTN")

        model.query = "руддщ цщкдв"
        XCTAssertEqual(model.clips.map(\.id), [english])
        XCTAssertEqual(model.layoutAlternative, "hello world")
        XCTAssertEqual(model.effectiveSearchQuery, "hello world")
        XCTAssertEqual(model.query, "руддщ цщкдв")

        let literal = add("GHBDTN")
        model.query = "GHBDTN"
        XCTAssertEqual(model.clips.map(\.id), [literal])
        XCTAssertNil(model.layoutAlternative)
        XCTAssertEqual(model.effectiveSearchQuery, "GHBDTN")

        let rule = SmartCollection(name: "Saved", query: "руддщ цщкдв", filter: ClipFilter())
        try model.saveRule(rule)
        model.openSection(rule.destination)
        model.query = ""
        XCTAssertTrue(model.clips.isEmpty)
        XCTAssertNil(model.layoutAlternative)
        XCTAssertEqual(model.effectiveSearchQuery, rule.query)
        XCTAssertEqual(model.smartCollections, [rule])
        model.query = "GHBDTN"
        XCTAssertTrue(model.clips.isEmpty)
        XCTAssertNil(model.layoutAlternative)
        XCTAssertEqual(model.query, "GHBDTN")
        XCTAssertEqual(model.smartCollections, [rule])
    }

    @MainActor func testLastLiteralExpiringRevealsAlternativeWithoutSelectingIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "expiry",
                             updateChannelEnabled: false, testClipboardAccess: { true })
        func add(_ text: String, at date: Date = Date()) -> UUID {
            let id = UUID()
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: text, source: "Fixture",
                deviceName: "Mac", copiedAt: date, fingerprint: id.uuidString)), clip: id))
            return id
        }
        func settle() async throws {
            for _ in 0..<300 where model.searching { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(model.searching)
        }
        // Force the background path, which initially skips the alternative.
        _ = add(String(repeating: "x", count: 520 * 1024))
        let alternate = add("привет")
        let deadline = Date().addingTimeInterval(2)
        let literal = add("ghbdtn", at: deadline.addingTimeInterval(-86400))
        model.filter.period = .day
        model.query = "ghbdtn"
        XCTAssertTrue(model.searching)
        try await settle()
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [literal])
        try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow) + 0.05))
        model.refreshTimedSearch()
        try await settle()
        XCTAssertEqual(model.clips.map(\.id), [alternate])
        XCTAssertEqual(model.layoutAlternative, "привет")
        XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
        model.selectCard(alternate)
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [alternate])
        await model.prepareForTermination()
    }

    @MainActor func testLayoutReplacementRequiresAnotherSelectionInMainPanel() async throws {
        for background in [false, true] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let board = NSPasteboard.withUniqueName()
            defer {
                board.releaseGlobally()
                try? FileManager.default.removeItem(at: directory)
            }
            let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "layout", updateChannelEnabled: false)
            @MainActor func add(_ text: String) -> UUID {
                let id = UUID()
                XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: text, source: "Fixture",
                    deviceName: "Mac", fingerprint: id.uuidString)), clip: id))
                return id
            }
            @MainActor func settle() async throws {
                for _ in 0..<300 where model.searching { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertFalse(model.searching)
            }
            if background { for _ in 0..<255 { _ = add("unrelated") } }
            let converted = add("привет")
            var filter = ClipFilter()
            filter.period = .week
            try model.saveRule(SmartCollection(name: "Weekly", query: "", filter: filter))
            model.query = "ghbdtn"
            XCTAssertEqual(model.searching, background)
            try await settle()
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [converted])

            model.markAll()
            model.refreshTimedSearch()
            XCTAssertEqual(model.marked, [converted])
            try await settle()
            XCTAssertEqual(model.marked, [converted])
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [converted])
            XCTAssertTrue(model.cancelMarkedSelection())

            let literal = add("ghbdtn")
            try await settle()
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            XCTAssertNil(model.focusedClip)
            XCTAssertEqual(model.clips.map(\.id), [literal])
            _ = add("unrelated")
            try await settle()
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            model.selectCard(literal)
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [literal])

            XCTAssertTrue(model.change(.delete, clip: literal))
            try await settle()
            XCTAssertEqual(model.clips.map(\.id), [converted])
            XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
            model.query = "привет"
            try await settle()
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [converted])
        }
    }

    @MainActor func testLateLiteralOCRDropsConvertedMarksWithoutAutoPasting() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let previous = UserDefaults.standard.object(forKey: "search.ocr.enabled")
        let index = LocalTextIndex(store: MemorySecretStore(), recognize: { _ in "ghbdtn" }, isLowPower: { false })
        defer {
            index.enabled = false
            UserDefaults.standard.set(previous, forKey: "search.ocr.enabled")
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "layout",
                             testTextIndex: index, updateChannelEnabled: false)
        let image = UUID(), converted = UUID()
        XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: "привет", source: "Fixture",
            deviceName: "Mac", fingerprint: "converted")), clip: converted))
        XCTAssertTrue(model.change(.insert(ClipContent(kind: .image, text: "scan", source: "Fixture",
            deviceName: "Mac", fingerprint: "scan", representations: ["public.png": Data([1])])), clip: image))
        index.enabled = true
        index.schedule(model.library.visible)
        model.query = "ghbdtn"
        model.markAll()
        XCTAssertEqual(model.marked, [converted])
        for _ in 0..<300 where index.entries[image] == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.clips.map(\.id), [image])
        XCTAssertTrue(model.marked.isEmpty)
        XCTAssertNil(model.selected)
        XCTAssertNil(model.focusedClip)
        XCTAssertTrue(model.clipsForSelectedPaste.isEmpty)
        model.focusCard(image)
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [image])
    }

    @MainActor func testDomainAndWeekSearchWithoutTextAndRuleSwitch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "domain-search", updateChannelEnabled: false)
        let now = Date()
        var expected = [Set<UUID>(), Set<UUID>()]
        for index in 0..<300 {
            let id = UUID(), domain = index % 2
            let url = "https://\(domain == 0 ? "first.example" : "second.example")/\(index)"
            let recent = index % 3 != 0
            let content = ClipContent(kind: .link, text: url, source: "Browser", deviceName: "Mac",
                copiedAt: now.addingTimeInterval(recent ? -86400 : -86400 * 8),
                fingerprint: id.uuidString, representations: ["public.url": Data(url.utf8)])
            XCTAssertTrue(model.change(.insert(content), clip: id))
            if recent { expected[domain].insert(id) }
        }
        var filter = ClipFilter()
        filter.period = .week
        var first = SmartCollection(name: "First", query: "", filter: filter)
        first.conditions.domains = "first.example"
        var second = SmartCollection(name: "Second", query: "", filter: filter)
        second.conditions.domains = "second.example"
        try model.saveRule(first)
        try model.saveRule(second)
        model.openSection(first.destination)
        XCTAssertTrue(model.searching)
        model.openSection(second.destination)
        XCTAssertTrue(model.searching)
        XCTAssertTrue(model.clips.isEmpty)
        for _ in 0..<500 where model.searching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.searching)
        XCTAssertEqual(Set(model.clips.map(\.id)), expected[1])
        model.setDisplaySleeping(true)
        for _ in 0..<4 {
            model.refreshTimedSearch()
            XCTAssertFalse(model.searching)
        }
        model.setDisplaySleeping(false)
        XCTAssertFalse(model.searching)
        model.refreshTimedSearch()
        XCTAssertFalse(model.searching)
        model.filter.period = .day
        model.refreshTimedSearch()
        XCTAssertFalse(model.searching)
        XCTAssertTrue(model.clips.isEmpty)
        model.filter.period = .all
        XCTAssertEqual(Set(model.clips.map(\.id)), expected[1])
        XCTAssertNil(model.layoutAlternative)
        XCTAssertEqual(model.effectiveSearchQuery, "")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(Set(model.clips.map(\.id)), expected[1])

        model.openSection(first.destination)
        for _ in 0..<500 where model.searching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.searching)
        XCTAssertEqual(Set(model.clips.map(\.id)), expected[0])

        // An insertion invalidates the previously distant expiry. If that
        // new link expires during display sleep, wake must rebuild the rule.
        let id = UUID()
        let deadline = Date().addingTimeInterval(2)
        let url = "https://first.example/short"
        let content = ClipContent(kind: .link, text: url, source: "Browser", deviceName: "Mac",
            copiedAt: deadline.addingTimeInterval(-7 * 86400), fingerprint: id.uuidString,
            representations: ["public.url": Data(url.utf8)])
        XCTAssertTrue(model.change(.insert(content), clip: id))
        for _ in 0..<500 where model.searching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(Set(model.clips.map(\.id)), expected[0].union([id]))
        model.setDisplaySleeping(true)
        try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow) + 0.05))
        model.refreshTimedSearch()
        XCTAssertFalse(model.searching)
        model.setDisplaySleeping(false)
        XCTAssertTrue(model.searching)
        for _ in 0..<500 where model.searching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.searching)
        XCTAssertEqual(Set(model.clips.map(\.id)), expected[0])
        await model.prepareForTermination()
    }

    @MainActor func testOutOfScopeLiteralDoesNotHideConvertedResults() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "test", updateChannelEnabled: false)
        func add(_ text: String, _ app: String) -> UUID {
            let id = UUID()
            XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: text, source: app,
                deviceName: "Mac", fingerprint: id.uuidString)), clip: id))
            return id
        }
        let exact = add("ghbdtn", "Mail")
        let converted = add("привет", "Notes")
        var saved = SmartCollection(name: "Writing", query: "", filter: .init())
        saved.conditions.sources = ["Notes"]
        try model.saveRule(saved)
        model.query = "ghbdtn"
        XCTAssertEqual(model.clips.map(\.id), [converted])
        model.openSection("История")
        for _ in 0..<260 { _ = add("other", "Notes") }
        for destination in [saved.destination, "История"] {
            model.openSection(destination)
            model.query = "ghbdtn"
            if destination == "История" { model.filter.source = "Notes" }
            for _ in 0..<300 where model.searching { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(model.clips.map(\.id), [converted])
            XCTAssertEqual(model.layoutAlternative, "привет")
        }
        model.filter = .init()
        XCTAssertEqual(model.clips.map(\.id), [exact])
        XCTAssertNil(model.layoutAlternative)
    }

    @MainActor func testSwitchingBetweenGlobalAndFavoriteSearchKeepsHitsInTheRightScope() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "scope-cache", updateChannelEnabled: false)
        var ids: [UUID] = []
        for number in 0...256 {
            let id = UUID(), text = "Scoped result \(number)"
            let content = ClipContent(kind: .text, text: text, source: "Fixture", deviceName: "Test",
                copiedAt: Date(timeIntervalSince1970: Double(number)), fingerprint: text)
            XCTAssertTrue(model.change(.insert(content), clip: id))
            ids.append(id)
        }
        XCTAssertTrue(model.change(.favorite(true), clip: ids[0]))
        model.openSection("Избранное")
        XCTAssertEqual(model.library.visible.count, ids.count)
        model.query = "Scoped result"
        for favoritesOnly in [false, true, false, true] {
            model.searchCurrentSection(favoritesOnly)
            for _ in 0..<300 where model.searching { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(model.searching)
            XCTAssertEqual(model.clips.map(\.id), favoritesOnly ? [ids[0]] : Array(ids.reversed()))
        }
    }

    @MainActor func testDomainRuleExpiringDuringScanRetriesBeforeCompletion() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "expiry", updateChannelEnabled: false)
        let start = Date()
        let survivor = UUID()
        // Reach the background search threshold with two matching links.
        for index in 0..<256 {
            let id = index == 1 ? survivor : UUID()
            let host = index < 2 ? "example.org" : "other.example"
            let content = ClipContent(kind: .link, text: "https://\(host)/\(index)", source: "Browser",
                deviceName: "Mac", copiedAt: index == 0 ? start.addingTimeInterval(-86400 + 10) : start,
                fingerprint: id.uuidString)
            XCTAssertTrue(model.change(.insert(content), clip: id))
        }

        // Advance past the first link's deadline between the worker taking
        // its snapshot and the main actor accepting the results.
        let reads = OSAllocatedUnfairLock(initialState: 0)
        model.searchNow = {
            reads.withLock { count in
                count += 1
                return count == 1 ? start : start.addingTimeInterval(20)
            }
        }
        var filter = ClipFilter()
        filter.period = .day
        var rule = SmartCollection(name: "Today", query: "", filter: filter)
        rule.conditions.domains = "example.org"
        try model.saveRule(rule)
        XCTAssertTrue(model.searching)
        let finished = expectation(description: "First completed result excludes the expired link")
        let observation = model.$searching.sink { if !$0 { finished.fulfill() } }
        await fulfillment(of: [finished], timeout: 5)
        observation.cancel()
        XCTAssertFalse(model.searching)
        XCTAssertEqual(model.clips.map(\.id), [survivor])
        XCTAssertEqual(reads.withLock { $0 }, 4) // Two scans, each checked again at completion.
        await model.prepareForTermination()
    }

    func testRuleValidityTracksOnlyFutureExpirationsAndRejectsClockRollback() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var filter = ClipFilter()
        filter.period = .day
        var rule = SmartCollection(name: "Recent", query: "", filter: filter)
        rule.conditions.domains = "example.org"
        var replica = Replica(device: "memory")
        for (domain, seconds) in [("example.org", -70), ("other.example", 2),
                                  ("example.org", 30), ("example.org", 20)] {
            let url = "https://" + domain + "/" + String(seconds)
            let content = ClipContent(kind: .link, text: url, source: "Browser", deviceName: "Mac",
                copiedAt: now.addingTimeInterval(Double(seconds) - 86400), fingerprint: url,
                representations: ["public.url": Data(url.utf8)])
            replica.make(.insert(content), clipID: UUID())
        }
        for input in [HistorySearchIndex.Input.cold(replica), .ordered(replica.visible)] {
            rule.conditions.any = false
            let initial = try AppModel.matchingRule(input, rule: rule.smartFilter, now: now)
            XCTAssertEqual(initial.clips.count, 2)
            XCTAssertEqual(initial.validity, now...now.addingTimeInterval(20))
            XCTAssertFalse(initial.validity.contains(now.addingTimeInterval(-1)))
            let later = try AppModel.matchingRule(input, rule: rule.smartFilter, now: now.addingTimeInterval(21))
            XCTAssertEqual(later.clips.count, 1)
            XCTAssertEqual(later.validity.upperBound, now.addingTimeInterval(30))
            rule.conditions.any = true
            let union = try AppModel.matchingRule(input, rule: rule.smartFilter, now: now)
            XCTAssertEqual(union.clips.count, 4)
            XCTAssertEqual(union.validity.upperBound, now.addingTimeInterval(2))
            let expired = try AppModel.matchingRule(input, rule: rule.smartFilter, now: now.addingTimeInterval(35))
            XCTAssertEqual(expired.clips.count, 3)
            XCTAssertEqual(expired.validity.upperBound, .distantFuture)
        }
    }

    func testDomainAndWeekPerformanceInMemory() throws {
        guard ProcessInfo.processInfo.environment["LENTA_MEASURE_DOMAIN_SEARCH"] == "1" else {
            throw XCTSkip("Set LENTA_MEASURE_DOMAIN_SEARCH=1 to measure large histories")
        }
        let now = Date()
        var filter = ClipFilter()
        filter.period = .week
        var rule = SmartCollection(name: "Weekly", query: "", filter: filter)
        rule.conditions.domains = "example.org"
        let compiled = rule.smartFilter
        let clock = ContinuousClock()
        for count in [12_000, 50_000] {
            var replica = Replica(device: "memory")
            var expected = Set<UUID>()
            for index in 0..<count {
                let id = UUID()
                let host = index.isMultiple(of: 2) ? "docs.example.org" : "other.example"
                let recent = index % 3 != 0
                let url = "https://\(host)/\(index)"
                let content = ClipContent(kind: .link, text: url, source: "Browser", deviceName: "Mac",
                    copiedAt: now.addingTimeInterval(recent ? -86400 : -86400 * 8),
                    fingerprint: id.uuidString, representations: ["public.url": Data(url.utf8)])
                replica.make(.insert(content), clipID: id)
                if recent && index.isMultiple(of: 2) { expected.insert(id) }
            }
            let start = clock.now
            let results = try AppModel.matchingRule(.cold(replica), rule: compiled, now: now).clips
            print("Domain + week, \(count) clips, \(results.count) results in \(start.duration(to: clock.now))")
            XCTAssertEqual(Set(results.map(\.id)), expected)
        }
    }

}
