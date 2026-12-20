import XCTest
import LentaCore
@testable import Lenta

final class CardPreviewTests: XCTestCase {
    private func clip(_ value: ClipContent) throws -> Clip {
        var replica = Replica(device: "test")
        let id = UUID()
        replica.make(.insert(value), clipID: id)
        return try XCTUnwrap(replica.clips[id])
    }

    @MainActor func testLongUnicodePreviewLimitsAndInvalidation() throws {
        let source = String(repeating: "猫", count: 100_000)
        var item = try clip(ClipContent(kind: .text, text: source, source: "fixture",
                                        deviceName: "test", fingerprint: "one"))
        let cache = CardPreviewCache()
        let preview = cache.preview(item)
        XCTAssertLessThanOrEqual(preview.body.utf8.count, CardTextPreview.budget)
        XCTAssertEqual(preview.label.count, 256)
        XCTAssertTrue(source.hasPrefix(preview.body))
        XCTAssertEqual(item.content?.value.text, source)
        item.content?.value.text = "replacement"
        item.content?.value.fingerprint = "two"
        XCTAssertEqual(cache.preview(item).label, "replacement")
    }

    func testCompositePreviewStopsAtBudgetWithoutChangingPlainPaste() throws {
        let large = String(repeating: "x", count: 200_000)
        let content = ClipContent(kind: .image, text: "Image", source: "fixture", deviceName: "test",
                                  fingerprint: "mixed", representations: ["public.png":Data([1]),
                                  "public.utf8-plain-text": Data("first".utf8)],
                                  additionalItems: [ClipItem(representations: [:], text: large)])
        let preview = CardTextPreview(try clip(content))
        XCTAssertTrue(preview.composite)
        XCTAssertEqual(preview.body.utf8.count, CardTextPreview.budget)
        XCTAssertTrue(preview.body.hasPrefix("first\nxxx"))
        XCTAssertEqual(content.plainText, "first\n" + large)
    }

    @MainActor func testDiscardingStagedOCRNeverOverwritesNewOrClearedIndex() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalSecretStore(directory: directory)
        let old = Data("old".utf8)
        let key = "ocr-index"
        try store.set(old, account: key)
        do {
            let staged = try await store.stage(Data("first".utf8), account: key)
            XCTAssertEqual(try store.get(key), old)
            try store.remove(key)
            withExtendedLifetime(staged) {}
        }
        XCTAssertNil(try store.get(key))
        let staged = try await store.stage(Data("second".utf8), account: key)
        try staged.publish()
        XCTAssertEqual(try store.get(key), Data("second".utf8))
        let residue = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".write-") }
        XCTAssertTrue(residue.isEmpty)
    }
}
