import XCTest
import LentaCore
@testable import Lenta

final class OCRImageDecodeTests: XCTestCase {
    private actor Recognizer {
        private(set) var calls: [[Data]] = []

        func recognize(_ images: [Data]) async throws -> String {
            calls.append(images)
            if images == [Data([3])] { return "" } // Successful OCR without text.
            return try await LocalOCR.recognize(images)
        }
    }

    private func imageClip(_ data: Data, fingerprint: String) throws -> Clip {
        var replica = Replica(device: "fixture")
        let id = UUID()
        let content = ClipContent(kind: .image, text: "Image", source: "Test", deviceName: "Mac",
                                  fingerprint: fingerprint, representations: ["public.png": data])
        replica.make(.insert(content), clipID: id)
        return try XCTUnwrap(replica.clips[id])
    }

    @MainActor private func waitForDrain(_ index: LocalTextIndex) async throws {
        for _ in 0..<150 {
            let count = String(index.entries.count)
            if index.status == L10n.tr("В индексе: {0} изображений", arguments: [count]) { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("OCR queue did not drain")
    }

    @MainActor func testDecodeFailureRetriesAfterReopenWhileSuccessfulBlankStaysCached() async throws {
        let preference = "search.ocr.enabled"
        let saved = UserDefaults.standard.object(forKey: preference)
        defer { UserDefaults.standard.set(saved, forKey: preference) }

        let invalid = Data([0, 1, 2]), blank = Data([3])
        let broken = try imageClip(invalid, fingerprint: "broken")
        let empty = try imageClip(blank, fingerprint: "blank")
        let store = MemorySecretStore()
        let recognizer = Recognizer()
        let index = LocalTextIndex(store: store, recognize: { try await recognizer.recognize($0) },
                                   isLowPower: { false })
        index.enabled = true
        index.schedule([broken, empty])
        try await waitForDrain(index)
        let firstCalls = await recognizer.calls
        XCTAssertEqual(firstCalls, [[invalid], [blank]])
        XCTAssertNil(index.entries[broken.id])
        XCTAssertEqual(index.unindexedImageIDs, [broken.id])
        XCTAssertEqual(index.entries[empty.id]?.text, "")
        try index.flush()

        let reopened = LocalTextIndex(store: store, recognize: { try await recognizer.recognize($0) },
                                      isLowPower: { false })
        reopened.enabled = true
        XCTAssertNil(reopened.entries[broken.id])
        XCTAssertEqual(reopened.entries[empty.id]?.text, "")
        reopened.schedule([broken, empty])
        try await waitForDrain(reopened)
        let allCalls = await recognizer.calls
        XCTAssertEqual(allCalls, [[invalid], [blank], [invalid]])
        XCTAssertNil(reopened.entries[broken.id])
        XCTAssertEqual(reopened.unindexedImageIDs, [broken.id])
        XCTAssertEqual(reopened.entries[empty.id]?.text, "")
    }
}
