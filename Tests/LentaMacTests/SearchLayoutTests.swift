import AppKit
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
        XCTAssertNil(model.layoutAlternative)
        XCTAssertEqual(model.effectiveSearchQuery, "")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(Set(model.clips.map(\.id)), expected[1])

        model.openSection(first.destination)
        for _ in 0..<500 where model.searching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.searching)
        XCTAssertEqual(Set(model.clips.map(\.id)), expected[0])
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
            let results = try AppModel.matchingRule(.cold(replica), rule: compiled, now: now)
            print("Domain + week, \(count) clips, \(results.count) results in \(start.duration(to: clock.now))")
            XCTAssertEqual(Set(results.map(\.id)), expected)
        }
    }

}
