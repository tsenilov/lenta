import AppKit
import XCTest
import LentaCore
@testable import Lenta

private final class DeferredPausedCopy: NSObject, NSPasteboardItemDataProvider {
    private(set) var reads = 0

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        reads += 1
        item.setString("Synthetic copy during pause", forType: type)
    }
}

@MainActor final class StartupCaptureTests: XCTestCase {
    private func fixture(enabled: Bool = true, until: Date? = nil, access: (() -> Bool)? = nil,
                         _ body: (AppModel, NSPasteboard) async -> Void) async throws {
        let suite = "org.lenta.startup." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let board = NSPasteboard.withUniqueName()
        defer {
            defaults.removePersistentDomain(forName: suite)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(enabled, forKey: "recordingEnabled")
        defaults.set(until, forKey: "pauseUntil")
        defaults.set("", forKey: "excludedApps")
        defaults.set(true, forKey: "excludedApps.explicit")
        defaults.set(true, forKey: "history.keepDuplicates")
        write("old", to: board)
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "fixture",
                             deferHistory: true, settingsDefaults: defaults, updateChannelEnabled: false,
                             testClipboardAccess: access)
        model.beginStartupObservation()
        await body(model, board)
        await model.prepareForTermination()
    }

    private func write(_ value: String, to board: NSPasteboard, marker: String? = nil) {
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(value, forType: .string))
        if let marker { XCTAssertTrue(item.setString("1", forType: .init(marker))) }
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
    }

    private func texts(_ model: AppModel) -> [String] {
        model.library.visible.compactMap { $0.content?.value.text }
    }

    func testOneTimeCodesRemainVisible() {
        for text in ["019238", "Одноразовый код 019238", "Your verification code is 019238"] {
            XCTAssertFalse(ClipboardSecretFilter.shouldSkip([ClipItem(representations: [:], text: text)]))
        }
    }

    func testSecretFilterRecognizesOnlyStructuredText() {
        let payload = String(repeating: "X", count: 32)
        func skip(_ text: String) -> Bool {
            ClipboardSecretFilter.shouldSkip([ClipItem(representations: [:], text: text)])
        }
        XCTAssertTrue(skip("🔒\n-----BEGIN PRIVATE KEY-----\r\n" + payload))
        XCTAssertTrue(skip("-----BEGIN OPENSSH PRIVATE KEY-----\n" + payload))
        XCTAssertTrue(skip("Authorization: bEaReR\t" + payload))
        XCTAssertTrue(skip("credential: " + "ghp_" + String(repeating: "A", count: 36)))
        XCTAssertTrue(skip("credential: " + "github_" + "pat_" + String(repeating: "A", count: 48)))
        XCTAssertTrue(skip("field=" + "ya" + "29." + payload))
        XCTAssertTrue(skip("eyJ" + String(repeating: "A", count: 12) + "." + payload + "." + payload))
        XCTAssertTrue(skip("\"api_key\": \"" + payload + "\""))
        XCTAssertFalse(skip("-----BEGIN PUBLIC KEY-----\n" + payload))
        XCTAssertFalse(skip("-----BEGIN PRIVATE KEY-----"))
        XCTAssertFalse(skip("Bearer placeholder"))
        XCTAssertFalse(skip("cupbearer " + payload))
        XCTAssertFalse(skip(payload))
        XCTAssertFalse(skip("ordinary synthetic passphrase"))
        let alternate = ClipItem(representations: ["public.url": Data(("Bearer " + payload).utf8)], text: "title")
        XCTAssertTrue(ClipboardSecretFilter.shouldSkip([alternate]))
    }

    func testSecretFilterLargeTextPreservesFormatAndUnicodeMatching() {
        let payload = String(repeating: "X", count: 32)
        func skip(_ text: String) -> Bool {
            ClipboardSecretFilter.shouldSkip([ClipItem(representations: [:], text: text)])
        }
        let ordinary = String(repeating: "The public key guide uses example tokens.\n", count: 150)
        let examples = [
            "-----BEGIN OPENSSH PRIVATE KEY-----\n" + payload,
            "bEaReR\t" + payload,
            "ghp_" + String(repeating: "X", count: 36),
            "github_" + "pat_" + String(repeating: "X", count: 40),
            "ya" + "29." + String(payload.prefix(24)),
            "eyJ" + String(repeating: "X", count: 12) + "." + payload + "." + payload,
            "AcCeSs_Token=" + payload,
        ]
        for example in examples {
            XCTAssertTrue(skip(ordinary + example))
        }
        XCTAssertTrue(skip(examples[4]))
        XCTAssertFalse(skip(ordinary))
        XCTAssertFalse(skip(ordinary + "cupbearer " + payload))
        XCTAssertTrue(skip(ordinary + "Пример. API_Key=" + payload))
        XCTAssertTrue(skip(ordinary + "Пример. acceſs_token=" + payload))
        XCTAssertFalse(skip(ordinary + "Пример. public_key=" + payload))
    }

    func testLargeSpacedTextStillChecksPayloadsAtBothEdges() {
        let repeated = String(repeating: "Пример abc 🐦\t123456\n", count: 300)
        let minimum = String(repeating: "A", count: 24)
        func skip(_ text: String) -> Bool {
            ClipboardSecretFilter.shouldSkip([ClipItem(representations: [:], text: text)])
        }
        XCTAssertFalse(skip(repeated))
        XCTAssertFalse(skip(repeated + String(repeating: "A", count: 16)))
        for sample in ["Bearer " + minimum, "API_Key=" + minimum,
                       "eyJ" + String(repeating: "a", count: 8) + ".abcdefgh.abcdefghijklmnop",
                       "-----BEGIN PRIVATE KEY-----\r\n" + minimum] {
            XCTAssertTrue(skip(repeated + sample))
            XCTAssertTrue(skip(sample + "\n" + repeated))
        }
    }

    func testSecretFilterSkipsStartupAndLiveBatchesWithoutChangingClipboard() async throws {
        try await fixture(access: { true }) { model, board in
            let sample = "Bearer " + String(repeating: "X", count: 32)
            XCTAssertTrue(model.skipClipboardSecrets)
            self.write(String(repeating: "a", count: 20_000) + " " + sample, to: board)
            await model.captureAsync(sourceApplication: nil)
            await model.openInitialHistory()
            await model.waitForPendingEdits()
            XCTAssertTrue(model.library.visible.isEmpty)

            for asynchronous in [false, true] {
                let first = NSPasteboardItem(), second = NSPasteboardItem()
                first.setString("normal", forType: .string)
                second.setString(sample, forType: .string)
                board.clearContents()
                XCTAssertTrue(board.writeObjects([first, second]))
                let version = board.changeCount
                if asynchronous { await model.captureAsync(sourceApplication: nil) }
                else { model.capture(sourceApplication: nil) }
                await model.waitForPendingEdits()
                XCTAssertEqual(board.changeCount, version)
                XCTAssertEqual(board.pasteboardItems?.count, 2)
                XCTAssertTrue(board.pasteboardItems?.last?.string(forType: .string) == sample)
                XCTAssertTrue(model.library.visible.isEmpty)
            }

            model.skipClipboardSecrets = false
            await model.captureAsync(sourceApplication: nil)
            XCTAssertTrue(model.library.visible.isEmpty)
            self.write(sample, to: board, marker: "org.nspasteboard.ConcealedType")
            await model.captureAsync(sourceApplication: nil)
            XCTAssertTrue(model.library.visible.isEmpty)
            self.write(sample, to: board)
            await model.captureAsync(sourceApplication: nil)
            await model.waitForPendingEdits()
            XCTAssertEqual(model.library.visible.count, 1)
        }
    }

    func testEnablingFilterDropsStartupCopiesReadWithFilterOff() async throws {
        try await fixture(access: { true }) { model, board in
            model.skipClipboardSecrets = false
            self.write("Bearer " + String(repeating: "X", count: 32), to: board)
            await model.captureAsync(sourceApplication: nil)
            model.skipClipboardSecrets = true
            self.write("ordinary synthetic passphrase", to: board)
            await model.captureAsync(sourceApplication: nil)
            await model.openInitialHistory()
            await model.waitForPendingEdits()
            XCTAssertEqual(model.library.visible.count, 1)
            XCTAssertTrue(self.texts(model).first == "ordinary synthetic passphrase")
        }
    }

    func testPausedObserverSleepsUntilDeadlineAndIgnoresCopiesFromThePause() async throws {
        var permissionChecks = 0
        try await fixture(enabled: false, access: {
            permissionChecks += 1
            return true
        }) { model, board in
            await model.openInitialHistory()
            model.start()
            defer { model.mouse.stopForTermination() }
            model.pauseRecording(until: Date().addingTimeInterval(1.7))
            write("private during pause", to: board)
            try? await Task.sleep(for: .milliseconds(650))
            XCTAssertTrue(model.paused)
            XCTAssertEqual(permissionChecks, 0)
            for _ in 0..<90 where model.paused { try? await Task.sleep(for: .milliseconds(40)) }
            XCTAssertFalse(model.paused)
            XCTAssertTrue(texts(model).isEmpty)
            write("public after pause", to: board)
            for _ in 0..<75 where model.library.visible.isEmpty { try? await Task.sleep(for: .milliseconds(40)) }
            XCTAssertEqual(texts(model), ["public after pause"])
        }
    }

    func testManualPasteQueueStillNoticesClipboardReplacementWhilePaused() async throws {
        try await fixture(enabled: false) { model, board in
            await model.openInitialHistory()
            model.start()
            defer { model.mouse.stopForTermination() }
            let ids = (1...2).map { number in
                let id = UUID()
                let text = "Stored card \(number)"
                let value = ClipContent(kind: .text, text: text, source: "Fixture", deviceName: "Test",
                                        fingerprint: text)
                XCTAssertTrue(model.change(.insert(value), clip: id))
                return id
            }
            model.marked = Set(ids)
            model.startMarkedSequence()
            XCTAssertNotNil(model.sequenceSelectionID)
            XCTAssertTrue(model.paused)
            write("replacement during pause", to: board)
            for _ in 0..<75 where model.sequenceSelectionID != nil { try? await Task.sleep(for: .milliseconds(40)) }
            XCTAssertNil(model.sequenceSelectionID)
            XCTAssertEqual(Set(texts(model)), ["Stored card 1", "Stored card 2"])
        }
    }

    func testTimedPauseExpiresWithManualQueueAndUnchangedClipboard() async throws {
        try await fixture(access: { true }) { model, board in
            await model.openInitialHistory()
            let cards = ["Stored card one", "Stored card two"]
            model.marked = Set(cards.map { text in
                let id = UUID()
                let content = ClipContent(kind: .text, text: text, source: "Fixture", deviceName: "Test",
                                          fingerprint: text)
                XCTAssertTrue(model.change(.insert(content), clip: id))
                return id
            })

            model.start()
            defer { model.mouse.stopForTermination() }
            model.pauseRecording(until: Date().addingTimeInterval(1.7))
            let copy = DeferredPausedCopy()
            defer { withExtendedLifetime(copy) {} }
            let item = NSPasteboardItem()
            XCTAssertTrue(item.setDataProvider(copy, forTypes: [.string]))
            board.clearContents()
            XCTAssertTrue(board.writeObjects([item]))
            let version = board.changeCount
            model.startMarkedSequence()
            let queue = model.sequenceSelectionID
            XCTAssertNotNil(queue)

            try? await Task.sleep(for: .milliseconds(650))
            XCTAssertTrue(model.paused)
            XCTAssertEqual(copy.reads, 0)
            for _ in 0..<90 where model.paused { try? await Task.sleep(for: .milliseconds(40)) }
            XCTAssertFalse(model.paused)
            await model.waitForPendingEdits()
            XCTAssertEqual(board.changeCount, version)
            XCTAssertEqual(model.sequenceSelectionID, queue)
            XCTAssertEqual(copy.reads, 0)
            XCTAssertEqual(Set(texts(model)), Set(cards))

            write("Synthetic copy after pause", to: board)
            for _ in 0..<75 where texts(model).count == cards.count {
                try? await Task.sleep(for: .milliseconds(40))
            }
            XCTAssertEqual(Set(texts(model)), Set(cards + ["Synthetic copy after pause"]))
        }
    }

    func testOpeningPreservesReadCopiesAndUnpolledLastChangeOnlyOnce() async throws {
        try await fixture { model, board in
            await model.captureAsync(sourceApplication: nil)
            for value in ["one", "two"] {
                self.write(value, to: board)
                await model.captureAsync(sourceApplication: nil)
            }
            XCTAssertTrue(model.hasPendingWrites)
            XCTAssertTrue(self.texts(model).isEmpty)
            self.write("three", to: board)
            await model.openInitialHistory()
            await model.captureAsync(sourceApplication: nil)
            await model.captureAsync(sourceApplication: nil)
            await model.waitForPendingEdits()
            XCTAssertEqual(self.texts(model), ["three", "two", "one"])
        }
    }

    func testStartupRejectsMarkedAndAmbiguousCopiesAndInvalidatesQueuedBatches() async throws {
        try await fixture { model, board in
            self.write("queued", to: board)
            await model.captureAsync(sourceApplication: nil)
            model.excludedApps = "org.example.private"
            self.write("unknown", to: board)
            await model.captureAsync(sourceApplication: nil)
            model.excludedApps = ""
            await model.captureAsync(sourceApplication: nil)
            for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                           "org.nspasteboard.AutoGeneratedType", "org.lenta.internal"] {
                self.write("ignored", to: board, marker: marker)
                await model.captureAsync(sourceApplication: nil)
            }
            await model.openInitialHistory()
            await model.waitForPendingEdits()
            XCTAssertTrue(self.texts(model).isEmpty)
        }
    }

    func testDisabledAndTimedPauseConsumeChangesWithoutReplay() async throws {
        for deadline in [nil, Date().addingTimeInterval(3600)] as [Date?] {
            try await fixture(enabled: false, until: deadline) { model, board in
                self.write("paused", to: board)
                await model.captureAsync(sourceApplication: nil)
                await model.openInitialHistory()
                XCTAssertTrue(model.paused)
                if let deadline { XCTAssertTrue(model.resumeIfNeeded(now: deadline)) }
                else { model.toggleRecording() }
                await model.captureAsync(sourceApplication: nil)
                self.write("enabled", to: board)
                await model.captureAsync(sourceApplication: nil)
                await model.waitForPendingEdits()
                XCTAssertEqual(self.texts(model), ["enabled"])
            }
        }
    }

    func testRetryWaitsForStartupWriterAndRestoresDriveFolder() async throws {
        let suite = "org.lenta.recovery." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let local = root.appendingPathComponent("Local")
        let board = NSPasteboard.withUniqueName()
        defer {
            defaults.removePersistentDomain(forName: suite)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(true, forKey: "recordingEnabled")
        defaults.set("", forKey: "excludedApps")
        defaults.set(true, forKey: "excludedApps.explicit")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: local)
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "fixture",
                             deferHistory: true, settingsDefaults: defaults, updateChannelEnabled: false)
        model.beginStartupObservation()
        let expected = ["three", "two", "one"]
        for value in expected.reversed() {
            write(value, to: board)
            await model.captureAsync(sourceApplication: nil)
        }
        await model.openInitialHistory()
        XCTAssertTrue(model.temporaryStorage)
        XCTAssertEqual(model.driveLocation, .hidden)
        try FileManager.default.removeItem(at: local)
        let store = try LocalSecretStore(directory: local)
        let location = DriveLocation(folderID: "test-folder", name: "Team")
        try store.set(JSONEncoder().encode(location), account: "drive-location")
        XCTAssertTrue(model.hasPendingWrites)
        XCTAssertFalse(model.loadStorage(interactive: true))
        let recovered = await model.retryStorage()
        XCTAssertTrue(recovered)
        XCTAssertFalse(model.temporaryStorage)
        XCTAssertEqual(model.driveLocation, location)
        XCTAssertEqual((model.provider as? GoogleDriveProvider)?.location, location)
        XCTAssertEqual(texts(model), expected)
        await model.prepareForTermination()
        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "fixture",
                                settingsDefaults: defaults, updateChannelEnabled: false)
        XCTAssertEqual(texts(reopened), expected)
        await reopened.prepareForTermination()
    }

    func testOverflowKeepsNewestBatchesAndQuitFlushesThem() async throws {
        try await fixture { model, board in
            for index in 0..<33 {
                self.write("copy-\(index)", to: board)
                await model.captureAsync(sourceApplication: nil)
            }
            await model.openInitialHistory()
            await model.prepareForTermination()
            XCTAssertFalse(model.hasPendingWrites)
            XCTAssertEqual(Set(self.texts(model)), Set((1...32).map { "copy-\($0)" }))
            XCTAssertNotNil(model.error)
        }
    }
}
