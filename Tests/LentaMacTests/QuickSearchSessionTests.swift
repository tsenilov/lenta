import Darwin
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

    func testCacheAllocatesOnlyVisitedPagesAndClampsLimit() throws {
        guard let filter = HistorySearchIndex.CandidateFilter(query: "report", rule: "") else {
            throw XCTSkip("Locale does not support trigram filtering")
        }
        let item = clip("report")
        var cache = HistorySearchIndex.CandidateCache(limit: .max)
        func visit(_ offset: Int) {
            XCTAssertTrue(cache.permits(item, at: offset, primary: filter,
                                        alternate: nil, recognized: { _ in nil }).primary)
        }
        visit(-1)
        visit(100_000)
        XCTAssertEqual(cache.slotCount, 0)
        for offset in 0..<QuickSearch.limit { visit(offset) }
        XCTAssertLessThanOrEqual(cache.slotCount, 256)
        visit(99_999)
        XCTAssertLessThanOrEqual(cache.slotCount, 512)
        for offset in stride(from: 0, to: 100_000, by: 256) { visit(offset) }
        XCTAssertEqual(cache.slotCount, 100_000)
    }

    func testScopeChangeAfterTruncatedScanAndMixedScriptTail() async {
        let session = QuickSearch.Session()
        let records = (0..<300).map { clip("REPORT \($0)") }
        let tail = clip("Report — отчёт 300")
        let all = records + [tail]
        let input = request("report")
        let first = await session.results(all, request: input, entries: [:])
        XCTAssertEqual(first.rows.map(\.id), records.prefix(QuickSearch.limit).map(\.id))
        let device = QuickSearch.Request(term: "отчёт", scope: .device("test"), rule: nil,
                                         available: true, revision: 1, indexGeneration: nil)
        let scoped = await session.results([tail], request: device, entries: [:])
        XCTAssertEqual(scoped.rows.map(\.id), [tail.id])
        let expanded = await session.results(all, request: request("отчёт"), entries: [:])
        XCTAssertEqual(expanded.rows.map(\.id), [tail.id])
        let again = await session.results(all, request: input, entries: [:])
        XCTAssertEqual(again.rows.map(\.id), first.rows.map(\.id))
    }

    func testWarmSearchStillChecksOtherLayoutAndSparsePages() async {
        let session = QuickSearch.Session()
        let records = (0..<520).map { clip("plain text " + String($0)) }
        let suggested = clip("привет")
        let exact = clip("ghbdtn")
        let first = records + [suggested]
        _ = await session.results(first, request: request("missing"), entries: [:])
        let query = request("ghbdtn")
        let alternate = await session.results(first, request: query, entries: [:])
        XCTAssertEqual(alternate.rows.map(\.id), [suggested.id])
        XCTAssertEqual(alternate.variant, "привет")
        let reordered = [suggested] + records + [exact]
        let literal = await session.results(reordered, request: query, entries: [:])
        XCTAssertEqual(literal.rows.map(\.id), [exact.id])
        XCTAssertNil(literal.variant)
        let short = await session.results(first, request: request("п"), entries: [:])
        let direct = await QuickSearch.results(first, request: request("п"), entries: [:])
        XCTAssertEqual(short.rows.map(\.id), direct.rows.map(\.id))
    }

    func testCachedRejectionRequiresTheSameIDAndAVisitedOffset() throws {
        guard let filter = HistorySearchIndex.CandidateFilter(query: "xyz", rule: "") else {
            throw XCTSkip("Locale does not support trigram filtering")
        }
        let record = clip("ab")
        var cache = HistorySearchIndex.CandidateCache(limit: 520)
        let first = cache.permits(record, at: 519, primary: filter, alternate: nil, recognized: { _ in nil })
        XCTAssertFalse(first.primary)
        XCTAssertTrue(cache.rejectsCached(record.id, at: 519, primary: filter, alternate: nil))
        XCTAssertFalse(cache.rejectsCached(UUID(), at: 519, primary: filter, alternate: nil))
        for index in [-1, 0, 256, 518, 520, .max] {
            XCTAssertFalse(cache.rejectsCached(record.id, at: index, primary: filter, alternate: nil))
        }
    }

    private func footprintMiB() throws -> Double {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) { buffer in
            buffer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        guard status == 0 else { throw POSIXError(.EIO) }
        return Double(info.ri_phys_footprint) / 1_048_576
    }

    func testLatencyDistribution() async throws {
        guard ProcessInfo.processInfo.environment["LENTA_QUICK_SEARCH_BENCHMARK"] == "1" else {
            throw XCTSkip("Opt-in release benchmark")
        }
        guard HistorySearchIndex.CandidateFilter(query: "inv", rule: "") != nil else {
            throw XCTSkip("Locale does not support trigram filtering")
        }
        let clock = ContinuousClock()
        func milliseconds(_ duration: Duration) -> Double {
            let parts = duration.components
            return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
        }
        func distribution(_ samples: [Double]) -> String {
            let sorted = samples.sorted()
            func percentile(_ p: Double) -> Double { sorted[Int(ceil(p * Double(sorted.count))) - 1] }
            return String(format: "p50=%.3f p95=%.3f", percentile(0.5), percentile(0.95))
        }
        let records = (0..<100_000).map { offset in
            clip("Quarterly report for department \(offset) with detailed expenses and notes " +
                (offset.isMultiple(of: 2500) ? "invoice" : "summary"))
        }
        for (prefix, expected) in [("rep", 100), ("inv", 40)] {
            let input = request(prefix)
            let next = request(prefix + "o")
            var direct = [Double](), cold = [Double](), warm = [Double]()
            var before = [Double](), after = [Double]()
            for iteration in 0..<20 {
                let session = QuickSearch.Session()
                // Alternate order to distribute allocator and CPU warm-up effects.
                func baseline() async -> [UUID] {
                    let start = clock.now
                    let result = await QuickSearch.results(records, request: input, entries: [:])
                    direct.append(milliseconds(clock.now - start))
                    return result.rows.map(\.id)
                }
                let directFirst = iteration.isMultiple(of: 2)
                var ids = directFirst ? await baseline() : []
                before.append(try footprintMiB())
                let start = clock.now
                let first = await session.results(records, request: input, entries: [:])
                cold.append(milliseconds(clock.now - start))
                after.append(try footprintMiB())
                let middle = clock.now
                let second = await session.results(records, request: next, entries: [:])
                warm.append(milliseconds(clock.now - middle))
                if !directFirst { ids = await baseline() }
                XCTAssertEqual(ids.count, expected)
                XCTAssertEqual(first.rows.map(\.id), ids)
                XCTAssertEqual(second.rows.map(\.id), ids)
            }
            print("QuickSearch n=\(records.count) term=\(prefix) samples=\(cold.count) " +
                  "direct_ms[\(distribution(direct))] cold_ms[\(distribution(cold))] " +
                  "warm_ms[\(distribution(warm))] footprint_before_MiB[\(distribution(before))] " +
                  "footprint_after_MiB[\(distribution(after))] first_delta_MiB=\(after[0] - before[0])")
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
