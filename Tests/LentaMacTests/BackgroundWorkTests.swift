import AppKit
import CryptoKit
import LentaCore
import XCTest
@testable import Lenta

final class BackgroundWorkTests: XCTestCase {
    @MainActor func testDisplaySleepOnlySlowsIdleRecording() {
        XCTAssertEqual(AppModel.pollInterval(screenAsleep: false, quick: false, manualQueue: false), 0.45)
        XCTAssertLessThan(AppModel.pollInterval(screenAsleep: false, quick: true, manualQueue: false), 0.45)
        XCTAssertEqual(AppModel.pollInterval(screenAsleep: true, quick: true, manualQueue: true), 0.45)
        XCTAssertEqual(AppModel.pollInterval(screenAsleep: true, quick: false, manualQueue: false), 2)
    }

    func testWordsCanMatchSeparateFieldsEvenWithShortFirstTerm() async {
        var replica = Replica(device: "local")
        let id = UUID()
        replica.make(.insert(.init(kind: .text, text: "в декабре", source: "Notes", deviceName: "Mac",
                                  fingerprint: "a")), clipID: id)
        replica.make(.title("протокол"), clipID: id)
        let input = AppModel.TextSearch(query: "в протокол notes", recognized: [:], words: ["в", "протокол", "notes"])
        let results = await QuickSearch.results(LibrarySnapshot(replica: replica).visible, matching: input)
        XCTAssertEqual(results.map(\.id), [id])
    }

    @MainActor func testReceiptCacheChecksReplacementRemovalAndScope() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalSecretStore(directory: root)
        let name = "protected-applied-" + CloudVault.identity(Data("abc".utf8))
        XCTAssertEqual(name, "protected-applied-ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try store.set(Data([2]), account: name)
        for _ in 0..<10 {
            let item = try await store.receiptReader.withReceipts { try $0(name) }
            XCTAssertEqual(item, Data([2]))
        }
        let count = await store.receiptReader.reads
        XCTAssertEqual(count, 1)
        try store.set(Data([3]), account: name)
        let changed = try await store.receiptReader.withReceipts { try $0(name) }
        XCTAssertEqual(changed, Data([3]))
        try store.remove(name)
        let removed = try await store.receiptReader.withReceipts { try $0(name) }
        XCTAssertNil(removed)
        do {
            _ = try await store.receiptReader.withReceipts { try $0("other") }
            XCTFail("Unrelated records must not enter the receipt cache")
        } catch { XCTAssertEqual(error as? HistoryError, .invalidOperation) }
    }
}
