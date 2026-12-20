import AppKit
import LentaCore
import XCTest
@testable import Lenta

final class CollectionPromptTests: XCTestCase {
    @MainActor func testPaddedCollectionNameAssignsCardToSingleCollectionAfterReopen() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }

        let device = "collection-prompt"
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: device)
        let clip = insertCard(into: model)
        XCTAssertTrue(model.collections.isEmpty)

        let view = makeView(model)
        view.applyCollectionPrompt("  Проект А  ", clip: clip)
        await model.waitForPendingEdits()

        XCTAssertEqual(model.collections, ["Проект А"])
        XCTAssertEqual(model.records(in: "Проект А").map(\.id), [clip])

        let reopened = AppModel(testDirectory: directory, pasteboard: board, deviceID: device)
        XCTAssertEqual(reopened.collections, ["Проект А"])
        XCTAssertEqual(reopened.records(in: "Проект А").map(\.id), [clip])
    }

    @MainActor func testPaddedRenamedCollectionLabelKeepsItsIdentityAndInteriorSpaces() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }

        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "collection-prompt")
        let clip = insertCard(into: model)
        let originalName = "Проект"
        let visibleName = "Рабочий  проект"
        try model.createCollection(originalName, select: false)
        let identity = try XCTUnwrap(model.collectionIdentity(originalName))
        try model.renameCollection(originalName, to: visibleName)

        let view = makeView(model)
        view.applyCollectionPrompt(" \n\(visibleName)\t\n ", clip: clip)
        await model.waitForPendingEdits()

        XCTAssertEqual(model.collections, [visibleName])
        XCTAssertEqual(model.replica.clips[clip]?.collection?.value, identity)
        XCTAssertEqual(model.records(in: visibleName).map(\.id), [clip])
    }

    @MainActor func testEmptyCollectionNameRemovesAssignment() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }

        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "collection-prompt")
        let clip = insertCard(into: model)
        let view = makeView(model)
        view.applyCollectionPrompt("Проект А", clip: clip)
        await model.waitForPendingEdits()
        XCTAssertEqual(model.records(in: "Проект А").map(\.id), [clip])

        view.applyCollectionPrompt("", clip: clip)
        await model.waitForPendingEdits()

        XCTAssertEqual(model.collections, ["Проект А"])
        XCTAssertTrue(model.records(in: "Проект А").isEmpty)
        XCTAssertEqual(model.records(in: "История").map(\.id), [clip])
    }

    @MainActor private func insertCard(into model: AppModel) -> UUID {
        let clip = UUID()
        let content = ClipContent(kind: .text, text: "Карточка", source: "Test", deviceName: "Mac", fingerprint: clip.uuidString)
        XCTAssertTrue(model.change(.insert(content), clip: clip))
        return clip
    }

    @MainActor private func makeView(_ model: AppModel) -> ClipboardView {
        ClipboardView(model: model, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {})
    }
}
