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

    @MainActor func testLinkedOrMissingKeysCannotReplaceTheOriginal() throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: parent) }
        let dir = parent.appendingPathComponent("Local")
        let store = try LocalSecretStore(directory: dir)
        let value = Data("stored".utf8)
        try store.set(value, account: "example")
        let key = dir.appendingPathComponent("master.key")
        let backup = parent.appendingPathComponent("backup")
        try fm.moveItem(at: key, to: backup)
        try fm.createSymbolicLink(at: key, withDestinationURL: backup)
        XCTAssertThrowsError(try LocalSecretStore(directory: dir))
        try fm.removeItem(at: key)
        try fm.linkItem(at: backup, to: key)
        XCTAssertThrowsError(try LocalSecretStore(directory: dir))
        try fm.removeItem(at: key)
        XCTAssertThrowsError(try LocalSecretStore(directory: dir))
        try fm.moveItem(at: backup, to: key)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: key.path)
        let reopened = try LocalSecretStore(directory: dir)
        XCTAssertEqual(try reopened.get("example"), value)
        for file in [key, dir.appendingPathComponent("example.secret"), dir.appendingPathComponent("store.lock")] {
            XCTAssertEqual((try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
        let alias = dir.appendingPathComponent("alias.secret")
        try fm.createSymbolicLink(at: alias, withDestinationURL: dir.appendingPathComponent("example.secret"))
        XCTAssertThrowsError(try reopened.get("alias"))
        try reopened.remove("alias")
        XCTAssertEqual(try reopened.get("example"), value)
    }
}
