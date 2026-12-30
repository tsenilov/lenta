import AppKit
import XCTest
import LentaCore
@testable import Lenta

@MainActor private final class RecoveryDrive: SyncProvider {
    let displayName = "Test drive"
    var offline = false
    var listingError: URLError?
    var beforeOfflineError: (() -> Void)?
    var delayAcknowledgement = false
    var acknowledgementError: URLError?
    var acknowledgement: CheckedContinuation<Void, Never>?
    private(set) var requests = 0
    private(set) var uploads: [String] = []
    private var objects: [String: Data] = [:]

    func list() async throws -> [RemoteObject] {
        requests += 1
        if offline {
            beforeOfflineError?()
            throw URLError(.notConnectedToInternet)
        }
        if let listingError { throw listingError }
        return objects.keys.map { RemoteObject(id: $0, name: $0) }
    }

    func download(_ object: RemoteObject) async throws -> Data {
        try XCTUnwrap(objects[object.name])
    }

    func upload(name: String, ciphertext: Data) async throws {
        objects[name] = ciphertext
        uploads.append(name)
        if delayAcknowledgement {
            delayAcknowledgement = false
            await withCheckedContinuation { acknowledgement = $0 }
            if let acknowledgementError { throw acknowledgementError }
        }
    }
}

@MainActor final class SyncNetworkRecoveryTests: XCTestCase {
    private func wait(until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !ready(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(ready())
    }

    func testEmptyDrivePollsBackOffAndLocalEditRestoresRegularInterval() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let name = "Lenta.IdleDrive." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set(false, forKey: "mouse.enabled")
        defer {
            defaults.removePersistentDomain(forName: name)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac",
                             settingsDefaults: defaults, updateChannelEnabled: false)
        let drive = RecoveryDrive()
        model.provider = drive
        model.auth.connected = true
        model.start()
        defer { model.beginTermination() }
        await model.waitForPendingEdits()
        for delay: TimeInterval in [40, 80, 160, 300, 300] {
            await model.synchronize(automaticPoll: true, previousDelay: model.syncDelay)
            XCTAssertEqual(model.syncDelay, delay)
            XCTAssertTrue(model.hasScheduledSync)
        }
        XCTAssertTrue(drive.uploads.isEmpty)
        let content = ClipContent(kind: .text, text: "test", source: "Test", deviceName: "Mac", fingerprint: "test")
        XCTAssertTrue(model.change(.insert(content), clip: UUID()))
        await model.waitForPendingEdits()
        XCTAssertLessThanOrEqual(model.syncDelay, 20)
    }

    func testQuickExchangeReturnsToRegularPollingWhenIdleOrRetrying() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let name = "Lenta.QuickDrive." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set(false, forKey: "mouse.enabled")
        defaults.set(false, forKey: "settings.shared")
        defer {
            defaults.removePersistentDomain(forName: name)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac",
                             settingsDefaults: defaults, updateChannelEnabled: false)
        let drive = RecoveryDrive()
        model.provider = drive
        model.auth.connected = true
        model.start()
        defer { model.beginTermination() }
        await model.waitForPendingEdits()

        model.setSharesSettings(true)
        XCTAssertEqual(model.syncDelay, 0.5)
        await model.synchronize(automaticPoll: true, previousDelay: model.syncDelay)
        XCTAssertFalse(model.syncFailed)
        XCTAssertEqual(model.syncDelay, 20)
        XCTAssertTrue(model.hasScheduledSync)

        drive.listingError = URLError(.timedOut)
        await model.synchronize(automaticPoll: true, previousDelay: 2)
        XCTAssertTrue(model.syncFailed)
        XCTAssertFalse(model.syncWaitingForNetwork)
        XCTAssertEqual(model.syncDelay, 20)
        await model.synchronize(automaticPoll: true, previousDelay: model.syncDelay)
        XCTAssertEqual(model.syncDelay, 40)

        drive.listingError = nil
        drive.offline = true
        await model.synchronize(automaticPoll: true, previousDelay: 4)
        XCTAssertTrue(model.syncWaitingForNetwork)
        XCTAssertFalse(model.syncFailed)
        XCTAssertEqual(model.syncDelay, 20)
        XCTAssertTrue(model.hasScheduledSync)
        XCTAssertTrue(drive.uploads.isEmpty)
    }

    func testOfflineRetryCopyYieldsToWarningsAndClearsAfterManualRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac", updateChannelEnabled: false)
        let drive = RecoveryDrive()
        model.provider = drive
        model.auth.connected = true
        let view = PreferencesView(model: model, auth: model.auth)
        drive.offline = true
        await model.synchronize()
        XCTAssertEqual(view.driveBadge, .offline)
        XCTAssertEqual(view.driveStatusText(.offline), L10n.tr("Нет сети. Повторим автоматически"))
        XCTAssertEqual(view.driveSyncActionTitle, L10n.tr("Повторить"))

        model.migrationStatus = "Migration pending"
        XCTAssertEqual(view.driveStatusText(.offline), SidebarSyncBadge.offline.accessibilityValue)
        XCTAssertEqual(view.driveSyncActionTitle, L10n.tr("Синхронизировать сейчас"))
        model.migrationStatus = ""
        model.auth.signingIn = true
        XCTAssertNil(view.driveBadge)
        model.auth.signingIn = false

        drive.offline = false
        await model.synchronize()
        XCTAssertFalse(model.syncWaitingForNetwork)
        XCTAssertEqual(view.driveSyncActionTitle, L10n.tr("Синхронизировать сейчас"))
        XCTAssertFalse(model.syncFailed)
        model.syncSummary = "Fixture error"
        model.syncFailed = true
        XCTAssertEqual(view.driveBadge, .failed)
        XCTAssertEqual(view.driveStatusText(.failed), "Fixture error")
    }

    func testOneRecoveryPollPreservesBackoffAndLocalEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "mouse.enabled")
        defaults.set(false, forKey: "mouse.enabled")
        defer {
            defaults.set(previous, forKey: "mouse.enabled")
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac", updateChannelEnabled: false)
        let drive = RecoveryDrive()
        model.provider = drive
        model.auth.connected = true
        model.start()
        defer { model.beginTermination() }
        await model.waitForPendingEdits()
        drive.offline = true
        await model.synchronize(automaticPoll: true, previousDelay: 80)
        XCTAssertTrue(model.syncWaitingForNetwork)
        XCTAssertEqual(model.syncDelay, 160)
        model.networkPathChanged(available: true)
        let id = UUID()
        let content = ClipContent(kind: .text, text: "Offline", source: "Test", deviceName: "Mac", fingerprint: "offline")
        XCTAssertTrue(model.change(.insert(content), clip: id))
        XCTAssertEqual(model.syncDelay, 160)
        model.onboardingDriveFolder = true
        model.networkPathChanged(available: false)
        model.networkPathChanged(available: true)
        model.onboardingDriveFolder = false
        try await Task.sleep(for: .milliseconds(750))
        XCTAssertEqual(drive.requests, 1)
        model.networkPathChanged(available: false)
        model.networkPathChanged(available: true)
        model.networkPathChanged(available: false)
        try await Task.sleep(for: .milliseconds(750))
        XCTAssertEqual(drive.requests, 1)
        XCTAssertEqual(model.syncDelay, 160)
        drive.offline = false
        for _ in 0..<4 { model.networkPathChanged(available: true) }
        try await wait { drive.requests >= 2 && !model.syncing }
        XCTAssertFalse(model.syncWaitingForNetwork)
        XCTAssertFalse(model.syncFailed)
        XCTAssertEqual(drive.uploads.count, 1)
        XCTAssertEqual(model.syncDelay, 20)
        model.networkPathChanged(available: false)
        model.networkPathChanged(available: true)
        try await Task.sleep(for: .milliseconds(750))
        XCTAssertEqual(drive.requests, 2)
        XCTAssertTrue(model.hasScheduledSync)
        await model.prepareForTermination()
        model.networkPathChanged(available: false)
        model.networkPathChanged(available: true)
        XCTAssertFalse(model.hasScheduledSync)
    }

    func testDisconnectDuringNetworkRecoveryDelayPreservesLocalEdit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "mouse.enabled")
        defaults.set(false, forKey: "mouse.enabled")
        defer {
            defaults.set(previous, forKey: "mouse.enabled")
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac", updateChannelEnabled: false)
        let drive = RecoveryDrive()
        model.provider = drive
        model.auth.connected = true
        model.start()
        defer { model.beginTermination() }
        await model.waitForPendingEdits()
        model.networkPathChanged(available: false)
        drive.offline = true
        await model.synchronize(automaticPoll: true, previousDelay: 80)
        XCTAssertTrue(model.syncWaitingForNetwork)
        XCTAssertEqual(drive.requests, 1)

        let id = UUID()
        let content = ClipContent(kind: .text, text: "Synthetic offline edit", source: "Test", deviceName: "Mac",
                                  fingerprint: "synthetic-offline-edit")
        XCTAssertTrue(model.change(.insert(content), clip: id))
        XCTAssertTrue(model.change(.favorite(true), clip: id))
        drive.offline = false
        model.networkPathChanged(available: true)
        XCTAssertTrue(model.hasScheduledSync)
        try model.disconnectGoogleDrive()

        try await Task.sleep(for: .milliseconds(750))
        XCTAssertFalse(model.auth.connected)
        XCTAssertFalse(model.hasScheduledSync)
        XCTAssertEqual(drive.requests, 1)
        XCTAssertTrue(drive.uploads.isEmpty)
        XCTAssertEqual(model.replica.clips[id]?.content?.value.text, content.text)
        XCTAssertEqual(model.replica.clips[id]?.isFavorite, true)
        await model.prepareForTermination()

        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac", updateChannelEnabled: false)
        XCTAssertEqual(reopened.replica.clips[id]?.content?.value.text, content.text)
        XCTAssertEqual(reopened.replica.clips[id]?.isFavorite, true)
        await reopened.prepareForTermination()
    }

    func testReconnectBeforeLateOfflineError() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let previous = UserDefaults.standard.object(forKey: "mouse.enabled")
        defer { UserDefaults.standard.set(previous, forKey: "mouse.enabled") }
        UserDefaults.standard.set(false, forKey: "mouse.enabled")
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac", updateChannelEnabled: false)
        let drive = RecoveryDrive()
        model.provider = drive
        model.auth.connected = true
        model.start()
        defer { model.beginTermination() }
        model.networkPathChanged(available: false)
        drive.offline = true
        drive.beforeOfflineError = { [weak model] in model?.networkPathChanged(available: true) }
        await model.synchronize(automaticPoll: true, previousDelay: 160)
        drive.offline = false
        try await wait { drive.requests == 2 && !model.syncing }
        XCTAssertFalse(model.syncWaitingForNetwork)
    }

    func testLostUploadAcknowledgementReconcilesOnReconnect() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let name = "Lenta.LostAck." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set(false, forKey: "mouse.enabled")
        defer {
            defaults.removePersistentDomain(forName: name)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac",
                             settingsDefaults: defaults, updateChannelEnabled: false)
        let drive = RecoveryDrive()
        model.provider = drive
        model.auth.connected = true
        model.start()
        defer { model.beginTermination() }
        await model.waitForPendingEdits()
        let id = UUID()
        let clip = ClipContent(kind: .text, text: "Sample", source: "Test", deviceName: "Mac", fingerprint: "sample")
        XCTAssertTrue(model.change(.insert(clip), clip: id))
        drive.delayAcknowledgement = true
        drive.acknowledgementError = URLError(.networkConnectionLost)
        let exchange = Task { await model.synchronize() }
        try await wait { drive.acknowledgement != nil }
        model.networkPathChanged(available: false)
        try XCTUnwrap(drive.acknowledgement).resume()
        await exchange.value
        XCTAssertTrue(model.syncWaitingForNetwork)
        XCTAssertFalse(model.syncFailed)
        XCTAssertEqual(drive.uploads.count, 1)
        XCTAssertTrue(model.change(.favorite(true), clip: id))
        model.networkPathChanged(available: true)
        try await wait { model.lastSyncedAt != nil && !model.syncing }
        XCTAssertFalse(model.syncWaitingForNetwork)
        XCTAssertEqual(model.replica.clips[id]?.isFavorite, true)
        XCTAssertEqual(drive.uploads.count, 2)
        XCTAssertEqual(Set(drive.uploads).count, 2)
        await model.prepareForTermination()
    }

    func testCallerCancellationDuringUploadPreservesEditsAndAllowsReconciliation() async throws {
        for wasOffline in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let board = NSPasteboard.withUniqueName()
            let defaults = UserDefaults.standard
            let previous = defaults.object(forKey: "mouse.enabled")
            defaults.set(false, forKey: "mouse.enabled")
            defer {
                defaults.set(previous, forKey: "mouse.enabled")
                board.releaseGlobally()
                try? FileManager.default.removeItem(at: root)
            }
            let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac", updateChannelEnabled: false)
            let drive = RecoveryDrive()
            model.provider = drive
            model.auth.connected = true
            model.start()
            defer { model.beginTermination() }
            await model.waitForPendingEdits()
            if wasOffline {
                drive.offline = true
                await model.synchronize(automaticPoll: true, previousDelay: 80)
                drive.offline = false
                XCTAssertEqual(model.syncDelay, 160)
            }
            let id = UUID()
            let content = ClipContent(kind: .text, text: "Local", source: "Test", deviceName: "Mac", fingerprint: "local")
            XCTAssertTrue(model.change(.insert(content), clip: id))
            XCTAssertTrue(model.change(.favorite(true), clip: id))
            let operations = model.replica.operations
            drive.delayAcknowledgement = true
            if wasOffline { drive.acknowledgementError = URLError(.timedOut) }
            let exchange = Task { await model.synchronize() }
            try await wait { drive.acknowledgement != nil }
            let acknowledgement = try XCTUnwrap(drive.acknowledgement)
            if wasOffline { model.status = "Newer local message" }
            exchange.cancel()
            acknowledgement.resume()
            await exchange.value

            XCTAssertFalse(model.syncing)
            XCTAssertFalse(model.syncFailed)
            XCTAssertNil(model.lastSyncedAt)
            XCTAssertEqual(model.syncWaitingForNetwork, wasOffline)
            XCTAssertEqual(model.syncDelay, wasOffline ? 160 : 20)
            XCTAssertTrue(model.hasScheduledSync)
            XCTAssertEqual(model.syncSummary, wasOffline ? L10n.tr("Ждём сеть") : L10n.tr("Ожидаем обмена"))
            XCTAssertEqual(model.status, wasOffline ? "Newer local message" : "Google Drive · " + model.syncSummary)
            XCTAssertEqual(model.replica.operations, operations)
            XCTAssertEqual(drive.uploads.count, 1)

            await model.synchronize()
            XCTAssertNotNil(model.lastSyncedAt)
            XCTAssertFalse(model.syncWaitingForNetwork)
            XCTAssertEqual(drive.uploads.count, 2)
            XCTAssertEqual(Set(drive.uploads).count, 2)
            XCTAssertEqual(model.replica.clips[id]?.isFavorite, true)
        }
    }

    func testExitDuringDelayedUploadKeepsEditsAndDoesNotRepublishAfterRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac")
        let drive = RecoveryDrive()
        model.provider = drive
        model.auth.connected = true
        let id = UUID()
        let content = ClipContent(kind: .text, text: "Local", source: "Test", deviceName: "Mac", fingerprint: "local")
        XCTAssertTrue(model.change(.insert(content), clip: id))
        drive.delayAcknowledgement = true
        let exchange = Task { await model.synchronize() }
        try await wait { drive.acknowledgement != nil }
        let acknowledgement = try XCTUnwrap(drive.acknowledgement)
        XCTAssertThrowsError(try model.disconnectGoogleDrive())
        XCTAssertTrue(model.auth.connected)
        model.requestChange(.favorite(true), clip: id)
        await model.prepareForTermination()
        acknowledgement.resume()
        await exchange.value
        XCTAssertNil(model.lastSyncedAt)
        XCTAssertFalse(model.syncing)
        XCTAssertFalse(model.hasScheduledSync)
        XCTAssertEqual(drive.uploads.count, 1)

        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac")
        XCTAssertEqual(reopened.replica.clips[id]?.isFavorite, true)
        reopened.provider = drive
        reopened.auth.connected = true
        for _ in 0..<2 { await reopened.synchronize() }
        XCTAssertFalse(reopened.syncFailed)
        XCTAssertEqual(reopened.replica.visible.map(\.id), [id])
        XCTAssertEqual(reopened.replica.clips[id]?.isFavorite, true)
        XCTAssertEqual(drive.uploads.count, 2)
        XCTAssertEqual(Set(drive.uploads).count, 2)
        try reopened.disconnectGoogleDrive()
        XCTAssertFalse(reopened.auth.connected)
    }
}
