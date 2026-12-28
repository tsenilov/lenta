import Foundation
import XCTest
@testable import Lenta

final class LocalOCRFallbackTests: XCTestCase {
    @MainActor func testProvisionalTextExpiresAtReopenWithoutDiscardingConfirmedResults() throws {
        let store = MemorySecretStore()
        let old = UUID(), fresh = UUID(), confirmed = UUID()
        let entries = [
            old: LocalTextIndex.Entry(fingerprint: "a", text: "partial", formatVersion: 2, retryAfter: .distantPast),
            fresh: LocalTextIndex.Entry(fingerprint: "b", text: "recent", formatVersion: 2, retryAfter: .distantFuture),
            confirmed: LocalTextIndex.Entry(fingerprint: "c", text: "точный", formatVersion: 2)
        ]
        try store.set(JSONEncoder().encode(entries), account: "ocr-index")
        let reopened = LocalTextIndex(store: store)
        XCTAssertNil(reopened.entries[old])
        XCTAssertEqual(reopened.entries[fresh]?.text, "recent")
        XCTAssertEqual(reopened.entries[confirmed]?.text, "точный")
    }

    func testAccurateTextAndConfirmedBlankTakePriority() async throws {
        for expected in ["Точный текст", ""] {
            let text = try await LocalOCR.preferAccurate({ expected }, fallback: {
                XCTFail("No fallback after success")
                return "fast"
            })
            XCTAssertEqual(text, expected)
        }
    }

    func testFallbackAfterFailureNeverConfirmsAnEmptyIndexEntry() async throws {
        let text = try await LocalOCR.preferAccurate({ throw LocalOCR.Failure.unavailable }, fallback: { "fast" })
        XCTAssertEqual(text, "fast")
        for blank in ["", " \n"] {
            do {
                _ = try await LocalOCR.preferAccurate({ throw LocalOCR.Failure.unavailable }, fallback: { blank })
                XCTFail("Keep the image retryable")
            } catch LocalOCR.Failure.unavailable {}
        }
        do {
            _ = try await LocalOCR.preferAccurate({ throw LocalOCR.Failure.unavailable }, fallback: { throw LocalOCR.Failure.busy })
            XCTFail("Both requests failed")
        } catch LocalOCR.Failure.busy {}
    }

    func testTimeoutLeavesStalledWorkerOccupiedAndDoesNotQueueMoreRequests() async throws {
        let worker = LocalOCR.Worker()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let cancelled = expectation(description: "Old request cancelled")
        let text = try await LocalOCR.preferAccurate({
            try await worker.run(timeout: .milliseconds(50), cancel: { cancelled.fulfill() }) {
                _ = release.wait(timeout: .now() + 3)
                return "late"
            }
        }, fallback: { "fast" })
        XCTAssertEqual(text, "fast")
        do {
            _ = try await worker.run(cancel: {}) { XCTFail("No queued work"); return "" }
            XCTFail("Expected busy worker")
        } catch LocalOCR.Failure.busy {}
        await fulfillment(of: [cancelled], timeout: 1)
    }

    func testCancellationNeverStartsFallback() async throws {
        let worker = LocalOCR.Worker()
        let started = expectation(description: "Started")
        let cancelled = expectation(description: "Cancelled")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let work = Task {
            try await LocalOCR.preferAccurate({
                try await worker.run(cancel: { cancelled.fulfill() }) {
                    started.fulfill()
                    _ = release.wait(timeout: .now() + 3)
                    return "late"
                }
            }, fallback: { XCTFail("Cancelled work must not start CPU recognition"); return "fast" })
        }
        await fulfillment(of: [started], timeout: 1)
        work.cancel()
        do { _ = try await work.value; XCTFail("Cancelled result") }
        catch is CancellationError {}
        await fulfillment(of: [cancelled], timeout: 1)
    }
}
