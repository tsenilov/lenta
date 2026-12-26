import XCTest
import Sparkle
import LentaCore
@testable import Lenta

final class UpdateExerciseTests: XCTestCase {
    @MainActor func testUpdateProbeRequiresADisposableBundleAndProfile() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let profile = root.appendingPathComponent("home"), app = root.appendingPathComponent("stage/Lenta.app")
        let support = profile.appendingPathComponent("Library/Application Support")
        try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: profile, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(UpdateExercise.hasPrivateProfile(bundle: app, output: root.appendingPathComponent("status.json"),
                                                       profile: profile.path, support: support))
        XCTAssertFalse(UpdateExercise.hasPrivateProfile(bundle: URL(fileURLWithPath: "/Applications/Lenta.app"),
                                                        profile: profile.path, support: support))
        let neighbor = root.appendingPathComponent("home-neighbor/Library/Application Support")
        XCTAssertFalse(UpdateExercise.hasPrivateProfile(bundle: app, profile: profile.path, support: neighbor))
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside.json")
        XCTAssertFalse(UpdateExercise.hasPrivateProfile(bundle: app, output: outside, profile: profile.path, support: support))
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: profile.path)
        XCTAssertTrue(UpdateExercise.hasPrivateProfile(bundle: app, profile: profile.path, support: support))
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        XCTAssertFalse(UpdateExercise.hasPrivateProfile(bundle: app, profile: profile.path, support: support))
    }

    @MainActor func testSingleConfirmationCoversOnlyTheDisplayedVersion() {
        let updater = AppUpdateService()
        updater.offeredVersion = "1.1.0"
        var replies = [SPUUserUpdateChoice]()
        updater.presentOffer(at: .notDownloaded) { replies.append($0) }
        updater.installAndRestart(version: "1.0.0")
        XCTAssertTrue(replies.isEmpty)
        updater.installAndRestart(version: "1.1.0")
        updater.installAndRestart(version: "1.1.0")
        XCTAssertEqual(replies, [.install])
        XCTAssertTrue(updater.needsUpdateCleanupOnQuit)
        XCTAssertTrue(updater.canCancelUpdate)
        updater.showDownloadInitiated { XCTFail("Unexpected cancellation") }
        updater.showDownloadDidStartExtractingUpdate()
        XCTAssertTrue(updater.canCancelUpdate)
        updater.showReady { replies.append($0) }
        XCTAssertEqual(replies, [.install, .install])
        XCTAssertEqual(updater.stage, "installing")
        XCTAssertFalse(updater.needsUpdateCleanupOnQuit)
        XCTAssertFalse(updater.canCancelUpdate)
        updater.installAndRestart(version: "1.1.0")
        XCTAssertEqual(replies.count, 2)
        updater.showReady { replies.append($0) }
        XCTAssertEqual(replies.count, 2, "A later callback cannot reuse confirmation")
    }

    @MainActor func testCancellationCoversHandoffDownloadAndExtraction() {
        for phase in ["handoff", "downloading", "extracting"] {
            let service = AppUpdateService()
            service.offeredVersion = "2.0"
            var replies = [SPUUserUpdateChoice]()
            var cancelled = 0
            service.presentOffer(at: .notDownloaded) { replies.append($0) }
            service.installAndRestart(version: "2.0")
            if phase == "handoff" { service.cancelCurrentUpdate() }
            service.showDownloadInitiated { cancelled += 1 }
            if phase == "downloading" { service.cancelCurrentUpdate() }
            service.showDownloadDidStartExtractingUpdate()
            if phase == "extracting" { service.cancelCurrentUpdate() }
            XCTAssertFalse(service.canCancelUpdate)
            service.showReady { replies.append($0) }
            XCTAssertEqual(cancelled, phase == "extracting" ? 0 : 1)
            XCTAssertEqual(replies, [.install, .skip], phase)
        }
    }

    @MainActor func testQuitRevokesRelaunchBeforeDriverReturns() async {
        let service = AppUpdateService()
        service.offeredVersion = "2.0"
        var replies = [SPUUserUpdateChoice]()
        service.presentOffer(at: .downloaded) { replies.append($0) }
        service.installAndRestart(version: "2.0")
        service.revokeRelaunchForQuit()
        service.showReady { replies.append($0) }
        let settled = await service.settleUpdateForQuit()
        XCTAssertTrue(settled)
        XCTAssertEqual(replies, [.install, .skip])
    }

    @MainActor func testNewOfferFailureAndResumedSessionNeverInheritRelaunch() {
        for reason in ["changed", "failed", "dismissed", "resumed"] {
            let service = AppUpdateService()
            service.offeredVersion = "2.0"
            var replies = [SPUUserUpdateChoice]()
            service.presentOffer(at: .notDownloaded) { replies.append($0) }
            service.installAndRestart(version: "2.0")
            switch reason {
            case "changed": service.offeredVersion = "2.1"
            case "failed": service.showUpdaterError(CocoaError(.fileReadCorruptFile)) {}
            case "dismissed": service.dismissUpdateInstallation()
            default:
                service.presentOffer(at: .installing) { replies.append($0) }
            }
            if reason != "resumed" { service.showReady { replies.append($0) } }
            XCTAssertEqual(replies.filter { $0 == .install }.count, 1, reason)
        }
    }

    @MainActor func testCheckAndUpdateNeedNoThirdActionWhenSyncFinishes() async throws {
        let service = AppUpdateService()
        var busy = true
        service.syncInProgress = { busy }
        service.offeredVersion = "1.1"
        var replies = [SPUUserUpdateChoice]()
        service.presentOffer(at: .notDownloaded) { replies.append($0) }
        XCTAssertEqual(service.installTitle, L10n.tr("Обновить"))
        service.installAndRestart(version: "1.1")
        service.showReady { replies.append($0) }
        XCTAssertTrue(service.waitingForSync)
        XCTAssertFalse(service.hasInstallOffer)
        XCTAssertTrue(service.canCancelUpdate)
        XCTAssertEqual(replies, [.install])
        busy = false
        for _ in 0..<40 where service.waitingForSync { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(replies, [.install, .install])
        XCTAssertEqual(service.stage, "installing")
        XCTAssertFalse(service.waitingForSync)
    }

    @MainActor func testSyncWaitCannotOutliveApproval() {
        for reason in ["cancel", "quit", "timeout", "new", "storage", "dismissed"] {
            let service = AppUpdateService()
            service.syncInProgress = { true }
            service.offeredVersion = "1.1"
            var replies = [SPUUserUpdateChoice]()
            service.presentOffer(at: .installing) { replies.append($0) }
            service.installAndRestart(version: "1.1")
            XCTAssertTrue(service.waitingForSync)
            switch reason {
            case "cancel": service.cancelCurrentUpdate()
            case "quit": service.revokeRelaunchForQuit()
            case "new": service.offeredVersion = "1.2"
            case "storage": service.restartBlockReason = { "Storage busy" }
            case "dismissed": service.dismissUpdateInstallation()
            default: break
            }
            service.syncInProgress = { false }
            XCTAssertTrue(service.resumeAfterSync(version: "1.1", expired: reason == "timeout"))
            XCTAssertFalse(service.waitingForSync)
            if reason == "quit" || reason == "new" {
                XCTAssertFalse(service.hasInstallOffer)
                service.installAndRestart(version: reason == "new" ? "1.2" : "1.1")
            }
            XCTAssertFalse(replies.contains(.install), reason)
            if reason == "timeout" { XCTAssertTrue(service.hasInstallOffer) }
        }
    }

    @MainActor func testStorageIsRecheckedBeforeRestart() {
        let service = AppUpdateService()
        service.offeredVersion = "2.0"
        var replies = [SPUUserUpdateChoice]()
        service.presentOffer(at: .notDownloaded) { replies.append($0) }
        service.restartBlockReason = { "Storage busy" }
        service.installAndRestart(version: "2.0")
        XCTAssertTrue(replies.isEmpty)
        service.restartBlockReason = nil
        service.installAndRestart(version: "2.0")
        service.restartBlockReason = { "Storage busy" }
        service.showReady { replies.append($0) }
        XCTAssertEqual(service.status, "Storage busy")
        XCTAssertEqual(replies, [.install])
        XCTAssertTrue(service.needsUpdateCleanupOnQuit)
        service.restartBlockReason = nil
        service.installAndRestart(version: "2.0")
        XCTAssertEqual(replies, [.install, .install])
    }

    func testMeasureOnlyNewCompleteRegularArchiveForThisBuild() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let snapshot = try XCTUnwrap(ExerciseArchive(root: root, build: "40", size: 12))
        let file = root.appending(path: "new/Lenta 40/Lenta.zip")
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 11).write(to: file)
        XCTAssertNil(try snapshot.measuredBytes())
        try Data(count: 12).write(to: file)
        XCTAssertEqual(try snapshot.measuredBytes(), 12)
        let stale = try XCTUnwrap(ExerciseArchive(root: root, build: "40", size: 12))
        XCTAssertNil(try stale.measuredBytes())
        try files.createDirectory(at: root.appending(path: "ambiguous"), withIntermediateDirectories: false)
        XCTAssertNil(try snapshot.measuredBytes())
    }

    func testArchiveRejectsSymbolicLinksAndDifferentBuild() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let snapshot = try XCTUnwrap(ExerciseArchive(root: root, build: "40", size: 12))
        let destination = root.appending(path: "old/Lenta 39")
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data(count: 12).write(to: destination.appending(path: "Lenta.zip"))
        XCTAssertNil(try snapshot.measuredBytes())
        let fresh = try XCTUnwrap(ExerciseArchive(root: root, build: "40", size: 12))
        try files.createDirectory(at: root.appending(path: "new"), withIntermediateDirectories: false)
        try files.createSymbolicLink(at: root.appending(path: "new/Lenta 40"), withDestinationURL: destination)
        XCTAssertNil(try fresh.measuredBytes())
    }

    @MainActor func testOnlySettledResumedSessionAllowsOneNewCheck() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let service = AppUpdateService()
        let exercise = probe(service, file)
        var replies = [SPUUserUpdateChoice]()
        for stage in [SPUUserUpdateStage.notDownloaded, .installing, .downloaded] {
            exercise.offered(stage)
            service.showReady { replies.append($0) }
            XCTAssertFalse(exercise.takeFreshCheck())
            let verified = await exercise.finishDownloadOnly()
            XCTAssertFalse(verified)
            XCTAssertEqual(exercise.takeFreshCheck(), stage == .installing)
            XCTAssertFalse(exercise.takeFreshCheck())
        }
        XCTAssertEqual(replies, [.skip, .skip, .skip])
    }

    @MainActor func testResumedInstallationRequiresConfirmationWhileDownloadsCanBeDismissed() async {
        for stage in [SPUUserUpdateStage.notDownloaded, .downloaded, .installing] {
            let service = AppUpdateService()
            service.offeredVersion = "0.5.16"
            var replies = [SPUUserUpdateChoice]()
            service.presentOffer(at: stage) { replies.append($0) }
            if stage == .installing {
                XCTAssertEqual(service.stage, "ready")
                XCTAssertTrue(service.needsUpdateCleanupOnQuit)
                let settled = await service.settleUpdateForQuit()
                XCTAssertTrue(settled)
                XCTAssertEqual(replies, [.skip])
            } else {
                XCTAssertEqual(service.stage, "available")
                XCTAssertFalse(service.needsUpdateCleanupOnQuit)
                service.cancelCurrentUpdate()
                XCTAssertEqual(replies, [.dismiss])
            }
            service.beginUpdate()
            XCTAssertEqual(replies.count, 1)
        }
    }

    @MainActor func testQuitCancelsPreparedInstallBeforeClosingAndDrainsLocalWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root)
        let id = UUID()
        model.change(.insert(ClipContent(kind: .text, text: "Save before quit", source: "QA",
                                         deviceName: "Mac", fingerprint: id.uuidString)), clip: id)
        model.requestChange(.favorite(true), clip: id)
        XCTAssertTrue(model.hasPendingWrites)
        var cancelled = false
        model.updates.showReady { reply in
            XCTAssertEqual(reply, .skip)
            DispatchQueue.main.async { cancelled = true }
        }
        XCTAssertTrue(model.updates.needsUpdateCleanupOnQuit)
        let settled = await model.updates.settleUpdateForQuit()
        XCTAssertTrue(settled && cancelled)
        XCTAssertFalse(model.updates.needsUpdateCleanupOnQuit)
        await model.prepareForTermination()
        let read = AppModel(testDirectory: root, deviceID: model.deviceID)
        XCTAssertTrue(try XCTUnwrap(read.replica.clips[id]).isFavorite)
    }

    @MainActor func testQuitDoesNotCancelConfirmedInstallationOrDismissAnOffer() async {
        let service = AppUpdateService()
        service.stage = "available"
        service.cancelUpdate = { XCTFail("No download has started") }
        XCTAssertFalse(service.needsUpdateCleanupOnQuit)
        var replies = [SPUUserUpdateChoice]()
        service.showReady { replies.append($0) }
        service.beginUpdate()
        XCTAssertFalse(service.needsUpdateCleanupOnQuit)
        let settled = await service.settleUpdateForQuit()
        XCTAssertTrue(settled)
        XCTAssertEqual(replies, [.install])
    }

    @MainActor func testQuitDuringExtractionWaitsForReadyBeforeCancelling() async {
        let service = AppUpdateService()
        service.showDownloadDidStartExtractingUpdate()
        XCTAssertTrue(service.needsUpdateCleanupOnQuit)
        var replies = [SPUUserUpdateChoice]()
        DispatchQueue.main.async { service.showReady { replies.append($0) } }
        let settled = await service.settleUpdateForQuit()
        XCTAssertTrue(settled)
        XCTAssertEqual(replies, [.skip])
        XCTAssertFalse(service.needsUpdateCleanupOnQuit)
    }

    @MainActor func testQuitDuringDownloadAndImmediatelyAfterManualCancel() async {
        for manual in [true, false] {
            let service = AppUpdateService()
            var callbacks = 0
            service.showDownloadInitiated { DispatchQueue.main.async { callbacks += 1 } }
            if manual { service.cancelCurrentUpdate() }
            XCTAssertTrue(service.needsUpdateCleanupOnQuit)
            let settled = await service.settleUpdateForQuit()
            XCTAssertTrue(settled)
            XCTAssertFalse(service.needsUpdateCleanupOnQuit)
            XCTAssertEqual(callbacks, 1)
        }
    }

    @MainActor private func probe(_ service: AppUpdateService, _ file: URL) -> UpdateExercise {
        UpdateExercise(service: service, expected: "0.5.16", output: file)
    }

    @MainActor func testDownloadOnlyWritesSuccessAfterQueuedSkipAndKeepsReadyReceipt() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let service = AppUpdateService()
        service.downloadedBytes = 120
        service.expectedBytes = 120
        var replies = [SPUUserUpdateChoice]()
        service.showReady { reply in
            DispatchQueue.main.async {
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
                replies.append(reply)
            }
        }
        let success = await probe(service, file).finishDownloadOnly()
        XCTAssertTrue(success)
        service.beginUpdate()
        XCTAssertEqual(replies, [.skip])
        XCTAssertEqual(service.stage, "idle")
        let report = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String:Any])
        XCTAssertEqual(report["result"] as? String, "verified-download")
        XCTAssertEqual(report["stage"] as? String, "ready")
        XCTAssertEqual(report["downloadedBytes"] as? Int, 120)
    }

    @MainActor func testDownloadOnlyCancelsEmptyAndTruncatedTransfersWithoutSuccess() async throws {
        for size in [0, 119, 121] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            let service = AppUpdateService()
            service.downloadedBytes = UInt64(size)
            service.expectedBytes = 120
            var replies = [SPUUserUpdateChoice]()
            service.showReady { replies.append($0) }
            let success = await probe(service, file).finishDownloadOnly()
            XCTAssertFalse(success)
            XCTAssertEqual(replies, [.skip])
            let report = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String:Any])
            XCTAssertEqual(report["result"] as? String, size == 0 ? "empty-download" : "incomplete-download")
        }
    }

    @MainActor func testDownloadOnlyRejectsMissingReplyAndQueuedFailure() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let service = AppUpdateService()
        service.downloadedBytes = 120
        service.stage = "ready"
        let exercise = probe(service, file)
        let missing = await exercise.finishDownloadOnly()
        XCTAssertFalse(missing)
        service.showReady { _ in DispatchQueue.main.async { service.stage = "error" } }
        let failed = await exercise.finishDownloadOnly()
        XCTAssertFalse(failed)
        let report = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String:Any])
        XCTAssertEqual(report["result"] as? String, "cancellation-unconfirmed")
    }

    @MainActor func testErrorCodesDoNotIncludeErrorTextOrCustomDomain() {
        let underlying = NSError(domain: NSURLErrorDomain, code: -1001,
                                 userInfo: [NSLocalizedDescriptionKey: "private details"])
        let middle = NSError(domain: "untrusted name", code: 14, userInfo: [NSUnderlyingErrorKey: underlying])
        let error = NSError(domain: SUSparkleErrorDomain, code: 77, userInfo: [NSUnderlyingErrorKey: middle])
        XCTAssertEqual(UpdateExercise.errorCodes(error), "sparkle/77,other/14,url/-1001")
        let service = AppUpdateService()
        var codes: [String] = []
        service.exerciseFailure = { codes.append(UpdateExercise.errorCodes($0)) }
        service.showUpdaterError(error, acknowledgement: {})
        XCTAssertEqual(codes, ["sparkle/77,other/14,url/-1001"])
    }

    @MainActor func testFailureDiagnosticExcludesFreeFormFieldsAndSurvivesCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = AppUpdateService()
        service.stage = "unexpected\nmessage"
        service.setDriverStatus("do not log this")
        service.downloadedBytes = 17
        service.expectedBytes = 120
        var lines: [String] = []
        let exercise = UpdateExercise(service: service, expected: "private version", output: root,
                                      diagnostic: { lines.append($0) })
        let success = await exercise.finishDownloadOnly()
        XCTAssertFalse(success)
        XCTAssertEqual(lines, [
            "LENTA_UPDATE_PROBE result=cancellation-unavailable phase=unknown previous=none received=17 expected=120",
            "LENTA_UPDATE_PROBE result=receipt-write-failed phase=unknown previous=none received=17 expected=120"
        ])
    }

    @MainActor func testDownloadOnlyCannotReportSuccessWithoutWritingReceipt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = AppUpdateService()
        service.downloadedBytes = 120
        service.showReady { reply in XCTAssertEqual(reply, .skip) }
        let success = await probe(service, directory).finishDownloadOnly()
        XCTAssertFalse(success)
    }
}
