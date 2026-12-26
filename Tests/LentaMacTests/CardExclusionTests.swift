import AppKit
import LentaCore
import XCTest
@testable import Lenta

final class CardExclusionTests: XCTestCase {
    @MainActor private func withCard(_ test: (AppModel, UUID) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: path) }
        let model = AppModel(testDirectory: path, pasteboard: board, deviceID: "test")
        let card = UUID()
        let content = ClipContent(kind: .text, text: "keep me", source: "Untrusted", deviceName: "test",
                                  fingerprint: "one", sourceBundleID: "org.example.notes")
        XCTAssertTrue(model.change(.insert(content), clip: card))
        try test(model, card)
    }

    @MainActor func testConfirmedRulePreservesCardAndOtherSettings() throws {
        try withCard { model, id in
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
            XCTAssertEqual(model.replica.clips[id]?.content?.value.text, "keep me")
            XCTAssertEqual(SettingsSnapshot(model: model).excludedApps, model.excludedApps)
            var gate = ClipboardSourceGate(), last = 0
            for i in 1...2 {
                XCTAssertFalse(gate.shouldCapture(changeCount: i, lastChange: &last, foreground: source.bundleID, excludedApps: model.excludedApps))
            }
        }
    }

    @MainActor func testExistingMixedCaseRuleDoesNotOfferDuplicate() throws {
        try withCard { model, id in
            model.excludedApps = "org.Example.NOTES"
            XCTAssertNil(model.cardExclusion(for: id) { _ in "Notes" })
            XCTAssertEqual(model.excludedApps, "org.Example.NOTES")
        }
    }

    @MainActor func testDiscardStaleConfirmationAndInvalidSources() throws {
        for value in ["", "Notes", "org.lenta.clipboard", "org.example/notes", "a..b", "org.a\norg.b", "org.\u{202e}notes", String(repeating: "x", count: 255) + ".a"] {
            XCTAssertFalse(CardExclusion.validID(value))
        }
        try withCard { model, id in
            let shared = try XCTUnwrap(model.cardExclusion(for: id) { _ in "Notes" })
            model.setSharesSettings(false)
            XCTAssertFalse(model.applyCardExclusion(shared) { _ in "Notes" })
            XCTAssertTrue(model.error?.contains(L10n.tr("Приватность")) == true)
            XCTAssertTrue(model.excludedApps.isEmpty)
            let local = try XCTUnwrap(model.cardExclusion(for: id) { _ in "Notes" })
            XCTAssertFalse(local.shared)
            XCTAssertTrue(model.change(.delete, clip: id))
            XCTAssertFalse(model.applyCardExclusion(local) { _ in "Notes" })
            XCTAssertTrue(model.excludedApps.isEmpty)
        }
    }
}
