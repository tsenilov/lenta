import XCTest
import AppKit
import LentaCore
@testable import Lenta

private final class InputProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var posted = 0
    private var suppressed = false
    private var ranOnMain = false

    func post() -> Bool {
        lock.lock(); defer { lock.unlock() }
        posted += 1
        ranOnMain = ranOnMain || Thread.isMainThread
        return posted == 1
    }
    func accept(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        suppressed = value
        ranOnMain = ranOnMain || Thread.isMainThread
    }
    func snapshot() -> (suppressed: Bool, posted: Int, ranOnMain: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (suppressed, posted, ranOnMain)
    }
}
private struct InputEventFixture: @unchecked Sendable { let event: CGEvent }

@MainActor private final class PausedArchiveCloud: SyncProvider, ArchiveCloudTransport {
    let displayName = "Synthetic archive"
    var objects: [String: Data] = [:]
    var waiting: CheckedContinuation<Void, Never>?
    private var holdFirst = true
    func list() async throws -> [RemoteObject] { [] }
    func download(_ object: RemoteObject) async throws -> Data { Data() }
    func upload(name: String, ciphertext: Data) async throws {}
    func archiveObjects(prefix: String) async throws -> [RemoteObject] {
        objects.keys.filter { $0.hasPrefix(prefix) }.map { RemoteObject(id: $0, name: $0) }
    }
    func archiveRead(_ object: RemoteObject) async throws -> Data {
        guard let bytes = objects[object.name] else { throw HistoryError.corruptRecord }; return bytes
    }
    func archiveWrite(name: String, bytes: Data) async throws {
        if holdFirst { holdFirst = false; await withCheckedContinuation { waiting = $0 } }
        objects[name] = bytes
    }
    func archiveRemove(_ object: RemoteObject) async throws { objects.removeValue(forKey: object.name) }
    func release() { holdFirst = false; waiting?.resume(); waiting = nil }
}

final class PerformanceImprovementTests: XCTestCase {
    private func occupyUI(for seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
    @MainActor func testInputPolicyAndFramesRunWhileTheUIThreadIsBusy() async throws {
        let probe = InputProbe()
        let framePosted = DispatchSemaphore(value: 0)
        let frames = WheelFramePump(post: { _, _ in
            if probe.post() { framePosted.signal() }
            return true
        })
        defer { frames.shutdown() }
        let input = WheelInputTap(options: .init(reverse: false, smooth: true, response: WheelTuning.response,
            speed: WheelTuning.speed, minimumStep: WheelTuning.minimumStep, frontPID: 1234, running: [1234], excluded: []), frames: frames, screenChanged: { _ in })
        defer { input.shutdown() }
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        event.setIntegerValueField(.eventTargetUnixProcessID, value: 1234)
        event.flags = []
        let fixture = InputEventFixture(event: event)
        let ready = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInteractive).async {
            let result = input.handle(type: .scrollWheel, event: fixture.event)
            probe.accept(result == nil)
            ready.signal()
        }
        // Blocking waits keep the main thread occupied without pumping its run loop.
        // The fake poster receives this copied fixture without installing a global event tap.
        let deadline = DispatchTime.now() + .seconds(2)
        XCTAssertEqual(ready.wait(timeout: deadline), .success, "Input policy must complete while the UI thread is busy")
        XCTAssertEqual(framePosted.wait(timeout: deadline), .success, "A frame must be posted while the UI thread is busy")
        let observed = probe.snapshot()
        XCTAssertTrue(observed.suppressed)
        XCTAssertFalse(observed.ranOnMain)
        frames.cancel()
        XCTAssertFalse(frames.active)
        let before = probe.snapshot().posted
        occupyUI(for: 0.040)
        XCTAssertEqual(probe.snapshot().posted, before)
    }
    @MainActor func testProductionCaptureAndQueuedFavoriteSurviveRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pb = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); pb.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: pb, deviceID: "performance")
        model.paused = false
        pb.clearContents(); pb.setString("Background save", forType: .string)
        await model.captureAsync(sourceApplication: nil)
        let id = try XCTUnwrap(model.clips.first?.id)
        model.requestChange(.favorite(true), clip: id)
        await model.waitForPendingEdits()
        let reopened = AppModel(testDirectory: root, pasteboard: pb, deviceID: "performance")
        XCTAssertEqual(reopened.clips.first?.content?.value.text, "Background save")
        XCTAssertTrue(reopened.replica.clips[id]!.isFavorite)
        pb.clearContents(); pb.setString("Background save", forType: .string)
        await model.captureAsync(sourceApplication: nil)
        XCTAssertEqual(model.clips.count, 1)
    }
    @MainActor func testIncrementalAppMetadataSeesDeletionAndCollectionChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: isolatedPasteboard(), deviceID: "performance"), id = UUID()
        _ = model.library
        let saved = await model.changeAsync(.insert(ClipContent(kind: .text, text: "A", source: "Test", deviceName: "Mac", fingerprint: "a")), clip: id)
        XCTAssertTrue(saved); XCTAssertEqual(model.library.visible.map(\.id), [id])
        model.requestChange(.favorite(true), clip: id)
        await model.waitForPendingEdits()
        XCTAssertEqual(model.library.favorites.map(\.id), [id])
        model.requestToggleFavorite(id); model.requestToggleFavorite(id)
        await model.waitForPendingEdits()
        XCTAssertTrue(model.replica.clips[id]!.isFavorite, "Two queued clicks toggle twice using committed state")
        model.requestChange(.delete, clip: id)
        await model.waitForPendingEdits()
        XCTAssertTrue(model.library.visible.isEmpty); XCTAssertTrue(model.library.favorites.isEmpty)
    }
    @MainActor func testRejectedCloudBackupCannotReleaseTheActiveArchive() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(testDirectory: directory, pasteboard: isolatedPasteboard()), cloud = PausedArchiveCloud()
        model.provider = cloud
        model.auth.connected = true
        let id = UUID()
        model.requestChange(.insert(ClipContent(kind: .text, text: "Synthetic", source: "Fixture", deviceName: "Mac", fingerprint: "backup")), clip: id)
        var accepted = 0, rejected = 0, busyAtRejection: Bool?
        let tasks = (0..<2).map { _ in
            Task { @MainActor in
                do {
                    try await model.saveArchiveToDrive(password: "Long recovery password")
                    accepted += 1
                } catch {
                    busyAtRejection = model.archiveBusy
                    rejected += 1
                }
            }
        }
        let deadline = Date().addingTimeInterval(5)
        while (cloud.waiting == nil || rejected == 0) && Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertNotNil(cloud.waiting, "The accepted backup reached the fake transport")
        XCTAssertEqual(rejected, 1, "The competing backup was rejected while its peer was still active")
        cloud.release()
        for task in tasks { await task.value }
        XCTAssertEqual(accepted, 1)
        XCTAssertEqual(rejected, 1)
        XCTAssertEqual(busyAtRejection, true)
        XCTAssertFalse(model.archiveBusy)
    }
    @MainActor func testBusyArchiveRejectsBeforeWaitingForEditsThatNeedItsLock() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: isolatedPasteboard()), id = UUID()
        model.change(.insert(ClipContent(kind: .text, text: "Keep", source: "Test", deviceName: "Mac", fingerprint: "keep")), clip: id)
        let cloud = PausedArchiveCloud()
        model.provider = cloud; model.auth.connected = true
        let backup = Task { try await model.saveArchiveToDrive(password: "Long recovery password") }
        let deadline = Date().addingTimeInterval(3)
        while cloud.waiting == nil && Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        guard cloud.waiting != nil else { try await backup.value; XCTFail("The owned synthetic upload must reach its barrier"); return }
        defer { cloud.release() }
        XCTAssertTrue(model.archiveBusy)
        model.requestChange(.favorite(true), clip: id)
        let safety = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            cloud.release()
        }
        defer { safety.cancel() }
        let start = ProcessInfo.processInfo.systemUptime
        var rejected = 0
        let file = root.appendingPathComponent("busy.lentabackup")
        do { try await model.exportArchive(to: file, password: "Long recovery password"); XCTFail("Busy archive must be rejected") } catch { rejected += 1 }
        do { try await model.restoreArchive(from: file, password: "Long recovery password"); XCTFail("Busy archive must be rejected") } catch { rejected += 1 }
        XCTAssertEqual(rejected, 2)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 0.1)
        cloud.release(); try await backup.value
        await model.waitForPendingEdits()
        XCTAssertTrue(model.replica.clips[id]!.isFavorite)
    }

    @MainActor func testTerminationWaitsOnlyForAcceptedLocalWritesAndRejectsNewEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: isolatedPasteboard()), id = UUID()
        model.change(.insert(ClipContent(kind: .text, text: "Keep", source: "Test", deviceName: "Mac", fingerprint: "keep")), clip: id)
        XCTAssertFalse(model.hasPendingWrites)
        model.requestChange(.favorite(true), clip: id)
        XCTAssertTrue(model.hasPendingWrites)
        model.beginTermination()
        model.requestChange(.delete, clip: id)
        await model.prepareForTermination()
        XCTAssertFalse(model.hasPendingWrites)
        let reopened = AppModel(testDirectory: root, pasteboard: isolatedPasteboard(), deviceID: model.deviceID)
        XCTAssertTrue(reopened.replica.clips[id]!.isFavorite)
        XCTAssertFalse(reopened.replica.clips[id]!.deleted)
    }

}
