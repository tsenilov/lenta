import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class PreviewSaveTests: XCTestCase {
    @MainActor private func waitForSave(_ draft: PreviewTextDraft) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while draft.saving && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(draft.saving)
    }

    @MainActor func testNarrowPreviewSavesWholeEditOnceAndLeavesClipboardUntouched() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("WindowServer required") }
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        let content = CardText.content("Билеты на вечерний поезд\nОтправление с платформы 4", device: "QA")
        let id = UUID()
        XCTAssertTrue(model.change(.insert(content), clip: id))
        let draft = try XCTUnwrap(PreviewTextDraft(try XCTUnwrap(model.replica.clips[id])))
        defer { draft.invalidate() }
        let revision = board.changeCount
        let host = NSHostingView(rootView: ClipPreviewView(
            content: content, copy: {}, close: {}, fullscreen: {}, draft: draft,
            save: { draft.save(to: model) }, paste: {}
        ))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        draft.find.revealInitialMatch(in: content.text, query: "поезд") { true }
        let deadline = ContinuousClock.now + .seconds(3)
        while !draft.find.hasInitialHighlight && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(draft.pasteLabel, L10n.tr("Вставить весь текст"))
        draft.save(to: model)
        XCTAssertFalse(draft.saving)
        try await Task.sleep(for: .milliseconds(120))
        try captureSettingsPreview(host, name: "preview-highlight")
        let edit = content.text + "\nВагон 8  ·  место 21"
        draft.editor.insertText(edit, replacementRange: draft.editor.fullRange)
        draft.editor.setSelectedRange(NSRange(location: 0, length: 6))
        XCTAssertTrue(draft.edited)
        XCTAssertEqual(draft.pasteLabel, L10n.tr("Вставить выбранное"))
        try await Task.sleep(for: .milliseconds(120))
        try captureSettingsPreview(host, name: "preview-edit")
        draft.save(to: model)
        draft.save(to: model)
        try await waitForSave(draft)
        XCTAssertTrue(draft.saved)
        XCTAssertFalse(draft.hasChanges)
        draft.save(to: model)
        XCTAssertFalse(draft.saving)
        try await Task.sleep(for: .milliseconds(120))
        try captureSettingsPreview(host, name: "preview-saved")
        XCTAssertEqual(model.replica.clips.count, 2)
        XCTAssertEqual(model.replica.clips[id]?.content?.value, content)
        let copy = try XCTUnwrap(model.replica.clips.values.first { $0.id != id }?.content?.value)
        XCTAssertEqual(copy.text, edit)
        XCTAssertEqual(copy.kind, .text)
        XCTAssertEqual(copy.representations, ["public.utf8-plain-text": Data(edit.utf8)])
        XCTAssertEqual(board.changeCount, revision)
        draft.editor.insertText("!", replacementRange: draft.editor.fullRange)
        XCTAssertFalse(draft.saved)
        XCTAssertTrue(draft.hasChanges)
        XCTAssertTrue(model.change(.delete, clip: id))
        draft.save(to: model)
        try await waitForSave(draft)
        XCTAssertNotNil(draft.error)
        XCTAssertEqual(draft.editor.string, "!")
        XCTAssertEqual(model.replica.clips.values.filter { !$0.deleted }.count, 1)
    }

    @MainActor func testSavingBlocksCloseEscapeAndPasteUntilWriteFinishes() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("WindowServer required") }
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        let id = UUID()
        XCTAssertTrue(model.change(.insert(CardText.content("Original", device: "test")), clip: id))
        let original = try XCTUnwrap(model.replica.clips[id])
        let controller = QuickPreviewController()
        var closes = 0
        controller.show(original, model: model, paste: { _, _ in XCTFail("Unexpected paste") },
                        onClose: { closes += 1 })
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === controller })
        defer { if window.isVisible { window.close() } }
        let editor = try XCTUnwrap(window.firstResponder as? PreviewEditorTextView)
        let draft = try XCTUnwrap(editor.delegate as? PreviewTextDraft)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        let paste = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        for value in ["Saved", "Still editing"] {
            editor.insertText(value, replacementRange: editor.fullRange)
            if value == "Still editing" { model.beginTermination() }
            draft.save(to: model)
            XCTAssertTrue(draft.saving)
            XCTAssertTrue(window.performKeyEquivalent(with: paste))
            window.sendEvent(escape)
            window.performClose(nil)
            window.close()
            XCTAssertTrue(window.isVisible)
            XCTAssertEqual(closes, 0)
            try await waitForSave(draft)
            XCTAssertEqual(draft.saved, value == "Saved")
            XCTAssertEqual(draft.error != nil, value == "Still editing")
            XCTAssertEqual(editor.string, value)
            XCTAssertTrue(window.isVisible)
        }
        window.sendEvent(escape)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(closes, 1)
    }

    @MainActor func testTerminationDrainsAcceptedPreviewSaveBehindEarlierEdit() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        let id = UUID()
        XCTAssertTrue(model.change(.insert(CardText.content("Original", device: "test")), clip: id))
        let draft = try XCTUnwrap(PreviewTextDraft(try XCTUnwrap(model.replica.clips[id])))
        defer { draft.invalidate() }
        draft.editor.string = "Saved before quit"
        model.requestToggleFavorite(id)
        draft.save(to: model)
        // Do not yield between Save and Quit. Neither queued edit has run yet.
        model.beginTermination()
        XCTAssertTrue(draft.saving)
        await model.prepareForTermination()
        XCTAssertFalse(draft.saving)
        XCTAssertTrue(draft.saved)
        XCTAssertNil(draft.error)
        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        XCTAssertEqual(reopened.replica.clips[id]?.isFavorite, true)
        XCTAssertEqual(reopened.replica.clips.values.filter { $0.id != id }.map { $0.content?.value.text },
                       ["Saved before quit"])
    }

    @MainActor func testQuitAfterDeletedSourceCanCancelThenSaveOneStandaloneCard() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("WindowServer required") }
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        let id = UUID()
        XCTAssertTrue(model.change(.insert(CardText.content("Original", device: "test")), clip: id))
        let controller = QuickPreviewController()
        controller.show(try XCTUnwrap(model.replica.clips[id]), model: model, paste: { _, _ in XCTFail() })
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === controller })
        defer { window.close() }
        let editor = try XCTUnwrap(window.firstResponder as? PreviewEditorTextView)
        let draft = try XCTUnwrap(editor.delegate as? PreviewTextDraft)
        let revision = board.changeCount
        editor.insertText("Keep draft", replacementRange: editor.fullRange)
        model.requestChange(.delete, clip: id)
        draft.save(to: model)
        XCTAssertNotNil(model.updates.restartBlockReason?())
        window.makeFirstResponder(nil)
        let first = await model.prepareForTermination()
        XCTAssertFalse(first)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertNotNil(model.updates.restartBlockReason?())
        XCTAssertEqual(editor.string, "Keep draft")
        XCTAssertTrue(model.replica.clips.values.allSatisfy(\.deleted))
        editor.insertText("Revised", replacementRange: editor.fullRange)
        controller.hideForPrivacy()
        let second = await model.prepareForTermination()
        XCTAssertFalse(second)
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(controller.hasHiddenEdits)
        let third = await model.prepareForTermination { _ in .saveCopy }
        XCTAssertTrue(third)
        XCTAssertTrue(draft.saved)
        XCTAssertNil(model.updates.restartBlockReason?())
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(board.changeCount, revision)
        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        XCTAssertNotEqual(reopened.replica.clips[id]?.deleted, false)
        XCTAssertEqual(reopened.replica.clips.values.filter { !$0.deleted }.map { $0.content?.value.text }, ["Revised"])
    }

    @MainActor func testJournalWriteFailureAndFailedRecoveryRequireExplicitDiscard() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        let id = UUID()
        XCTAssertTrue(model.change(.insert(CardText.content("Original", device: "test")), clip: id))
        let draft = try XCTUnwrap(PreviewTextDraft(try XCTUnwrap(model.replica.clips[id])))
        defer { draft.invalidate() }
        let local = root.appendingPathComponent("Local")
        try FileManager.default.moveItem(at: local, to: root.appendingPathComponent("Offline"))
        try Data().write(to: local)
        draft.editor.string = "Keep draft"
        draft.save(to: model)
        let first = await model.prepareForTermination { _ in .saveCopy }
        XCTAssertFalse(first)
        XCTAssertEqual(draft.error, L10n.tr("Не удалось сохранить карточку."))
        XCTAssertEqual(draft.editor.string, "Keep draft")
        XCTAssertTrue(model.unresolvedPreviewSave === draft)
        let second = await model.prepareForTermination { _ in .discard }
        XCTAssertTrue(second)
        XCTAssertEqual(model.replica.clips.count, 1)
    }

    @MainActor func testQueuedDeletionPreventsPreviewSave() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        let id = UUID()
        XCTAssertTrue(model.change(.insert(CardText.content("Original", device: "test")), clip: id))
        let draft = try XCTUnwrap(PreviewTextDraft(try XCTUnwrap(model.replica.clips[id])))
        defer { draft.invalidate() }
        draft.editor.string = "Keep draft"
        model.requestChange(.delete, clip: id)
        draft.save(to: model)
        try await waitForSave(draft)
        XCTAssertEqual(draft.error, L10n.tr("Выберите доступные карточки."))
        XCTAssertTrue(draft.hasChanges)
        XCTAssertFalse(draft.saved)
        XCTAssertTrue(model.replica.clips.values.allSatisfy(\.deleted))
    }

    @MainActor func testTemporaryStorageDoesNotMarkDraftSaved() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("Local"))
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        XCTAssertTrue(model.temporaryStorage)
        let id = UUID()
        XCTAssertTrue(model.change(.insert(CardText.content("Original", device: "test")), clip: id))
        let draft = try XCTUnwrap(PreviewTextDraft(try XCTUnwrap(model.replica.clips[id])))
        defer { draft.invalidate() }
        draft.editor.string = "Keep draft"
        draft.save(to: model)
        try await waitForSave(draft)
        XCTAssertEqual(draft.error, L10n.tr("История временно хранится в памяти до выхода из Lenta. Локальный архив не изменён. "))
        XCTAssertFalse(draft.saved)
        XCTAssertTrue(draft.hasChanges)
        XCTAssertEqual(draft.editor.string, "Keep draft")
        XCTAssertEqual(model.replica.clips.count, 1)
    }

    @MainActor func testSizeLimitRejectedWriteAndClosedDraft() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        let id = UUID()
        XCTAssertTrue(model.change(.insert(CardText.content("Original", device: "test")), clip: id))
        let draft = try XCTUnwrap(PreviewTextDraft(try XCTUnwrap(model.replica.clips[id])))
        let limit = String(repeating: "я", count: OperationCodec.maximumTextBytes / 2)
        XCTAssertTrue(CardText.valid(limit))
        for value in ["", "  \n", limit + "!"] {
            draft.editor.string = value
            draft.save(to: model)
            XCTAssertFalse(draft.saving)
            XCTAssertNotNil(draft.error)
            XCTAssertEqual(draft.editor.string, value)
        }
        XCTAssertTrue(model.unresolvedPreviewSave === draft)
        XCTAssertNotNil(model.updates.restartBlockReason?())
        let cancelled = await model.prepareForTermination()
        XCTAssertFalse(cancelled)
        let retry = await model.prepareForTermination { _ in .saveCopy }
        XCTAssertFalse(retry)
        XCTAssertEqual(draft.editor.string, limit + "!")
        XCTAssertEqual(model.replica.clips.count, 1)
        draft.editor.string = "Corrected"
        draft.send { _, _ in throw LentaError.message("private delivery details") }
        XCTAssertEqual(draft.error, "private delivery details")
        XCTAssertEqual(model.updates.restartBlockReason?(), L10n.tr("Нужен непустой текст до 2 МБ."))
        let saved = await model.prepareForTermination { _ in .saveCopy }
        XCTAssertTrue(saved)
        XCTAssertNil(model.unresolvedPreviewSave)
        XCTAssertEqual(model.replica.clips.values.first { $0.id != id }?.content?.value.text, "Corrected")
        draft.editor.string = "New"
        draft.save(to: model)
        try await waitForSave(draft)
        XCTAssertEqual(draft.error, L10n.tr("Не удалось сохранить карточку."))
        XCTAssertTrue(draft.hasChanges)
        XCTAssertEqual(draft.editor.string, "New")
        draft.invalidate()
        draft.save(to: model)
        XCTAssertFalse(draft.saving)
        XCTAssertEqual(model.replica.clips.count, 2)
    }
}
