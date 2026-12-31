import XCTest
import AppKit
import Darwin
import Sparkle
import SwiftUI
import LentaCore
import ImageIO
import UniformTypeIdentifiers
@testable import Lenta

final class PolishTests: XCTestCase {
    @MainActor func testTwoLargePhotosCopiedAsFinderFilesAreCapturedAndPasted() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pb = NSPasteboard.withUniqueName(), recording = UserDefaults.standard.object(forKey: "recordingEnabled")
        defer { try? FileManager.default.removeItem(at: directory); pb.releaseGlobally(); UserDefaults.standard.set(recording, forKey: "recordingEnabled") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1000, pixelsHigh: 1000, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4000, bitsPerPixel: 32))
        arc4random_buf(bitmap.bitmapData!, 4_000_000)
        let first = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(first.count, 2_000_000)
        let other = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1000, pixelsHigh: 1000, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4000, bitsPerPixel: 32))
        arc4random_buf(other.bitmapData!, 4_000_000)
        let second = try XCTUnwrap(other.representation(using: .png, properties: [:]))
        XCTAssertNotEqual(first, second, "Fixture must contain two different photographs")
        let one = directory.appendingPathComponent("one.png"), two = directory.appendingPathComponent("two.png")
        try first.write(to: one); try second.write(to: two)
        let model = AppModel(testDirectory: directory.appendingPathComponent("storage"), pasteboard: pb)
        if model.paused { model.toggleRecording() }
        pb.clearContents(); XCTAssertTrue(pb.writeObjects([one as NSURL, two as NSURL]))
        model.capture(sourceApplication: nil)
        XCTAssertEqual(model.clips.count, 2); XCTAssertTrue(model.clips.allSatisfy { $0.content?.value.kind == .image })
        let saved = try XCTUnwrap(model.clips.first(where: { $0.content?.value.text == "one.png" }))
        XCTAssertTrue(model.copy(saved)); XCTAssertEqual(pb.data(forType: .png), first)
        XCTAssertEqual(AppModel(testDirectory: directory.appendingPathComponent("storage")).clips.count, 2)
    }
    @MainActor func testInlineUpdateDriverReportsProgressAndInvokesExplicitActions() {
        let service = AppUpdateService()
        var cancelled = false, installed = false, acknowledged = false
        service.showDownloadInitiated { cancelled = true }
        service.showDownloadDidReceiveExpectedContentLength(100)
        service.showDownloadDidReceiveData(ofLength: 30)
        service.showDownloadDidReceiveData(ofLength: 20)
        XCTAssertEqual(service.progress, 0.5)
        service.cancelCurrentUpdate(); XCTAssertTrue(cancelled)
        service.showReady(toInstallAndRelaunch: { installed = $0 == .install })
        XCTAssertFalse(installed); XCTAssertEqual(service.stage, "ready")
        service.beginUpdate(); XCTAssertTrue(installed)
        var replies = 0
        service.showReady(toInstallAndRelaunch: { choice in
            replies += 1
            XCTAssertEqual(choice, .skip, "Sparkle cancels an already prepared installation with this choice")
        })
        service.cancelCurrentUpdate()
        service.beginUpdate()
        XCTAssertEqual(replies, 1, "The cancelled Sparkle reply can only be invoked once")
        service.showUpdateNotFoundWithError(NSError(domain: "fixture", code: 0)) { acknowledged = true }
        XCTAssertTrue(acknowledged); XCTAssertEqual(service.status, L10n.tr("Установлена актуальная версия {0}", arguments: [service.currentVersion]))
    }
    @MainActor func testEmptyCollectionNativeReorderKeepsColorsAndPersists() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(testDirectory: directory)
        try model.createCollection("Работа"); try model.createCollection("Личное")
        XCTAssertEqual(model.collections.count, 2); XCTAssertTrue(model.clips.isEmpty)
        let before = model.collectionColor("Работа")
        let target = ClipDropView(frame: .zero); target.collectionName = "Личное"
        target.receiveCollection = { model.moveCollection($0, onto: "Личное") }
        let pb = NSPasteboard.withUniqueName(); defer { pb.releaseGlobally() }
        pb.setString("org.lenta.collection:Работа", forType: .string)
        XCTAssertTrue(target.accept(pb)); XCTAssertEqual(model.collections, ["Работа", "Личное"])
        XCTAssertTrue(target.accept(pb)); XCTAssertEqual(model.collections, ["Личное", "Работа"], "The same drop moves a first collection below its target")
        XCTAssertEqual(model.collectionColor("Работа"), before)
        XCTAssertEqual(AppModel(testDirectory: directory).collections, model.collections)
    }

    @MainActor func testCardDragWithCollectionMarkerTextGoesToCardHandler() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let savedOrder = defaults.object(forKey: "collections.byName")
        let savedDragIDs = ClipReference.localDragIDs
        defer {
            try? FileManager.default.removeItem(at: directory)
            pasteboard.releaseGlobally()
            defaults.set(savedOrder, forKey: "collections.byName")
            ClipReference.localDragIDs = savedDragIDs
        }

        let model = AppModel(testDirectory: directory, pasteboard: pasteboard)
        model.orderCollectionsByName = false
        try model.createCollection("Работа", select: false)
        try model.createCollection("Дом", select: false)
        let initialOrder = model.collections
        XCTAssertEqual(Set(initialOrder), ["Работа", "Дом"])

        let first = UUID(), second = UUID()
        let marker = "org.lenta.collection:Работа"
        let markerContent = ClipContent(kind: .text, text: marker, source: "Test", deviceName: "Mac", fingerprint: first.uuidString)
        let otherContent = ClipContent(kind: .text, text: "Other card", source: "Test", deviceName: "Mac", fingerprint: second.uuidString)
        XCTAssertTrue(model.change(.insert(markerContent), clip: first))
        XCTAssertTrue(model.change(.insert(otherContent), clip: second))

        let target = ClipDropView(frame: .zero)
        target.collectionName = "Дом"
        var cardDrops: [[UUID]] = []
        var collectionDrops: [String] = []
        target.receive = { ids in
            cardDrops.append(ids)
            return model.requestDrop(ids, into: "Дом")
        }
        target.receiveCollection = { name in
            collectionDrops.append(name)
            return model.moveCollection(name, onto: "Дом")
        }

        let reference = ClipReference(id: first)
        let item = ClipboardTransfer.dragItem(reference, content: markerContent)
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([item]))
        XCTAssertEqual(pasteboard.string(forType: .string), marker)
        XCTAssertTrue(target.accept(pasteboard))
        await model.waitForPendingEdits()
        XCTAssertEqual(cardDrops, [[first]])
        XCTAssertTrue(collectionDrops.isEmpty)
        XCTAssertEqual(model.collections, initialOrder)
        XCTAssertEqual(model.records(in: "Дом").map(\.id), [first])

        let groupedItem = ClipboardTransfer.dragItem(reference, content: markerContent)
        let references = [reference, ClipReference(id: second), reference]
        let type = NSPasteboard.PasteboardType(UTType.lentaClipReference.identifier)
        XCTAssertTrue(groupedItem.setData(try JSONEncoder().encode(references), forType: type))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([groupedItem]))
        XCTAssertTrue(target.accept(pasteboard))
        await model.waitForPendingEdits()
        XCTAssertEqual(cardDrops, [[first], [first, second]])
        XCTAssertTrue(collectionDrops.isEmpty)
        XCTAssertEqual(model.collections, initialOrder)
        XCTAssertEqual(Set(model.records(in: "Дом").map(\.id)), [first, second])

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString(marker, forType: .string))
        XCTAssertTrue(target.accept(pasteboard))
        XCTAssertEqual(cardDrops, [[first], [first, second]])
        XCTAssertEqual(collectionDrops, ["Работа"])
        XCTAssertEqual(model.collections, Array(initialOrder.reversed()))
    }

    @MainActor func testRetentionProtectsFavoritesCollectionsAndCountsBytes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let previous = UserDefaults.standard.object(forKey: "retentionDays")
        defer { try? FileManager.default.removeItem(at: directory); UserDefaults.standard.set(previous, forKey: "retentionDays") }
        UserDefaults.standard.removeObject(forKey: "retentionDays")
        let model = AppModel(testDirectory: directory, deviceID: "local")
        XCTAssertEqual(model.retentionDays, 0)
        let old = Date().addingTimeInterval(-40 * 86400)
        let ids = (0..<4).map { _ in UUID() }
        for (index, id) in ids.enumerated() {
            let content = ClipContent(kind: .text, text: "Test", source: "Notes", deviceName: "Mac", copiedAt: old,
                                      fingerprint: "fixture-\(index)", representations: ["public.utf8-plain-text": Data(repeating: 65, count: 100)])
            model.change(.insert(content), clip: id)
        }
        model.change(.favorite(true), clip: ids[1]); model.change(.collection("Работа"), clip: ids[2])
        model.change(.touch(Date()), clip: ids[3])
        model.pruneHistory(); XCTAssertEqual(model.historyCount(on: "local"), 4)
        XCTAssertEqual(model.deviceStorage.first?.bytes, 400)
        model.retentionDays = 7
        await model.waitForPendingEdits()
        XCTAssertEqual(model.historyCount(on: "local"), 3)
        XCTAssertNil(model.replica.clips[ids[0]]?.content)
        XCTAssertEqual(model.deviceStorage.first?.count, 3); XCTAssertEqual(model.deviceStorage.first?.bytes, 300)
        model.pruneHistory(all: true)
        XCTAssertEqual(model.historyCount(on: "local"), 2)
        XCTAssertTrue(model.replica.visible.contains { $0.isFavorite })
        XCTAssertTrue(model.replica.visible.contains { $0.collection?.value == "Работа" })
        XCTAssertEqual(AppModel(testDirectory: directory, deviceID: "local").historyCount(on: "local"), 2)
    }

    @MainActor func testAccessibilityGrantIsNotVetoedByStaleCGPreflight() async {
        var ax = true, cg = false, prompts = 0, posts = 0
        let permission = PastePermission(scoped: false, accessibility: { ax }, preflight: { cg }, request: { prompts += 1; return false }, showSettings: {})
        XCTAssertTrue(permission.allowed)
        permission.requestAccess(); XCTAssertEqual(prompts, 0)
        let delivery = PasteDelivery(trusted: { permission.refresh() }, frontmost: { 42 }, keysHeld: { false }, activate: { _ in },
            post: { _ in posts += 1; return true }, pause: {})
        let result = await delivery.deliver(to: 42)
        XCTAssertEqual(result, .sent); XCTAssertEqual(posts, 1)
        ax = false; XCTAssertFalse(permission.refresh())
        cg = true; XCTAssertTrue(permission.refresh())
        cg = false; XCTAssertFalse(permission.refresh())
    }
    @MainActor func testNativeCardReorderPersistsAndNewCopiesStayFirst() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, deviceID: "sort-test")
        let ids = (0..<3).map { _ in UUID() }
        for (index, id) in ids.enumerated() {
            model.change(.insert(ClipContent(kind: .text, text: "Card \(index)", source: "Test", deviceName: "Mac",
                copiedAt: Date(timeIntervalSince1970: Double(index + 1)), fingerprint: id.uuidString)), clip: id)
        }
        XCTAssertEqual(model.clips.map(\.id), Array(ids.reversed()))
        let pb = NSPasteboard.withUniqueName(); defer { pb.releaseGlobally() }
        pb.setString("org.lenta.clip-reference:" + ids[2].uuidString, forType: .string)
        let target = CardReorderContainer(content: Text("Card"))
        target.receive = { model.moveCards($0, onto: ids[1]) }
        XCTAssertTrue(target.accept(pb)); XCTAssertEqual(model.clips.map(\.id), [ids[1], ids[2], ids[0]])
        XCTAssertEqual(AppModel(testDirectory: root, deviceID: "sort-test").clips.map(\.id), model.clips.map(\.id))
        let newest = UUID()
        model.change(.insert(ClipContent(kind: .text, text: "New copy", source: "Test", deviceName: "Mac", fingerprint: "new")), clip: newest)
        XCTAssertEqual(model.clips.map(\.id), [newest, ids[1], ids[2], ids[0]])
        XCTAssertFalse(model.moveCards([UUID()], onto: ids[0]))
        model.query = "Card 0"; XCTAssertEqual(model.clips.map(\.id), [ids[0]])
        model.query = ""
        let newestFirst = PreferencesView(model: model, auth: model.auth).historyNewestFirst
        let savedOrder = model.historyOrder
        XCTAssertFalse(newestFirst.wrappedValue)
        newestFirst.wrappedValue = true
        XCTAssertTrue(newestFirst.wrappedValue)
        XCTAssertEqual(model.historyOrder, savedOrder)
        XCTAssertEqual(model.clips.map(\.id), [newest, ids[2], ids[1], ids[0]])
        newestFirst.wrappedValue = false
        XCTAssertFalse(newestFirst.wrappedValue)
        XCTAssertEqual(model.clips.map(\.id), [newest, ids[1], ids[2], ids[0]])
        model.resetHistoryOrder()
        XCTAssertTrue(newestFirst.wrappedValue)
    }

    @MainActor func testManualResumeKeepsPausedClipboardPrivate() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let board = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let savedRecording = defaults.object(forKey: "recordingEnabled")
        let savedDeadline = defaults.object(forKey: "pauseUntil")
        defer {
            defaults.set(savedRecording, forKey: "recordingEnabled")
            defaults.set(savedDeadline, forKey: "pauseUntil")
            try? fileManager.removeItem(at: root)
            board.releaseGlobally()
        }

        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defaults.set(true, forKey: "recordingEnabled")
        defaults.removeObject(forKey: "pauseUntil")
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "manual-resume")
        let now = Date()
        model.pauseFor(minutes: 5, now: now)
        XCTAssertTrue(model.paused)
        XCTAssertNotNil(defaults.object(forKey: "pauseUntil"))
        board.clearContents()
        XCTAssertTrue(board.setString("private content during pause", forType: .string))

        model.toggleRecording()
        XCTAssertFalse(model.paused)
        XCTAssertNil(model.pauseUntil)
        XCTAssertNil(defaults.object(forKey: "pauseUntil"))
        model.capture(sourceApplication: nil)
        XCTAssertTrue(model.clips.isEmpty)

        board.clearContents()
        let freshCopy = "new content after manual resume"
        XCTAssertTrue(board.setString(freshCopy, forType: .string))
        model.capture(sourceApplication: nil)
        model.capture(sourceApplication: nil)
        XCTAssertEqual(model.clips.count, 1)
        XCTAssertEqual(model.clips.first?.content?.value.text, freshCopy)
        XCTAssertFalse(model.resumeIfNeeded(now: now.addingTimeInterval(301)))
    }

    @MainActor func testTimedPausePersistsAndNeverImportsContentCopiedDuringPause() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pb = NSPasteboard.withUniqueName(), defaults = UserDefaults.standard
        let oldRecording = defaults.object(forKey: "recordingEnabled"), oldDeadline = defaults.object(forKey: "pauseUntil")
        defer { try? FileManager.default.removeItem(at: root); pb.releaseGlobally(); defaults.set(oldRecording, forKey: "recordingEnabled"); defaults.set(oldDeadline, forKey: "pauseUntil") }
        let model = AppModel(testDirectory: root, pasteboard: pb, deviceID: "pause-test")
        let now = Date(); model.pauseFor(minutes: 5, now: now)
        XCTAssertTrue(model.paused); XCTAssertEqual(model.pauseUntil, now.addingTimeInterval(300))
        XCTAssertEqual(AppModel(testDirectory: root).pauseUntil, model.pauseUntil)
        pb.clearContents(); pb.setString("private content during pause", forType: .string)
        XCTAssertTrue(model.resumeIfNeeded(now: now.addingTimeInterval(301)))
        model.capture(sourceApplication: nil); XCTAssertTrue(model.clips.isEmpty)
        pb.clearContents(); pb.setString("new content after pause", forType: .string)
        model.capture(sourceApplication: nil); XCTAssertEqual(model.clips.count, 1)
        model.pauseFor(minutes: 5); model.toggleRecording()
        XCTAssertFalse(model.paused); XCTAssertNil(model.pauseUntil)
    }

    @MainActor
    func testReplacingTimedPauseKeepsClipboardPrivate() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pb = NSPasteboard.withUniqueName(), defaults = UserDefaults.standard
        let oldRecording = defaults.object(forKey: "recordingEnabled")
        let oldDeadline = defaults.object(forKey: "pauseUntil")
        defer {
            defaults.set(oldRecording, forKey: "recordingEnabled")
            defaults.set(oldDeadline, forKey: "pauseUntil")
            pb.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        defaults.removeObject(forKey: "pauseUntil")
        defaults.set(true, forKey: "recordingEnabled")

        let model = AppModel(testDirectory: root, pasteboard: pb, deviceID: "pause-test")
        let texts = { model.clips.map { $0.content?.value.text } }
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        func at(_ seconds: TimeInterval) -> Date { t.addingTimeInterval(seconds) }

        model.pauseFor(minutes: 5, now: t)
        XCTAssertTrue(model.paused)
        XCTAssertEqual(model.pauseUntil, at(300))

        model.pauseFor(minutes: 15, now: at(60))
        XCTAssertEqual(model.pauseUntil, at(960))
        XCTAssertEqual(defaults.object(forKey: "pauseUntil") as? Date, at(960))
        XCTAssertEqual(defaults.object(forKey: "recordingEnabled") as? Bool, false)

        XCTAssertFalse(model.resumeIfNeeded(now: at(300)))
        XCTAssertTrue(model.paused)
        pb.clearContents()
        XCTAssertTrue(pb.setString("private during pause", forType: .string))

        XCTAssertFalse(model.resumeIfNeeded(now: at(959)))
        XCTAssertTrue(model.paused)
        XCTAssertTrue(model.resumeIfNeeded(now: at(960)))
        XCTAssertFalse(model.resumeIfNeeded(now: at(960)))
        XCTAssertFalse(model.paused)
        XCTAssertNil(model.pauseUntil)
        XCTAssertNil(defaults.object(forKey: "pauseUntil"))
        XCTAssertEqual(defaults.object(forKey: "recordingEnabled") as? Bool, true)

        model.capture(sourceApplication: nil)
        XCTAssertTrue(texts().isEmpty, "Первый capture после паузы импортировал старый текст")

        let fresh = "copied after resume"
        pb.clearContents()
        XCTAssertTrue(pb.setString(fresh, forType: .string))
        for _ in 0..<2 {
            model.capture(sourceApplication: nil)
            XCTAssertEqual(texts(), [fresh])
        }
    }

    @MainActor func testRestoredPauseTakesPrecedenceOverEnabledRecordingInBothStorageModes() throws {
        let defaults = UserDefaults.standard
        let savedRecording = defaults.object(forKey: "recordingEnabled")
        let savedDeadline = defaults.object(forKey: "pauseUntil")
        defer {
            defaults.set(savedRecording, forKey: "recordingEnabled")
            defaults.set(savedDeadline, forKey: "pauseUntil")
        }
        let elapsed = Date(timeIntervalSinceReferenceDate: 3_600)
        let cases = [(false, elapsed), (true, elapsed), (false, Date.distantFuture), (true, Date.distantFuture)]
        for (temporary, deadline) in cases {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let board = NSPasteboard.withUniqueName()
            defer {
                board.releaseGlobally()
                try? FileManager.default.removeItem(at: root)
            }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if temporary {
                // A file in place of the local store forces the in-memory fallback.
                try Data().write(to: root.appendingPathComponent("Local"))
            }
            defaults.set(true, forKey: "recordingEnabled")
            defaults.set(deadline, forKey: "pauseUntil")
            let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "restored-pause")
            XCTAssertNil(model.fatalError)
            XCTAssertEqual(model.temporaryStorage, temporary)
            XCTAssertEqual(model.pauseUntil, deadline)
            XCTAssertTrue(model.paused)
            XCTAssertFalse(model.resumeIfNeeded(now: deadline.addingTimeInterval(-1)))

            board.clearContents()
            XCTAssertTrue(board.setString("during pause", forType: .string))
            XCTAssertTrue(model.resumeIfNeeded(now: deadline))
            XCTAssertFalse(model.paused)
            XCTAssertNil(defaults.object(forKey: "pauseUntil"))
            model.capture(sourceApplication: nil)
            XCTAssertTrue(model.clips.isEmpty)

            board.clearContents()
            XCTAssertTrue(board.setString("after pause", forType: .string))
            model.capture(sourceApplication: nil)
            XCTAssertEqual(model.clips.count, 1)
            XCTAssertEqual(model.clips.first?.content?.value.text, "after pause")
        }
    }

    @MainActor func testThumbnailPreservesPhotoOrientationAcrossRepeatedRequests() async throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 160, bitsPerPixel: 32))
        let cg = try XCTUnwrap(bitmap.cgImage), bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cg, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let content = ClipContent(kind: .image, text: "Photo", source: "Test", deviceName: "Mac", fingerprint: UUID().uuidString,
                                  representations: ["public.jpeg": bytes as Data])
        let id = UUID()
        let generated = await ClipThumbnail.image(id: id, content: content)
        let first = try XCTUnwrap(generated)
        // NSCache may discard entries between requests even while a caller retains the image.
        let requestedAgain = await ClipThumbnail.image(id: id, content: content)
        let second = try XCTUnwrap(requestedAgain)
        XCTAssertEqual(first.size, second.size)
        for preview in [first, second] {
            XCTAssertLessThanOrEqual(max(preview.size.width, preview.size.height), 600)
            XCTAssertEqual(preview.size.width / preview.size.height, 0.5, accuracy: 0.01)
        }
    }

}
