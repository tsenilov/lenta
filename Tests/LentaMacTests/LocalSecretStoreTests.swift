import XCTest
import LentaCore
@testable import Lenta

final class LocalSecretStoreTests: XCTestCase {
    @MainActor func testOversizedEncryptedReplacementLeavesPreviousValueReadable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalSecretStore(directory: directory)
        let previous = Data("previous synthetic record".utf8)
        try store.set(previous, account: "fixture-record")

        let tooLargeAfterSealing = Data(repeating: 0x41, count: 64_000_000)
        XCTAssertThrowsError(try store.set(tooLargeAfterSealing, account: "fixture-record")) {
            XCTAssertEqual($0 as? HistoryError, .oversizedRecord)
        }
        XCTAssertEqual(try store.get("fixture-record"), previous)
    }

    @MainActor func testMaximumReadableEnvelopeCanBeSavedAndReopened() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalSecretStore(directory: directory)
        let fixtureCipher = try Vault(rawKey: Data(repeating: 7, count: 32))
        let sample = Data([0x42])
        let envelopeOverhead = try fixtureCipher.seal(sample).count - sample.count
        let payload = Data(repeating: 0x42, count: 64_000_000 - envelopeOverhead)
        try store.set(payload, account: "fixture-record")

        let reopened = try LocalSecretStore(directory: directory)
        let loaded = try reopened.get("fixture-record")
        XCTAssertTrue(loaded == payload)
    }
}
