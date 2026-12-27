import AppKit
import XCTest
import LentaCore
@testable import Lenta

/// Run the same file in both release checkouts with LENTA_MEASURE_IMAGE_NOTICE=1.
final class ImageSearchNoticePerformanceTests: XCTestCase {
    @MainActor func testRepeatedNoticeInEmptyFavorites() async throws {
        guard ProcessInfo.processInfo.environment["LENTA_MEASURE_IMAGE_NOTICE"] == "1" else {
            throw XCTSkip("Set LENTA_MEASURE_IMAGE_NOTICE=1 for the pending OCR benchmark")
        }

        // A regular file in place of Local selects the app's MemoryJournal fallback.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("Local"))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let defaults = UserDefaults.standard
        let previousOCR = defaults.object(forKey: "search.ocr.enabled")
        let previousPanel = defaults.object(forKey: "panelPercent")
        defer {
            defaults.set(previousOCR, forKey: "search.ocr.enabled")
            defaults.set(previousPanel, forKey: "panelPercent")
        }
        defaults.set(false, forKey: "search.ocr.enabled")
        let index = LocalTextIndex(store: MemorySecretStore(), recognize: { _ in
            XCTFail("The benchmark must not recognize images")
            return ""
        }, isLowPower: { true })
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "notice-fixture",
                             testTextIndex: index, updateChannelEnabled: false)
        guard model.temporaryStorage else { return XCTFail("Expected an in-memory history") }
        defer {
            model.query = ""
            index.enabled = false
        }

        // One byte identifies an image representation. No PNG generation or decoding.
        let count = 10_000
        let now = Date()
        for i in 0..<count {
            let item = ClipContent(kind: .image, text: "Scan", source: "Fixture", deviceName: "Mac",
                                   copiedAt: now.addingTimeInterval(-Double(i)), fingerprint: "fixture-\(i)",
                                   representations: ["public.png": Data([1])])
            guard model.change(.insert(item), clip: UUID()) else { return XCTFail("Insert \(i) failed") }
        }
        index.enabled = true
        index.schedule(model.library.visible)
        XCTAssertEqual(index.unindexedImageIDs.count, count)
        XCTAssertTrue(model.library.favorites.isEmpty)
        model.openSection("Избранное")
        model.query = "needle"
        XCTAssertNotNil(model.incompleteImageSearchNotice)
        model.searchCurrentSection(true)
        XCTAssertEqual(model.sectionSearch, .favorites)
        XCTAssertNil(model.incompleteImageSearchNotice) // Warm the negative result.

        // Stay in a single main-actor turn. Exclude fixture setup, first lookup,
        // XCTest assertions, and background query publication from the timings.
        let clock = ContinuousClock()
        let reads = 100
        var hits = 0
        var samples = [Double]()
        for _ in 0..<5 {
            let start = clock.now
            for _ in 0..<reads {
                if model.incompleteImageSearchNotice != nil { hits += 1 }
            }
            let elapsed = start.duration(to: clock.now).components
            samples.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
        }
        XCTAssertEqual(hits, 0)
        XCTAssertEqual(index.unindexedImageIDs.count, count)
        print("image_notice pending=\(count) reads_per_sample=\(reads) ms=\(samples) median_ms=\(samples.sorted()[2])")
    }
}
