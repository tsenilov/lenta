import Foundation
import XCTest
import LentaCore
@testable import Lenta

final class QuickSearchSessionTests: XCTestCase {
    private func request(_ term: String, revision: Int = 1, generation: UUID? = nil) -> QuickSearch.Request {
        .init(term: term, scope: .all, rule: nil, available: true, revision: revision, indexGeneration: generation)
    }

    private func clip(_ text: String, kind: ClipKind = .text) -> Clip {
        var replica = Replica(device: "test")
        let id = UUID()
        replica.make(.insert(.init(kind: kind, text: text, source: "Editor", deviceName: "Mac",
                                   fingerprint: id.uuidString)), clipID: id)
        return replica.clips[id]!
    }

    func testHistoryEditReorderingAndCancelledInput() async {
        let session = QuickSearch.Session()
        let first = clip("report")
        var replica = Replica(device: "test")
        let id = UUID()
        replica.make(.insert(.init(kind: .text, text: "notes", source: "Editor", deviceName: "Mac",
                                   fingerprint: "notes")), clipID: id)
        let second = replica.clips[id]!
        let input = request("report")
        let initial = await session.results([first, second], request: input, entries: [:])
        XCTAssertEqual(initial.rows.map(\.id), [first.id])
        let reordered = await session.results([second, first], request: input, entries: [:])
        XCTAssertEqual(reordered.rows.map(\.id), [first.id])
        replica.make(.title("report"), clipID: id)
        let edited = [replica.clips[id]!, first]
        let current = request("report", revision: 2)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await session.results(edited, request: current, entries: [:])
        }.value
        XCTAssertTrue(cancelled.rows.isEmpty)
        let refreshed = await session.results(edited, request: current, entries: [:])
        XCTAssertEqual(refreshed.rows.map(\.id), [id, first.id])
    }

    func testLateOCRReplacesLayoutSuggestionAndDoesNotSurviveReset() async {
        let session = QuickSearch.Session()
        let image = clip("scan", kind: .image), suggested = clip("привет")
        let records = [suggested, image]
        let input = request("ghbdtn", generation: UUID())
        let before = await session.results(records, request: input, entries: [:])
        XCTAssertEqual(before.variant, "привет")
        let entries = [image.id: LocalTextIndex.Entry(fingerprint: image.id.uuidString,
                                                      text: input.term, formatVersion: 2)]
        let updated = await session.results(records, request: input, entries: entries)
        XCTAssertNil(updated.variant)
        XCTAssertEqual(updated.rows.map(\.id), [image.id])
        let disabled = await session.results(records, request: request(input.term), entries: entries)
        XCTAssertEqual(disabled.rows.map(\.id), [suggested.id])
        let cleared = await session.results(records, request: request(input.term, generation: UUID()), entries: [:])
        XCTAssertEqual(cleared.variant, "привет")
    }

    func testCacheBoundAndOverflow() throws {
        guard let filter = HistorySearchIndex.CandidateFilter(query: "report", rule: "") else {
            throw XCTSkip("Locale does not support trigram filtering")
        }
        var cache = HistorySearchIndex.CandidateCache(limit: 2)
        for offset in 0..<4 {
            XCTAssertTrue(cache.permits(clip("report"), at: offset, primary: filter,
                                        alternate: nil, recognized: { _ in nil }).primary)
        }
        XCTAssertEqual(cache.slotCount, 2)
        var sparse = HistorySearchIndex.CandidateCache(limit: 4)
        let item = clip("report")
        for offset in [3, 0, 4, 1, 3] {
            XCTAssertTrue(sparse.permits(item, at: offset, primary: filter,
                                         alternate: nil, recognized: { _ in nil }).primary)
            XCTAssertEqual(sparse.slotCount, 4)
        }
    }

    // LENTA_QUICK_SEARCH_BENCHMARK=1 swift test -c release --filter QuickSearchSessionTests/testTypingBenchmark
    func testTypingBenchmark() async throws {
        guard ProcessInfo.processInfo.environment["LENTA_QUICK_SEARCH_BENCHMARK"] == "1" else {
            throw XCTSkip("Opt-in release benchmark")
        }
        guard HistorySearchIndex.CandidateFilter(query: "inv", rule: "") != nil else {
            throw XCTSkip("Locale does not support trigram filtering")
        }
        let clock = ContinuousClock()
        let sessionFirst = ProcessInfo.processInfo.environment["LENTA_SEARCH_SESSION_FIRST"] == "1"
        for (count, useOCR) in [(10_000, false), (50_000, false), (100_000, false), (10_000, true)] {
            let generation = useOCR ? UUID() : nil
            var entries = [UUID: LocalTextIndex.Entry]()
            let records = (0..<count).map { offset -> Clip in
                let text = "Quarterly report for department \(offset) with detailed expenses and notes " +
                    (offset % 2500 == 0 ? "invoice" : "summary")
                guard useOCR, offset.isMultiple(of: 4) else { return clip(text) }
                let image = clip("scan", kind: .image)
                entries[image.id] = .init(fingerprint: image.id.uuidString, text: text, formatVersion: 2)
                return image
            }
            let session = QuickSearch.Session()
            for term in ["inv", "invo", "invoi", "invoic", "invoice"] {
                let input = request(term, generation: generation)
                let start = clock.now
                let first = sessionFirst
                    ? await session.results(records, request: input, entries: entries)
                    : await QuickSearch.results(records, request: input, entries: entries)
                let middle = clock.now
                let second = sessionFirst
                    ? await QuickSearch.results(records, request: input, entries: entries)
                    : await session.results(records, request: input, entries: entries)
                let end = clock.now
                XCTAssertEqual(first.rows.map(\.id), second.rows.map(\.id))
                XCTAssertEqual(first.variant, second.variant)
                XCTAssertEqual(first.rows.count, count / 2500)
                let direct = sessionFirst ? end - middle : middle - start
                let cached = sessionFirst ? middle - start : end - middle
                print("QuickSearch n=\(count) ocr=\(useOCR) term=\(term) uncached=\(direct) session=\(cached)")
            }
        }
    }
}
