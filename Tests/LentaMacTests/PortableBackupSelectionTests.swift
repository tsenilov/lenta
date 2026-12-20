import XCTest
import LentaCore
@testable import Lenta

final class PortableBackupSelectionTests: XCTestCase {
    @MainActor func testRestorePreservesSelectionAndPasteSequenceUntilJournalReplacement() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = AppModel(testDirectory: root.appendingPathComponent("source"), pasteboard: .withUniqueName(), deviceID: "source")
        let target = AppModel(testDirectory: root.appendingPathComponent("target"), pasteboard: .withUniqueName(), deviceID: "target")
        let archive = root.appendingPathComponent("portable.lentabackup")
        let password = "Long archive recovery phrase"
        let restored = UUID(), first = UUID(), second = UUID()
        let localIDs: Set<UUID> = [first, second]

        XCTAssertTrue(source.change(.insert(ClipContent(kind: .text, text: "Archived", source: "Test",
                                                       deviceName: "Old Mac", fingerprint: "archived")), clip: restored))
        try await source.exportArchive(to: archive, password: password)
        for (id, text) in [(first, "First local"), (second, "Second local")] {
            let content = ClipContent(kind: .text, text: text, source: "Test", deviceName: "New Mac", fingerprint: id.uuidString)
            XCTAssertTrue(target.change(.insert(content), clip: id))
        }
        target.selectCard(first)
        target.selectCard(second, modifiers: .command)
        let delivered = try XCTUnwrap(target.prepareNextSequenceEntry())
        target.finishSequenceEntry(delivered.id)
        let pending = try XCTUnwrap(target.prepareNextSequenceEntry())
        XCTAssertEqual(Set([delivered.clipID, pending.clipID]), localIDs)
        XCTAssertEqual(target.marked, localIDs)
        XCTAssertEqual(target.selected, second)
        XCTAssertTrue(target.sequenceStarted)
        XCTAssertEqual(target.sequenceTotal, 2)
        XCTAssertEqual(target.sequenceRemaining, 1)
        XCTAssertEqual(target.nextSequenceClip?.id, pending.clipID)

        do {
            try await target.restoreArchive(from: archive, password: "Wrong archive recovery phrase")
            XCTFail("Wrong password must fail before journal replacement")
        } catch {}
        XCTAssertEqual(Set(target.replica.visible.map(\.id)), localIDs)
        XCTAssertEqual(target.marked, localIDs)
        XCTAssertEqual(target.selected, second)
        XCTAssertTrue(target.sequenceStarted)
        XCTAssertEqual(target.sequenceTotal, 2)
        XCTAssertEqual(target.sequenceRemaining, 1)
        XCTAssertEqual(target.nextSequenceClip?.id, pending.clipID)
        XCTAssertEqual(target.prepareNextSequenceEntry()?.id, pending.id)

        try await target.restoreArchive(from: archive, password: password)
        XCTAssertEqual(Set(target.replica.visible.map(\.id)), localIDs.union([restored]))
        XCTAssertTrue(target.marked.isEmpty)
        XCTAssertFalse(target.sequenceStarted)
        XCTAssertEqual(target.sequenceTotal, 0)
        XCTAssertEqual(target.sequenceRemaining, 0)
        XCTAssertNil(target.nextSequenceClip)
    }
}
