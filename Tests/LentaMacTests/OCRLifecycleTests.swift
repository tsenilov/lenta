import AppKit
import Combine
import XCTest
import LentaCore
@testable import Lenta

final class OCRLifecycleTests: XCTestCase {
    @MainActor func testClosingLiveTextCancelsPendingPreviewAndPermitsNewRequest() {
        let coordinator = LiveTextPreviewImage.Coordinator()
        let pending = Task<Void, Never> { try? await Task.sleep(nanoseconds: 2_000_000_000) }
        coordinator.task = pending
        coordinator.started = true
        coordinator.reset()
        XCTAssertTrue(pending.isCancelled)
        XCTAssertNil(coordinator.task)
        XCTAssertFalse(coordinator.started)
        XCTAssertNil(coordinator.overlay.analysis)
    }

    private func imageClip(_ value: UInt8 = 1) -> Clip {
        var replica = Replica(device:"fixture"); let id = UUID()
        replica.make(.insert(ClipContent(kind:.image,text:"Image",source:"Test",deviceName:"Mac",fingerprint:"image-\(value)",representations:["public.png":Data([value])])),clipID:id)
        return replica.clips[id]!
    }

    @MainActor func testLatePreparedSnapshotCannotUndoSwitchDisableOrClear() async throws {
        let preference = "search.ocr.enabled"
        let previous = UserDefaults.standard.object(forKey: preference)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            UserDefaults.standard.set(previous, forKey: preference)
            try? FileManager.default.removeItem(at: root)
        }
        let store = try LocalSecretStore(directory: root)
        let index = LocalTextIndex(store: MemorySecretStore())
        index.enabled = true
        let clip = imageClip()
        let entry = LocalTextIndex.Entry(fingerprint: "image-1", text: "saved", formatVersion: 2)
        try store.set(JSONEncoder().encode([clip.id: entry]), account: "ocr-index")

        let beforeSwitch = index.prepareStore(store)
        index.useStore(MemorySecretStore())
        index.useStore(store, prepared: await beforeSwitch.value)
        XCTAssertTrue(index.entries.isEmpty)

        let beforeDisable = index.prepareStore(store)
        index.enabled = false
        index.useStore(store, prepared: await beforeDisable.value)
        XCTAssertTrue(index.entries.isEmpty)
        XCTAssertFalse(index.canClear)

        index.enabled = true
        index.useStore(store, prepared: await index.prepareStore(store).value)
        XCTAssertTrue(index.contains("saved", clip: clip))
        let beforeClear = await index.prepareStore(store).value
        try index.clear()
        index.useStore(store, prepared: beforeClear)
        XCTAssertTrue(index.entries.isEmpty)
        XCTAssertNil(try store.get("ocr-index"))
    }

    @MainActor func testDisabledOCRCanClearMalformedAndUnreadableSnapshots() throws {
        let preference = "search.ocr.enabled"
        let previous = UserDefaults.standard.object(forKey: preference)
        defer { UserDefaults.standard.set(previous, forKey: preference) }
        UserDefaults.standard.set(false, forKey: preference)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalSecretStore(directory: root)
        let file = root.appendingPathComponent("ocr-index.secret")
        let index = LocalTextIndex(store: store)
        XCTAssertFalse(index.canClear)

        let malformed = Data("invalid JSON".utf8)
        try store.set(malformed, account: "ocr-index")
        index.useStore(store)
        XCTAssertFalse(index.enabled)
        XCTAssertTrue(index.entries.isEmpty)
        XCTAssertTrue(index.canClear)
        XCTAssertEqual(try store.get("ocr-index"), malformed)
        try index.clear()
        XCTAssertFalse(index.canClear)
        XCTAssertNil(try store.get("ocr-index"))

        try Data([0]).write(to: file)
        XCTAssertThrowsError(try store.get("ocr-index"))
        index.useStore(store)
        XCTAssertFalse(index.enabled)
        XCTAssertTrue(index.entries.isEmpty)
        XCTAssertTrue(index.canClear)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try index.clear()
        XCTAssertFalse(index.canClear)
        XCTAssertNil(try store.get("ocr-index"))
    }

    @MainActor func testFailedClearPreservesStoredAndVisibleEntriesUntilRetry() throws {
        let store = RecordingOCRStore()
        let clip = imageClip()
        let entry = LocalTextIndex.Entry(fingerprint: "image-1", text: "Recognized", formatVersion: nil)
        let original = try JSONEncoder().encode([clip.id: entry])
        try store.set(original, account: "ocr-index")
        let index = LocalTextIndex(store: store)
        let statusBeforeClear = index.status
        var changes = 0
        index.changed = { _ in changes += 1 }

        store.failRemovals(1)
        XCTAssertThrowsError(try index.clear())
        XCTAssertEqual(index.entries[clip.id]?.text, entry.text)
        XCTAssertEqual(try store.get("ocr-index"), original)
        XCTAssertEqual(index.status, statusBeforeClear)
        XCTAssertEqual(changes, 0)

        try index.clear()
        XCTAssertTrue(index.entries.isEmpty)
        XCTAssertEqual(index.status, L10n.tr("Индекс удалён"))
        XCTAssertEqual(changes, 1)
        XCTAssertNil(try store.get("ocr-index"))
        XCTAssertTrue(LocalTextIndex(store: store).entries.isEmpty)
    }
    @MainActor func testEnablingAlreadyEnabledIndexDoesNotAbandonRunningTask() async throws {
        let saved = UserDefaults.standard.object(forKey:"search.ocr.enabled")
        defer { UserDefaults.standard.set(saved,forKey:"search.ocr.enabled") }
        let clip = imageClip(), index = LocalTextIndex(store:MemorySecretStore(),recognize:{ _ in try await Task.sleep(nanoseconds:40_000_000); return "recognized" })
        index.enabled = true; index.schedule([clip]); index.enabled = true
        for _ in 0..<30 { if index.entries[clip.id] != nil { break }; try await Task.sleep(nanoseconds:20_000_000) }
        XCTAssertEqual(index.entries[clip.id]?.text,"recognized")
        index.enabled = false; try index.clear()
    }
    @MainActor func testLateRecognitionAfterStoreSwitchWritesOnlyToNewStore() async throws {
        actor RecognitionGate {
            private var recognitionCount = 0
            private var releaseFirst: CheckedContinuation<Void, Never>?

            func recognize(started: XCTestExpectation, finished: XCTestExpectation) async -> String {
                recognitionCount += 1
                guard recognitionCount == 1 else { return "fresh text" }
                await withCheckedContinuation { continuation in
                    releaseFirst = continuation
                    started.fulfill()
                }
                finished.fulfill()
                return "stale text"
            }

            func finishFirstRecognition() {
                releaseFirst?.resume()
                releaseFirst = nil
            }
        }

        let saved = UserDefaults.standard.object(forKey: "search.ocr.enabled")
        defer { UserDefaults.standard.set(saved, forKey: "search.ocr.enabled") }

        let clip = imageClip()
        let storeA = MemorySecretStore()
        let storeB = MemorySecretStore()
        let gate = RecognitionGate()
        let oldStarted = expectation(description: "old store recognition started")
        let oldFinished = expectation(description: "old store recognizer returned")
        let index = LocalTextIndex(store: storeA, recognize: { _ in
            await gate.recognize(started: oldStarted, finished: oldFinished)
        })
        let freshPublished = expectation(description: "new store published fresh recognition")
        freshPublished.assertForOverFulfill = true
        index.enabled = true
        index.schedule([clip])
        await fulfillment(of: [oldStarted], timeout: 2)
        index.useStore(storeB)
        index.changed = { _ in
            if index.entries[clip.id]?.text == "fresh text" { freshPublished.fulfill() }
        }
        defer { index.changed = nil }
        index.enabled = true
        index.schedule([clip])
        await fulfillment(of: [freshPublished], timeout: 2)
        XCTAssertEqual(index.entries[clip.id]?.text, "fresh text")
        await gate.finishFirstRecognition()
        await fulfillment(of: [oldFinished], timeout: 2)
        // Allow the cancelled task to receive the late result.
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(index.entries[clip.id]?.text, "fresh text")

        try index.flush()
        let savedA = try storeA.get("ocr-index")
        let savedB = try storeB.get("ocr-index")
        XCTAssertNil(savedA)
        XCTAssertNotNil(savedB)
        let persisted = try XCTUnwrap(savedB)
        let decoded = try JSONDecoder().decode([UUID: LocalTextIndex.Entry].self, from: persisted)
        let entry = try XCTUnwrap(decoded[clip.id])
        XCTAssertEqual(entry.text, "fresh text")
        index.changed = nil
        index.enabled = false
        try index.clear()
    }

    @MainActor func testLateRecognitionFailureCannotRepopulateClearedIndex() async throws {
        let saved = UserDefaults.standard.object(forKey:"search.ocr.enabled")
        defer { UserDefaults.standard.set(saved,forKey:"search.ocr.enabled") }
        let store = MemorySecretStore(), clip = imageClip()
        let index = LocalTextIndex(store:store,recognize:{ _ in
            // Deliberately ignore cancellation like a synchronous platform call.
            try? await Task.sleep(nanoseconds:60_000_000)
            throw LentaError.message("Late platform failure")
        })
        index.enabled = true; index.schedule([clip]); try await Task.sleep(nanoseconds:10_000_000)
        index.enabled = false; try index.clear()
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertTrue(index.entries.isEmpty); XCTAssertNil(try store.get("ocr-index"))
    }

    @MainActor func testRepeatedOCRFailureBacksOffWithoutBlockingNewOrReplacedImages() async throws {
        let saved = UserDefaults.standard.object(forKey: "search.ocr.enabled")
        let clock = OCRSaveClock()
        let recorder = PowerOCRFixture()
        let index = LocalTextIndex(store: MemorySecretStore(), recognize: { bytes in
            let value = await recorder.recognize(bytes)
            if value == "1" { throw LentaError.message("Unavailable") }
            return value
        }, isLowPower: { false }, saveNow: { clock.now })
        defer {
            index.enabled = false
            try? index.clear()
            UserDefaults.standard.set(saved, forKey: "search.ocr.enabled")
        }
        let failed = imageClip(1), other = imageClip(2)
        index.enabled = true
        index.schedule([failed])
        try await waitForIndexDrain(index)
        XCTAssertTrue(index.needsRetry)
        for (i, delay) in [300, 900, 3600, 3600].enumerated() {
            index.schedule([failed])
            for _ in 0..<150 {
                if await recorder.calls.count == i + 2 { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            try await waitForOCRSave("Retry finishes") {
                index.status == L10n.tr("В индексе: {0} изображений", arguments: ["0"]) && !index.needsRetry
            }
            let calls = await recorder.calls
            XCTAssertEqual(calls.count, i + 2)
            clock.advance(by: .seconds(delay - 1))
            XCTAssertFalse(index.needsRetry)
            if i == 3 { break }
            clock.advance(by: .seconds(1))
            XCTAssertTrue(index.needsRetry)
        }
        index.schedule([failed, other])
        try await waitForOCRSave("New image indexed") { index.entries[other.id] != nil }
        XCTAssertEqual(index.unindexedImageIDs, [failed.id])
        clock.advance(by: .seconds(1))
        let newest = imageClip(4)
        index.schedule([failed, other, newest])
        for _ in 0..<150 {
            if await recorder.calls.count == 8 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let order = await recorder.calls
        XCTAssertEqual(order, [1, 1, 1, 1, 1, 2, 4, 1])
        var replacement = failed
        replacement.content?.value.fingerprint = "replacement"
        replacement.content?.value.representations = ["public.png": Data([3])]
        index.schedule([replacement, other])
        try await waitForOCRSave("New fingerprint indexed") { index.entries[failed.id]?.text == "3" }
        let calls = await recorder.calls
        XCTAssertEqual(calls, [1, 1, 1, 1, 1, 2, 4, 1, 3])
        XCTAssertTrue(index.unindexedImageIDs.isEmpty)
    }

    @MainActor func testEmptyQueueDoesNotShowPowerPause() async throws {
        let saved = UserDefaults.standard.object(forKey: "search.ocr.enabled")
        let index = LocalTextIndex(store: MemorySecretStore(), recognize: { _ in
            XCTFail("No image was queued")
            return ""
        }, isLowPower: { true })
        defer {
            index.enabled = false
            UserDefaults.standard.set(saved, forKey: "search.ocr.enabled")
        }
        index.enabled = true
        index.schedule([])
        try await waitForIndexDrain(index)
        XCTAssertFalse(index.needsRetry)
    }

    @MainActor func testTransientFailureRetriesOnNextScheduleAndKeepsSuccessfulEmptyEntry() async throws {
        let preference = "search.ocr.enabled"
        let saved = UserDefaults.standard.object(forKey: preference)
        let store = MemorySecretStore()
        let recognizer = RetryingOCRFixture()
        let index = LocalTextIndex(store: store, recognize: { try await recognizer.recognize($0) })
        defer {
            index.enabled = false
            try? index.clear()
            UserDefaults.standard.set(saved, forKey: preference)
        }
        let retry = imageClip(1), empty = imageClip(2)
        index.enabled = true

        index.schedule([retry, empty])
        try await waitForIndexDrain(index)
        let firstCalls = await recognizer.calls
        XCTAssertEqual(firstCalls, [1, 2])
        XCTAssertNil(index.entries[retry.id])
        XCTAssertEqual(index.entries[empty.id]?.text, "")
        XCTAssertEqual(index.unindexedImageIDs, [retry.id])
        XCTAssertTrue(index.needsRetry)

        try index.flush()
        index.useStore(store)
        XCTAssertNil(index.entries[retry.id], "A failed recognition must remain retryable after loading the cache")
        XCTAssertEqual(index.entries[empty.id]?.text, "")
        index.schedule([retry, empty])
        try await waitForRetry(recognizer, index: index)
        let finalCalls = await recognizer.calls
        XCTAssertEqual(finalCalls, [1, 2, 1])
        XCTAssertEqual(index.entries[retry.id]?.text, "recognized")
        XCTAssertEqual(index.entries[empty.id]?.text, "")
        XCTAssertTrue(index.unindexedImageIDs.isEmpty)
        XCTAssertFalse(index.needsRetry)
    }

    @MainActor func testPlainTextEditsDoNotRescheduleImageRecognition() async throws {
        let preference = "search.ocr.enabled"
        let saved = UserDefaults.standard.object(forKey: preference)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let clipboard = NSPasteboard.withUniqueName()
        let recognizer = RetryingOCRFixture()
        let index = LocalTextIndex(store: MemorySecretStore(), recognize: { try await recognizer.recognize($0) },
                                   isLowPower: { false })
        defer {
            index.enabled = false
            try? index.clear()
            clipboard.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.set(saved, forKey: preference)
        }
        index.enabled = true
        let model = AppModel(testDirectory: root, pasteboard: clipboard, deviceID: "ocr-fixture", testTextIndex: index)
        let first = imageClip(1)
        XCTAssertTrue(model.change(.insert(try XCTUnwrap(first.content?.value)), clip: first.id))
        try await waitForIndexDrain(index)
        XCTAssertTrue(index.needsRetry)

        let plain = UUID()
        XCTAssertTrue(model.change(.insert(ClipContent(kind: .text, text: "Text", source: "Fixture",
                                                       deviceName: "Mac", fingerprint: "text")), clip: plain))
        XCTAssertTrue(model.change(.title("Renamed"), clip: plain))
        try await Task.sleep(for: .milliseconds(300))
        let callsAfterText = await recognizer.calls
        XCTAssertEqual(callsAfterText, [1])

        let second = imageClip(2)
        XCTAssertTrue(model.change(.insert(try XCTUnwrap(second.content?.value)), clip: second.id))
        try await waitForRetry(recognizer, index: index)
        XCTAssertEqual(index.entries[first.id]?.text, "recognized")
        XCTAssertEqual(index.entries[second.id]?.text, "")
        await model.prepareForTermination()
    }

    @MainActor func testLegacyBlankIsRetriedAndConfirmedBlankSurvivesReopen() async throws {
        struct LegacyEntry: Encodable {
            let fingerprint: String
            let text: String
        }
        let preference = "search.ocr.enabled"
        let previous = UserDefaults.standard.object(forKey: preference)
        defer { UserDefaults.standard.set(previous, forKey: preference) }
        let store = MemorySecretStore()
        let positive = imageClip(1), blank = imageClip(2)
        let legacy = [
            positive.id: LegacyEntry(fingerprint: "image-1", text: "legacy text"),
            blank.id: LegacyEntry(fingerprint: "image-2", text: "")
        ]
        try store.set(JSONEncoder().encode(legacy), account: "ocr-index")
        let recognizer = RetryingOCRFixture()
        let index = LocalTextIndex(store: store, recognize: { try await recognizer.recognize($0) })
        index.enabled = true
        XCTAssertEqual(index.entries[positive.id]?.text, "legacy text")
        XCTAssertNil(index.entries[blank.id])

        index.schedule([positive, blank])
        try await waitForIndexDrain(index)
        let firstCalls = await recognizer.calls
        XCTAssertEqual(firstCalls, [2])
        XCTAssertEqual(index.entries[positive.id]?.text, "legacy text")
        XCTAssertEqual(index.entries[blank.id]?.text, "")
        try index.flush()

        let reopened = LocalTextIndex(store: store, recognize: { try await recognizer.recognize($0) })
        reopened.enabled = true
        XCTAssertEqual(reopened.entries[positive.id]?.text, "legacy text")
        XCTAssertEqual(reopened.entries[blank.id]?.text, "")
        reopened.schedule([positive, blank])
        try await waitForIndexDrain(reopened)
        let finalCalls = await recognizer.calls
        XCTAssertEqual(finalCalls, [2])
    }

    @MainActor private func waitForIndexDrain(_ index: LocalTextIndex) async throws {
        for _ in 0..<150 {
            let count = String(describing: index.entries.count)
            if index.status == L10n.tr("В индексе: {0} изображений", arguments: [count]) { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Recognition did not drain")
    }

    @MainActor private func waitForRetry(_ recognizer: RetryingOCRFixture, index: LocalTextIndex) async throws {
        for _ in 0..<150 {
            if await recognizer.calls.count >= 3 {
                try await waitForIndexDrain(index)
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
    @MainActor func testArchivePasswordCountsCharactersAndCanBeForgottenWithoutDeletingHistory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let previous = UserDefaults.standard.object(forKey:"archive.backup.enabled")
        defer { UserDefaults.standard.set(previous,forKey:"archive.backup.enabled") }
        let model = AppModel(testDirectory:root, pasteboard: isolatedPasteboard()), id = UUID()
        model.change(.insert(ClipContent(kind:.text,text:"Keep",source:"Test",deviceName:"Mac",fingerprint:"keep")),clip:id)
        XCTAssertThrowsError(try model.configureArchivePassword("пароль"),"Six Cyrillic characters must not pass a twelve-character minimum")
        try model.configureArchivePassword("Long recovery password"); model.automaticArchiveBackups = true
        try model.forgetArchivePassword()
        XCTAssertFalse(model.automaticArchiveBackups); XCTAssertEqual(model.replica.visible.count,1)
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("Local/archive-recovery-password.secret").path))
    }
    @MainActor func testReplacementWithTheSameIdentityIsQueuedAfterItsOldIndexIsPruned() async throws {
        let saved = UserDefaults.standard.object(forKey: "search.ocr.enabled")
        defer { UserDefaults.standard.set(saved, forKey: "search.ocr.enabled") }
        let clip = imageClip(), index = LocalTextIndex(store: MemorySecretStore(), recognize: { images in
            String(images.first?.first ?? 0)
        })
        index.enabled = true; index.schedule([clip])
        for _ in 0..<40 {
            if index.entries[clip.id] != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(index.entries[clip.id]?.text, "1")
        var replacement = clip
        replacement.content?.value.fingerprint = "replacement"
        replacement.content?.value.representations = ["public.png": Data([2])]
        index.schedule([replacement])
        for _ in 0..<60 {
            if index.entries[clip.id]?.fingerprint == "replacement" { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(index.entries[clip.id]?.text, "2")
        XCTAssertEqual(index.entries[clip.id]?.fingerprint, "replacement")
        index.enabled = false; try index.clear()
    }

    @MainActor func testFullEntryAndByteLimitsSuppressRetriesUntilRemoval() async throws {
        let preference = "search.ocr.enabled"
        let saved = UserDefaults.standard.object(forKey: preference)
        defer { UserDefaults.standard.set(saved, forKey: preference) }
        let first = imageClip(1), next = imageClip(2)
        for (count, bytes, full) in [
            (1, 10, L10n.tr("Индекс заполнен (20 000 карточек). Очистите его для перестроения.")),
            (10, 1, L10n.tr("Индекс заполнен (32 МБ текста). Уже распознанные карточки доступны для поиска."))
        ] {
            let recognizer = PowerOCRFixture()
            let index = LocalTextIndex(store: MemorySecretStore(), recognize: { await recognizer.recognize($0) },
                                       isLowPower: { false }, maxEntries: count, maxTextBytes: bytes)
            defer { index.enabled = false; try? index.clear() }
            index.enabled = true
            index.schedule([first, next])
            try await waitForOCRSave("full index") { index.status == full }
            XCTAssertFalse(index.needsRetry)
            XCTAssertEqual(index.unindexedImageIDs, [next.id])
            let calls = await recognizer.calls
            XCTAssertEqual(calls, [1])

            index.removeRecord(first.id)
            XCTAssertTrue(index.needsRetry)
            index.schedule([next])
            try await waitForIndexDrain(index)
            XCTAssertEqual(index.entries[next.id]?.text, "2")
            XCTAssertTrue(index.unindexedImageIDs.isEmpty)
        }
    }

    @MainActor func testOversizedResultWaitsForSpaceButAllowsNewImagesAfterLowPower() async throws {
        let preference = "search.ocr.enabled"
        let saved = UserDefaults.standard.object(forKey: preference)
        let notifications = NotificationCenter()
        var lowPower = false
        let recognizer = PowerOCRFixture()
        let index = LocalTextIndex(store: MemorySecretStore(), recognize: { await recognizer.recognize($0) },
                                   isLowPower: { lowPower }, powerNotifications: notifications, maxTextBytes: 3)
        defer {
            index.enabled = false
            try? index.clear()
            UserDefaults.standard.set(saved, forKey: preference)
        }
        let first = imageClip(11), oversized = imageClip(22), small = imageClip(3)
        index.enabled = true
        index.schedule([first, oversized])
        let full = L10n.tr("Индекс заполнен (32 МБ текста). Уже распознанные карточки доступны для поиска.")
        try await waitForOCRSave("result exceeds remaining space") { index.status == full }
        XCTAssertFalse(index.needsRetry)
        XCTAssertEqual(index.unindexedImageIDs, [oversized.id])
        index.schedule([first, oversized])
        lowPower = true
        index.schedule([first, oversized, small])
        try await waitForOCRSave("low power pause") { index.status == L10n.tr("Пауза: режим энергосбережения") }
        lowPower = false
        notifications.post(name: .NSProcessInfoPowerStateDidChange, object: ProcessInfo.processInfo)
        try await waitForOCRSave("smaller result fits") { index.entries[small.id] != nil && index.status == full }
        let calls = await recognizer.calls
        XCTAssertEqual(calls, [11, 22, 3])
        XCTAssertFalse(index.needsRetry)

        index.removeRecord(first.id)
        XCTAssertTrue(index.needsRetry)
        index.schedule([oversized, small])
        try await waitForIndexDrain(index)
        XCTAssertEqual(index.entries[oversized.id]?.text, "22")
        XCTAssertTrue(index.unindexedImageIDs.isEmpty)
    }

    @MainActor func testOversizedResultDoesNotStopSmallerPendingImages() async throws {
        let preference = "search.ocr.enabled"
        let saved = UserDefaults.standard.object(forKey: preference)
        let recognizer = PowerOCRFixture()
        let index = LocalTextIndex(store: MemorySecretStore(), recognize: { await recognizer.recognize($0) },
                                   isLowPower: { false }, maxTextBytes: 3)
        defer {
            index.enabled = false
            try? index.clear()
            UserDefaults.standard.set(saved, forKey: preference)
        }
        let first = imageClip(11), oversized = imageClip(22), small = imageClip(3)
        index.enabled = true
        index.schedule([first, oversized, small])
        let full = L10n.tr("Индекс заполнен (32 МБ текста). Уже распознанные карточки доступны для поиска.")
        try await waitForOCRSave("smaller pending result fits") { index.entries[small.id] != nil && index.status == full }
        XCTAssertEqual(index.unindexedImageIDs, [oversized.id])
        XCTAssertFalse(index.needsRetry)
        let calls = await recognizer.calls
        XCTAssertEqual(calls, [11, 22, 3])
    }

    @MainActor func testOCRResumesOnPowerChangeWithoutAnotherSchedule() async throws {
        let preference = "search.ocr.enabled"
        let saved = UserDefaults.standard.object(forKey: preference)
        let notifications = NotificationCenter()
        var lowPower = true
        let recognizer = PowerOCRFixture()
        let index = LocalTextIndex(store: MemorySecretStore(), recognize: { await recognizer.recognize($0) },
                                  isLowPower: { lowPower }, powerNotifications: notifications)
        defer {
            index.enabled = false
            try? index.clear()
            UserDefaults.standard.set(saved, forKey: preference)
        }
        index.enabled = true
        let clips = [imageClip(1), imageClip(2)]
        let paused = expectation(description: "OCR paused before consuming the remaining queue")
        let pause = index.$status.sink { status in
            if status == L10n.tr("Пауза: режим энергосбережения") { paused.fulfill() }
        }
        index.schedule(clips)
        await fulfillment(of: [paused], timeout: 2)
        pause.cancel()
        let callsWhilePaused = await recognizer.calls
        XCTAssertEqual(callsWhilePaused, [])
        XCTAssertEqual(index.unindexedImageIDs, Set(clips.map(\.id)))

        let indexed = expectation(description: "The two retained clips were recognized")
        indexed.expectedFulfillmentCount = clips.count
        index.changed = { _ in indexed.fulfill() }
        lowPower = false
        await Task.detached {
            for _ in 0..<2 {
                notifications.post(name: .NSProcessInfoPowerStateDidChange, object: ProcessInfo.processInfo)
            }
        }.value
        await fulfillment(of: [indexed], timeout: 2)
        index.changed = nil
        let calls = await recognizer.calls
        XCTAssertEqual(calls, [1, 2])
        XCTAssertEqual(index.entries[clips[0].id]?.text, "1")
        XCTAssertEqual(index.entries[clips[1].id]?.text, "2")
        XCTAssertTrue(index.unindexedImageIDs.isEmpty)
    }

    @MainActor func testPowerChangeDoesNotBringBackPreviousStoreWork() async throws {
        let preference = "search.ocr.enabled"
        let saved = UserDefaults.standard.object(forKey: preference)
        let notifications = NotificationCenter()
        var lowPower = true
        let recognizer = PowerOCRFixture()
        let index = LocalTextIndex(store: MemorySecretStore(), recognize: { await recognizer.recognize($0) },
                                  isLowPower: { lowPower }, powerNotifications: notifications)
        defer {
            index.enabled = false
            try? index.clear()
            UserDefaults.standard.set(saved, forKey: preference)
        }
        index.enabled = true
        let paused = expectation(description: "OCR paused on the original store")
        let pause = index.$status.sink { status in
            if status == L10n.tr("Пауза: режим энергосбережения") { paused.fulfill() }
        }
        let original = imageClip(1)
        index.schedule([original])
        await fulfillment(of: [paused], timeout: 2)
        pause.cancel()

        index.useStore(MemorySecretStore())
        lowPower = false
        notifications.post(name: .NSProcessInfoPowerStateDidChange, object: ProcessInfo.processInfo)
        let current = imageClip(2)
        index.schedule([current])
        try await waitForIndexDrain(index)
        let calls = await recognizer.calls
        XCTAssertEqual(calls, [2])
        XCTAssertNil(index.entries[original.id])
        XCTAssertEqual(index.entries[current.id]?.text, "2")
    }

}

private actor PowerOCRFixture {
    private(set) var calls: [UInt8] = []

    func recognize(_ images: [Data]) -> String {
        let value = images.first?.first ?? 0
        calls.append(value)
        return String(value)
    }
}

private actor RetryingOCRFixture {
    private(set) var calls: [UInt8] = []

    func recognize(_ images: [Data]) throws -> String {
        let value = try XCTUnwrap(images.first?.first)
        calls.append(value)
        if value == 1 && calls.count == 1 { throw LentaError.message("Temporary recognition failure") }
        return value == 1 ? "recognized" : ""
    }
}

extension OCRLifecycleTests {
    @MainActor func testContinuousRecognitionSavesBeforeTheSeriesEndsAndAgainAfterQuiet() async throws {
        let preference = "search.ocr.enabled"
        let saved = UserDefaults.standard.object(forKey: preference)
        let store = RecordingOCRStore()
        let clock = OCRSaveClock()
        let recognizer = GatedOCRResults()
        let index = LocalTextIndex(store: store, recognize: { try await recognizer.recognize($0) },
                                   isLowPower: { false }, saveNow: { clock.now },
                                   sleepUntilSave: { try await clock.sleep(until: $0) })
        defer {
            try? index.clear()
            UserDefaults.standard.set(saved, forKey: preference)
        }
        index.enabled = true
        let clips = (1...22).map { imageClip(UInt8($0)) }
        index.schedule(clips)

        for (offset, clip) in clips.dropLast().enumerated() {
            clock.advance(by: .milliseconds(200))
            let previousWrites = store.writes.count
            await recognizer.release(through: UInt8(offset + 1))
            try await waitForOCRSave("OCR result \(offset + 1)") { index.entries[clip.id] != nil }
            if offset == 14 { XCTAssertEqual(previousWrites, 0) }
            if offset == 15 {
                try await waitForOCRSave("intermediate write at the maximum delay") { !store.writes.isEmpty }
            }
        }
        let intermediate = try decodeOCRSnapshot(XCTUnwrap(store.writes.first))
        XCTAssertFalse(intermediate.isEmpty)
        XCTAssertTrue(Set(intermediate.keys).isStrictSubset(of: Set(clips.map(\.id))))
        XCTAssertNil(intermediate[clips[21].id])

        clock.advance(by: .milliseconds(200))
        await recognizer.release(through: 22)
        try await waitForOCRSave("last OCR result") { index.entries.count == clips.count }
        XCTAssertEqual(store.writes.count, 1)
        clock.advance(by: .seconds(2))
        try await waitForOCRSave("trailing write") { store.writes.count >= 2 }
        let final = try decodeOCRSnapshot(XCTUnwrap(store.writes.last))
        XCTAssertEqual(final.mapValues(\.text), index.entries.mapValues(\.text))
        XCTAssertEqual(final.mapValues(\.fingerprint), index.entries.mapValues(\.fingerprint))
    }

    @MainActor func testPruningDuringEncodingDiscardsTheCapturedEntry() async throws {
        let preference = "search.ocr.enabled"
        let saved = UserDefaults.standard.object(forKey: preference)
        let store = RecordingOCRStore()
        let clock = OCRSaveClock()
        let encoder = GatedOCREncoder()
        let index = LocalTextIndex(store: store, recognize: { _ in "removed" }, isLowPower: { false },
                                   saveNow: { clock.now }, sleepUntilSave: { try await clock.sleep(until: $0) },
                                   encodeSnapshot: { try await encoder.encode($0) })
        defer {
            encoder.release = true
            try? index.clear()
            UserDefaults.standard.set(saved, forKey: preference)
        }
        index.enabled = true
        let clip = imageClip()
        index.schedule([clip])
        try await waitForOCRSave("entry to prune") { index.entries[clip.id] != nil }
        clock.advance(by: .seconds(2))
        try await waitForOCRSave("snapshot captured") { encoder.captured == 1 }

        index.schedule([])
        clock.advance(by: .seconds(1))
        encoder.release = true
        try await waitForOCRSave("replacement snapshot written within the original wait budget") { !store.writes.isEmpty }
        XCTAssertEqual(store.writes.count, 1)
        for data in store.writes {
            XCTAssertTrue(try decodeOCRSnapshot(data).isEmpty)
        }
    }

    @MainActor func testFailedFlushLeavesScheduledWriteAndBackgroundFailureUpdatesStatus() async throws {
        let preference = "search.ocr.enabled"
        let saved = UserDefaults.standard.object(forKey: preference)
        let store = RecordingOCRStore()
        let clock = OCRSaveClock()
        let index = LocalTextIndex(store: store, recognize: { _ in "recognized" }, isLowPower: { false },
                                   saveNow: { clock.now }, sleepUntilSave: { try await clock.sleep(until: $0) })
        defer {
            try? index.clear()
            UserDefaults.standard.set(saved, forKey: preference)
        }
        index.enabled = true
        let clip = imageClip()
        index.schedule([clip])
        try await waitForIndexDrain(index)
        store.failWrites(1)
        XCTAssertThrowsError(try index.flush())
        clock.advance(by: .seconds(2))
        try await waitForOCRSave("scheduled write after failed flush") { store.writes.count == 1 }
        let snapshot = try decodeOCRSnapshot(XCTUnwrap(store.writes.last))
        XCTAssertEqual(snapshot[clip.id]?.text, "recognized")

        store.failWrites(1)
        index.schedule([])
        try await waitForIndexDrain(index)
        clock.advance(by: .seconds(2))
        try await waitForOCRSave("background write failure status") {
            index.status == L10n.tr("Не удалось сохранить OCR-индекс. История сохранена.")
        }
    }

    @MainActor private func waitForOCRSave(_ description: String, until condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let timeout = clock.now.advanced(by: .seconds(3))
        while !condition(), clock.now < timeout {
            try await Task.sleep(for: .milliseconds(5))
        }
        guard condition() else {
            XCTFail("Timed out waiting for \(description)")
            throw LentaError.message(description)
        }
    }

    private func decodeOCRSnapshot(_ data: Data) throws -> [UUID: LocalTextIndex.Entry] {
        try JSONDecoder().decode([UUID: LocalTextIndex.Entry].self, from: data)
    }
}

@MainActor private final class OCRSaveClock {
    private(set) var now = ContinuousClock().now

    func advance(by duration: Duration) {
        now = now.advanced(by: duration)
    }

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        while now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private actor GatedOCRResults {
    private var released: UInt8 = 0

    func release(through value: UInt8) { released = value }

    func recognize(_ images: [Data]) async throws -> String {
        let value = try XCTUnwrap(images.first?.first)
        while value > released {
            try await Task.sleep(for: .milliseconds(5))
        }
        return String(value)
    }
}

@MainActor private final class GatedOCREncoder {
    private(set) var captured = 0
    var release = false

    func encode(_ entries: [UUID: LocalTextIndex.Entry]) async throws -> Data {
        captured += 1
        while !release {
            try await Task.sleep(for: .milliseconds(5))
        }
        return try JSONEncoder().encode(entries)
    }
}

private final class RecordingOCRStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private let backing = MemorySecretStore()
    private var journal: [Data] = []
    private var failuresRemaining = 0
    private var removalFailuresRemaining = 0

    var writes: [Data] { lock.withLock { journal } }

    func failWrites(_ count: Int) {
        lock.withLock { failuresRemaining = count }
    }

    func failRemovals(_ count: Int) {
        lock.withLock { removalFailuresRemaining = count }
    }

    func get(_ account: String) throws -> Data? {
        try backing.get(account)
    }

    func set(_ data: Data, account: String) throws {
        try lock.withLock {
            if failuresRemaining > 0 {
                failuresRemaining -= 1
                throw LentaError.message("Injected OCR write failure")
            }
            try backing.set(data, account: account)
            journal.append(data)
        }
    }

    func remove(_ account: String) throws {
        try lock.withLock {
            if removalFailuresRemaining > 0 {
                removalFailuresRemaining -= 1
                throw LentaError.message("Injected OCR removal failure")
            }
            try backing.remove(account)
        }
    }
}
