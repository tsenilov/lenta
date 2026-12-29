import AppKit
import LentaCore
import XCTest
@testable import Lenta

final class CardExclusionTests: XCTestCase {
    @MainActor private func withCard(_ test: @MainActor (AppModel, UUID) async throws -> Void) async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: path) }
        let model = AppModel(testDirectory: path, pasteboard: board, deviceID: "test")
        let card = UUID()
        let content = ClipContent(kind: .text, text: "keep me", source: "Untrusted", deviceName: "test",
                                  fingerprint: "one", sourceBundleID: "org.example.notes")
        XCTAssertTrue(model.change(.insert(content), clip: card))
        try await test(model, card)
    }

    @MainActor func testConfirmedRulePreservesCardAndOtherSettings() async throws {
        try await withCard { model, id in
            model.excludedApps = "org.example.other"
            let source = try XCTUnwrap(model.cardExclusion(for: id) { _ in "Notes" })
            XCTAssertTrue(source.shared)
            XCTAssertEqual(source.name, "Notes")
            XCTAssertNil(model.cardExclusion(for: id) { _ in nil })
            XCTAssertFalse(model.applyCardExclusion(source) { _ in "Different" })
            XCTAssertTrue(model.applyCardExclusion(source) { _ in "Notes" })
            XCTAssertEqual(model.excludedApps, "org.example.other\norg.example.notes")
            XCTAssertFalse(model.applyCardExclusion(source) { _ in "Notes" })
            XCTAssertNil(model.cardExclusion(for: id) { _ in "Notes" })
            await model.waitForPendingEdits()
            XCTAssertEqual(model.replica.clips[id]?.content?.value.text, "keep me")
            XCTAssertEqual(SettingsSnapshot(model: model).excludedApps, model.excludedApps)
            var gate = ClipboardSourceGate(), last = 0
            for i in 1...2 {
                XCTAssertFalse(gate.shouldCapture(changeCount: i, lastChange: &last, foreground: source.bundleID, excludedApps: model.excludedApps))
            }
        }
    }

    @MainActor func testOptionalPurgeSkipsTrashAndKeepsOtherCardsFromSameApp() async throws {
        try await withCard { model, id in
            let other = UUID()
            let content = try XCTUnwrap(model.replica.clips[id]?.content?.value)
            XCTAssertTrue(model.change(.insert(content), clip: other))
            let source = try XCTUnwrap(model.cardExclusion(for: id) { _ in "Notes" })
            XCTAssertTrue(model.applyCardExclusion(source, deleteCard: true) { _ in "Notes" })
            await model.waitForPendingEdits()
            XCTAssertEqual(model.excludedApps, source.bundleID)
            XCTAssertNil(model.error)
            XCTAssertNil(model.replica.clips[id]?.content)
            XCTAssertFalse(model.replica.purgedOperationIDs.isEmpty)
            XCTAssertEqual(model.replica.clips[other]?.content?.value, content)
            let trash = try await model.trashItems()
            XCTAssertTrue(trash.isEmpty)
        }
    }

    @MainActor func testPurgeCannotDiscardChangesToMetadata() async throws {
        let changes: [Change] = [.favorite(true), .title("Revised"), .collection("Reading"), .touch(Date())]
        for change in changes {
            for queued in [false, true] {
                try await withCard { model, id in
                    let source = try XCTUnwrap(model.cardExclusion(for: id) { _ in "Notes" })
                    if queued {
                        XCTAssertTrue(model.applyCardExclusion(source, deleteCard: true) { _ in "Notes" })
                    }
                    XCTAssertTrue(model.change(change, clip: id))
                    if !queued {
                        XCTAssertFalse(model.applyCardExclusion(source, deleteCard: true) { _ in "Notes" })
                    }
                    await model.waitForPendingEdits()
                    XCTAssertEqual(model.excludedApps, queued ? source.bundleID : "")
                    XCTAssertEqual(model.replica.clips[id]?.content?.value.text, "keep me")
                    XCTAssertEqual(model.replica.clips[id]?.deleted, false)
                    XCTAssertTrue(model.replica.purgedOperationIDs.isEmpty)
                    XCTAssertNotNil(model.error)
                }
            }
        }
    }

    @MainActor func testPurgingRequiresCurrentCardAndSavedRule() async throws {
        try await withCard { model, id in
            let source = try XCTUnwrap(model.cardExclusion(for: id) { _ in "Notes" })
            var replacement = try XCTUnwrap(model.replica.clips[id]?.content?.value)
            replacement.text = "replacement"
            replacement.fingerprint = "two"
            XCTAssertTrue(model.change(.insert(replacement), clip: id))
            XCTAssertFalse(model.applyCardExclusion(source, deleteCard: true) { _ in "Notes" })
            XCTAssertTrue(model.excludedApps.isEmpty)
            let current = try XCTUnwrap(model.cardExclusion(for: id) { _ in "Notes" })
            XCTAssertTrue(model.applyCardExclusion(current, deleteCard: true) { _ in "Notes" })
            model.error = nil
            model.excludedApps = ""
            model.saveExcludedApps()
            await model.waitForPendingEdits()
            XCTAssertEqual(model.replica.clips[id]?.content?.value, replacement)
            XCTAssertEqual(model.error, L10n.tr("Не удалось удалить карточку навсегда. Проверьте историю и корзину."))
        }
    }

    @MainActor func testQueuedPurgeWarnsWithoutExposingReplacedContent() async throws {
        try await withCard { model, id in
            let source = try XCTUnwrap(model.cardExclusion(for: id) { _ in "Notes" })
            XCTAssertTrue(model.applyCardExclusion(source, deleteCard: true) { _ in "Notes" })
            var replacement = try XCTUnwrap(model.replica.clips[id]?.content?.value)
            replacement.text = "private replacement"
            replacement.fingerprint = "different"
            XCTAssertTrue(model.change(.insert(replacement), clip: id))
            await model.waitForPendingEdits()
            XCTAssertEqual(model.excludedApps, source.bundleID)
            XCTAssertEqual(model.replica.clips[id]?.content?.value, replacement)
            XCTAssertEqual(model.error, L10n.tr("Не удалось удалить карточку навсегда. Проверьте историю и корзину."))
        }
    }

    @MainActor func testRejectedQueueReportsUnfinishedDeletion() async throws {
        try await withCard { model, id in
            let source = try XCTUnwrap(model.cardExclusion(for: id) { _ in "Private application" })
            model.beginTermination()
            XCTAssertTrue(model.applyCardExclusion(source, deleteCard: true) { _ in "Private application" })
            for _ in 0..<20 where model.error == nil { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(model.error, L10n.tr("Не удалось удалить карточку навсегда. Проверьте историю и корзину."))
            XCTAssertNotNil(model.replica.clips[id]?.content)
        }
    }

    @MainActor func testExistingMixedCaseRuleDoesNotOfferDuplicate() async throws {
        try await withCard { model, id in
            model.excludedApps = "org.Example.NOTES"
            XCTAssertNil(model.cardExclusion(for: id) { _ in "Notes" })
            XCTAssertEqual(model.excludedApps, "org.Example.NOTES")
        }
    }

    @MainActor func testDiscardStaleConfirmationAndInvalidSources() async throws {
        for value in ["", "Notes", "org.lenta.clipboard", "org.example/notes", "a..b", "org.a\norg.b", "org.\u{202e}notes", String(repeating: "x", count: 255) + ".a"] {
            XCTAssertFalse(CardExclusion.validID(value))
        }
        try await withCard { model, id in
            let shared = try XCTUnwrap(model.cardExclusion(for: id) { _ in "Notes" })
            model.setSharesSettings(false)
            XCTAssertFalse(model.applyCardExclusion(shared) { _ in "Notes" })
            XCTAssertTrue(model.error?.contains(L10n.tr("Приватность")) == true)
            XCTAssertFalse(try XCTUnwrap(model.error).contains(shared.name))
            XCTAssertTrue(model.excludedApps.isEmpty)
            let local = try XCTUnwrap(model.cardExclusion(for: id) { _ in "Notes" })
            XCTAssertFalse(local.shared)
            XCTAssertTrue(model.change(.delete, clip: id))
            XCTAssertFalse(model.applyCardExclusion(local) { _ in "Notes" })
            XCTAssertTrue(model.excludedApps.isEmpty)
        }
    }
}
