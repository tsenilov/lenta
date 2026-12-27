import XCTest
import AppKit
import SwiftUI
import CryptoKit
import UniformTypeIdentifiers
import LentaCore
@testable import Lenta

final class RegressionTests: XCTestCase {
    @MainActor func testQuickPreviewClosePreservesReentrantCallback() {
        let preview = QuickPreviewController()
        let close = Notification(name: NSWindow.willCloseNotification)
        var calls: [String] = []
        preview.registerCloseHandler {
            calls.append("first")
            preview.registerCloseHandler { calls.append("second") }
        }

        preview.windowWillClose(close)
        XCTAssertEqual(calls, ["first"])
        preview.windowWillClose(close)
        XCTAssertEqual(calls, ["first", "second"])
        preview.windowWillClose(close)
        XCTAssertEqual(calls, ["first", "second"])
    }

    @MainActor func testPermissionRefreshTracksGrantAndRevocationWithoutPrompts() {
        var granted = false, prompts = 0, opened = 0
        let permission = PastePermission(scoped: false, accessibility: { false }, preflight: { granted }, request: { prompts += 1; return true }, showSettings: { opened += 1 })
        XCTAssertFalse(permission.allowed)
        granted = true; XCTAssertTrue(permission.refresh())
        permission.requestAccess(); XCTAssertEqual(prompts, 0); XCTAssertEqual(opened, 0)
        granted = false; XCTAssertFalse(permission.refresh())
        permission.requestAccess(); XCTAssertEqual(prompts, 1); XCTAssertEqual(opened, 1)
        XCTAssertFalse(permission.allowed, "A prompt's return value alone must not fake an OS grant")
    }
    @MainActor func testActualDragRepresentationReachesNativeDropTargetAndPersists() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(testDirectory: directory), id = UUID()
        model.change(.insert(ClipContent(kind: .text, text: "Drag to favorite", source: "Test", deviceName: "Mac", fingerprint: "drag")), clip: id)
        let provider = ClipReference(id: id).itemProvider
        let bytes: Data = try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.lentaClipReference.identifier) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? HistoryError.corruptRecord) }
            }
        }
        let pb = NSPasteboard.withUniqueName(); defer { pb.releaseGlobally() }
        pb.setData(bytes, forType: NSPasteboard.PasteboardType(UTType.lentaClipReference.identifier))
        let target = ClipDropView(frame: .zero)
        target.receive = { model.acceptDrop($0, into: "Избранное") }
        XCTAssertTrue(target.accept(pb)); XCTAssertEqual(model.favoriteCount, 1)
        XCTAssertEqual(AppModel(testDirectory: directory).favoriteCount, 1)
        pb.clearContents(); pb.setString("unrelated copied text", forType: .string)
        XCTAssertFalse(target.accept(pb))
        pb.clearContents(); pb.setString("org.lenta.clip-reference:" + id.uuidString, forType: .string)
        XCTAssertTrue(target.accept(pb)); XCTAssertEqual(model.favoriteCount, 1)
    }
    @MainActor func testTwoIndependentMacsMergeExistingHistoryAndFavoritesWithoutKeyTransfer() async throws {
        let keyA = try Vault.randomKey(), keyB = try Vault.randomKey(), cloud = AccountCloud()
        let pairingA = P256.KeyAgreement.PrivateKey(), pairingB = P256.KeyAgreement.PrivateKey()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = try HistorySession(device: "mac-a", journal: EncryptedFileJournal(directory: directory.appendingPathComponent("a"), cipher: Vault(rawKey: keyA)), cipher: Vault(rawKey: keyA))
        let b = try HistorySession(device: "mac-b", journal: EncryptedFileJournal(directory: directory.appendingPathComponent("b"), cipher: Vault(rawKey: keyB)), cipher: Vault(rawKey: keyB))
        let idA = UUID(), idB = UUID()
        try a.change(.insert(content("A")), clipID: idA); try a.change(.favorite(true), clipID: idA)
        try b.change(.insert(content("B")), clipID: idB); try b.change(.collection("Работа"), clipID: idB)
        _ = try await CloudVault.prepare(localKey: keyA, pairingKey: pairingA, provider: cloud)
        _ = try await CloudVault.prepare(localKey: keyB, pairingKey: pairingB, provider: cloud)
        _ = try await a.synchronize(with: cloud, transportCipher: CloudVault.prepare(localKey: keyA, pairingKey: pairingA, provider: cloud))
        _ = try await b.synchronize(with: cloud, transportCipher: CloudVault.prepare(localKey: keyB, pairingKey: pairingB, provider: cloud))
        _ = try await a.synchronize(with: cloud, transportCipher: CloudVault.prepare(localKey: keyA, pairingKey: pairingA, provider: cloud))
        XCTAssertEqual(a.replica.operations, b.replica.operations)
        XCTAssertEqual(a.replica.visible.count, 2); XCTAssertEqual(b.replica.clips[idA]?.isFavorite, true)
        let reopened = try HistorySession(device: "mac-a", journal: EncryptedFileJournal(directory: directory.appendingPathComponent("a"), cipher: Vault(rawKey: keyA)), cipher: Vault(rawKey: keyA))
        XCTAssertEqual(reopened.replica.operations, a.replica.operations, "Local journal keeps its original per-Mac key")
    }
    @MainActor func testOfflineDeleteAndFavoriteConvergeAfterBothMacsRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = AccountCloud()
        func open(_ id: String) -> AppModel {
            let model = AppModel(testDirectory: root.appendingPathComponent(id), deviceID: id)
            model.provider = cloud
            model.auth.connected = true
            return model
        }
        let removed = UUID(), preserved = UUID()
        do {
            let home = open("home"), work = open("work")
            home.change(.insert(content("Old text")), clip: removed)
            for _ in 0..<3 { await home.synchronize(); await work.synchronize() }
            XCTAssertEqual(work.replica.clips[removed]?.content?.value.text, "Old text")
            cloud.failList = true
            home.change(.delete, clip: removed)
            work.change(.favorite(true), clip: removed)
            work.change(.insert(content("Kept offline")), clip: preserved)
            work.change(.favorite(true), clip: preserved)
            await home.synchronize(); await work.synchronize()
            XCTAssertTrue(home.syncFailed); XCTAssertTrue(work.syncFailed)
        }
        cloud.failList = false
        let home = open("home"), work = open("work")
        for _ in 0..<3 { await work.synchronize(); await home.synchronize() }
        XCTAssertFalse(home.syncFailed); XCTAssertFalse(work.syncFailed)
        for mac in [home, work] {
            XCTAssertEqual(mac.replica.visible.map(\.id), [preserved])
            XCTAssertEqual(mac.replica.clips[preserved]?.content?.value.text, "Kept offline")
            XCTAssertEqual(mac.replica.clips[preserved]?.isFavorite, true)
            XCTAssertEqual(mac.replica.clips[removed]?.deleted, true)
        }
        XCTAssertEqual(home.replica.operations, work.replica.operations)
    }
    @MainActor func testGoogleSyncWaitsForLoginAndRetainsPendingLocalHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, deviceID: "login-recovery")
        let cloud = AccountCloud(), id = UUID()
        model.provider = cloud
        model.auth.connected = true
        model.change(.insert(content("Saved while login was interrupted")), clip: id)
        let localOperations = model.replica.operations
        model.auth.signingIn = true
        cloud.failList = true
        XCTAssertFalse(model.canUseGoogleDrive)
        await model.synchronize()
        XCTAssertFalse(model.syncFailed, "No cloud request should be attempted during an OAuth flow")
        XCTAssertNil(model.lastSyncedAt)
        XCTAssertEqual(model.replica.operations, localOperations)
        XCTAssertThrowsError(try model.disconnectGoogleDrive(), "Disconnect must not race an in-progress login")

        cloud.failList = false
        model.auth.signingIn = false
        XCTAssertTrue(model.canUseGoogleDrive)
        await model.synchronize()
        XCTAssertNotNil(model.lastSyncedAt)
        XCTAssertEqual(model.replica.clips[id]?.content?.value.text, "Saved while login was interrupted")
    }
    @MainActor func testDeviceHistoriesStaySeparateFavoritesGlobalAndNamesFollowAccount() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let previousName = UserDefaults.standard.object(forKey: "deviceName")
        defer { try? FileManager.default.removeItem(at: root); UserDefaults.standard.set(previousName, forKey: "deviceName") }
        let version = try MediaBuild.load().version
        let a = AppModel(testDirectory: root.appendingPathComponent("a"), deviceID: "mac-a", testVersion: version)
        let b = AppModel(testDirectory: root.appendingPathComponent("b"), deviceID: "mac-b")
        let cloud = AccountCloud(), idA = UUID(), idB = UUID()
        a.provider = cloud; b.provider = cloud; a.auth.connected = true; b.auth.connected = true
        a.deviceName = "Рабочий"; b.deviceName = "Домашний"
        a.change(.insert(content("Work clip")), clip: idA); b.change(.insert(content("Home clip")), clip: idB)
        a.change(.collection("Работа"), clip: idA); b.change(.collection("Личное"), clip: idB)
        await a.synchronize(); await b.synchronize(); await a.synchronize(); await b.synchronize(); await a.synchronize()
        XCTAssertEqual(a.clips.map(\.id), [idA]); XCTAssertEqual(b.clips.map(\.id), [idB])
        XCTAssertEqual(a.otherDevices.first?.name, "Домашний")
        a.section = AppModel.deviceSection("mac-b"); XCTAssertEqual(a.clips.map(\.id), [idB])
        XCTAssertTrue(a.acceptDrop([idB], into: "Избранное"))
        await a.synchronize(); await b.synchronize()
        a.section = "Избранное"; b.section = "Избранное"
        XCTAssertEqual(a.clips.map(\.id), [idB]); XCTAssertEqual(b.clips.map(\.id), [idB])
        b.deviceName = "Личный Mac"; try b.saveDeviceName()
        await b.synchronize(); await a.synchronize()
        XCTAssertEqual(a.otherDevices.first?.name, "Личный Mac")
        a.section = "История"; XCTAssertEqual(a.clips.map(\.id), [idA], "Favorite changes do not move another Mac's clip into local history")
        for (name, section) in [("local", "История"), ("favorites", "Избранное"), ("remote", AppModel.deviceSection("mac-b"))] {
            a.section = section
            try await renderPanel(a, name: name)
        }
        a.section = "История"
        let extra = UUID(), latest = UUID()
        a.change(.insert(content("Вторая карточка — проверка порядка")), clip: extra)
        a.change(.insert(content("Новая карточка")), clip: latest)
        XCTAssertTrue(a.moveCards([latest], onto: idA))
        try await renderPanel(a, name: "reordered")
        try await renderPanel(a, name: "insertion")
        try await renderPanel(a, name: "compact", size: NSSize(width: 992, height: 210))
        let previousSidebar = a.sidebarCollapsed
        a.sidebarCollapsed = true
        try await renderPanel(a, name: "collapsed", size: NSSize(width: 992, height: 210))
        try await renderPanel(a, name: "collapsed-default", size: NSSize(width: 1200, height: 313))
        a.sidebarCollapsed = previousSidebar
        try await renderPanel(a, name: "dark", dark: true)
        let empty = AppModel(testDirectory: root.appendingPathComponent("empty"), deviceID: "empty", testVersion: version)
        empty.section = "Избранное"; try await renderPanel(empty, name: "empty-favorites")
        empty.section = "История"; empty.paused = true
        try await renderPanel(empty, name: "empty-short", size: NSSize(width: 992, height: 194))
        try await renderPanel(empty, name: "empty-minimum", size: NSSize(width: 992, height: 140))
        try empty.createCollection("Новая коллекция"); try await renderPanel(empty, name: "empty-collection")
        cloud.failList = true; await a.synchronize(); XCTAssertTrue(a.syncFailed)
        XCTAssertEqual(a.syncSummary, "Ошибка обмена")
        cloud.failList = false; await a.synchronize(); XCTAssertFalse(a.syncFailed); XCTAssertNotNil(a.lastSyncedAt)
    }
    @MainActor func testConcurrentFirstConnectionAndLegacyCloudRecordsAreReadable() async throws {
        let keyA = try Vault.randomKey(), keyB = try Vault.randomKey(), cloud = AccountCloud()
        let pairingA = P256.KeyAgreement.PrivateKey(), pairingB = P256.KeyAgreement.PrivateKey()
        cloud.hideKeys = true
        let cipherA = try await CloudVault.prepare(localKey: keyA, pairingKey: pairingA, provider: cloud)
        let cipherB = try await CloudVault.prepare(localKey: keyB, pairingKey: pairingB, provider: cloud)
        let payload = Data("concurrent history".utf8)
        let encryptedA = try cipherA.seal(payload), encryptedB = try cipherB.seal(payload)
        cloud.hideKeys = false
        _ = try await CloudVault.prepare(localKey: keyB, pairingKey: pairingB, provider: cloud)
        _ = try await CloudVault.prepare(localKey: keyA, pairingKey: pairingA, provider: cloud)
        let merged = try await CloudVault.prepare(localKey: keyB, pairingKey: pairingB, provider: cloud)
        for value in cloud.keys.values {
            XCTAssertFalse(String(decoding: value, as: UTF8.self).contains(keyA.base64EncodedString()))
            XCTAssertFalse(String(decoding: value, as: UTF8.self).contains(keyB.base64EncodedString()))
        }
        XCTAssertEqual(try merged.open(encryptedA), payload); XCTAssertEqual(try merged.open(encryptedB), payload)
        XCTAssertEqual(try merged.open(Vault(rawKey: keyA).seal(payload)), payload, "0.2.3 encrypted records remain readable")
    }
    @MainActor func testThirdMacReceivesKnownKeysThroughOnlinePeerWithoutOriginalMac() async throws {
        let a = try Vault.randomKey(), b = try Vault.randomKey(), c = try Vault.randomKey(), cloud = AccountCloud()
        let pa = P256.KeyAgreement.PrivateKey(), pb = P256.KeyAgreement.PrivateKey(), pc = P256.KeyAgreement.PrivateKey()
        _ = try await CloudVault.prepare(localKey: a, pairingKey: pa, provider: cloud)
        _ = try await CloudVault.prepare(localKey: b, pairingKey: pb, provider: cloud)
        _ = try await CloudVault.prepare(localKey: a, pairingKey: pa, provider: cloud)
        _ = try await CloudVault.prepare(localKey: b, pairingKey: pb, provider: cloud)
        let payload = Data("Mac A is now offline".utf8), encrypted = try Vault(rawKey: a).seal(payload)
        _ = try await CloudVault.prepare(localKey: c, pairingKey: pc, provider: cloud)
        _ = try await CloudVault.prepare(localKey: b, pairingKey: pb, provider: cloud)
        let ready = try await CloudVault.prepare(localKey: c, pairingKey: pc, provider: cloud)
        XCTAssertEqual(try ready.open(encrypted), payload)
    }
    @MainActor func testSidebarHistoryClearKeepsCardsOutsideConfirmation() async throws {
        try await checkConfirmedHistoryClear { $0.requestClearSection("История", delete: false) }
    }

    @MainActor func testPreferencesHistoryClearKeepsCardsOutsideConfirmation() async throws {
        try await checkConfirmedHistoryClear { $0.requestPruneHistory(all: true) }
    }

    @MainActor func testEmptyHistoryConfirmationKeepsTheFirstNewCard() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "empty")
        model.requestPruneHistory(all: true)
        let new = UUID()
        XCTAssertTrue(model.change(.insert(content("First card")), clip: new))
        await model.waitForPendingEdits()
        XCTAssertEqual(model.orderedHistory.map(\.id), [new])
    }

    @MainActor private func checkConfirmedHistoryClear(_ confirm: (AppModel) -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        let local = directory.appendingPathComponent("local")
        let model = AppModel(testDirectory: local, pasteboard: board, deviceID: "clear-test")
        let peer = AppModel(testDirectory: directory.appendingPathComponent("peer"), pasteboard: board, deviceID: "peer")
        let cloud = AccountCloud(), foreign = UUID()
        model.provider = cloud; peer.provider = cloud
        model.auth.connected = true; peer.auth.connected = true
        XCTAssertTrue(peer.change(.insert(content("Other device")), clip: foreign))
        await model.synchronize(); await peer.synchronize(); await model.synchronize()
        XCTAssertEqual(model.replica.clips[foreign]?.content?.stamp.device, "peer")
        model.provider = nil

        let before = UUID(), after = UUID(), saved = UUID(), initiallySaved = UUID(), collected = UUID()
        XCTAssertTrue(model.change(.insert(content("Before confirmation")), clip: before))
        XCTAssertTrue(model.change(.insert(content("Keep in favorites")), clip: saved))
        XCTAssertTrue(model.change(.insert(content("Favorite at confirmation")), clip: initiallySaved))
        XCTAssertTrue(model.change(.favorite(true), clip: initiallySaved))
        try model.createCollection("Saved", select: false)
        let collection = try XCTUnwrap(model.collectionIdentity("Saved"))
        XCTAssertTrue(model.change(.insert(content("Filed card")), clip: collected))
        XCTAssertTrue(model.change(.collection(collection), clip: collected))
        confirm(model)
        XCTAssertTrue(model.change(.insert(content("After confirmation")), clip: after))
        XCTAssertTrue(model.change(.favorite(true), clip: saved))
        XCTAssertTrue(model.change(.favorite(false), clip: initiallySaved))
        await model.waitForPendingEdits()
        let expected: Set<UUID> = [after, saved, initiallySaved, collected, foreign]
        XCTAssertEqual(Set(model.replica.visible.map(\.id)), expected)
        XCTAssertEqual(model.replica.clips[saved]?.isFavorite, true)
        XCTAssertEqual(model.replica.clips[collected]?.collection?.value, collection)
        let reopened = AppModel(testDirectory: local, pasteboard: board, deviceID: "clear-test")
        XCTAssertEqual(Set(reopened.replica.visible.map(\.id)), expected)
    }

    @MainActor func testRetentionOnlyClearsOriginDeviceAndStatisticsConvergeAfterSync() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let previous = UserDefaults.standard.object(forKey: "retentionDays")
        defer { try? FileManager.default.removeItem(at: root); UserDefaults.standard.set(previous, forKey: "retentionDays") }
        UserDefaults.standard.removeObject(forKey: "retentionDays")
        let a = AppModel(testDirectory: root.appendingPathComponent("a"), deviceID: "a")
        let b = AppModel(testDirectory: root.appendingPathComponent("b"), deviceID: "b"), cloud = AccountCloud()
        a.provider = cloud; b.provider = cloud; a.auth.connected = true; b.auth.connected = true
        var old = content("Old clipboard"); old.copiedAt = Date().addingTimeInterval(-40 * 86400)
        a.change(.insert(old), clip: UUID()); b.change(.insert(old), clip: UUID())
        await a.synchronize(); await b.synchronize(); await a.synchronize(); await b.synchronize(); await a.synchronize()
        XCTAssertEqual(a.deviceStorage.map(\.count).reduce(0, +), 2)
        a.retentionDays = 7
        await a.waitForPendingEdits()
        // A connected Mac must first receive any remote favorites.
        XCTAssertEqual(a.historyCount(on: "a"), 1)
        await a.synchronize()
        XCTAssertEqual(a.historyCount(on: "a"), 0)
        XCTAssertEqual(a.historyCount(on: "b"), 1)
        await b.synchronize()
        XCTAssertEqual(b.historyCount(on: "b"), 1); XCTAssertEqual(b.historyCount(on: "a"), 0)
        XCTAssertEqual(b.deviceStorage.first?.count, 1)
        XCTAssertEqual(b.deviceStorage.first?.bytes, old.text.utf8.count)
    }
    @MainActor func testRealCardDragInNonactivatingPanelChangesOrder() async throws {
        guard let screen = InteractiveTestScreen.require() else { return }
        _ = NSApplication.shared; _ = NSApp.setActivationPolicy(.accessory)
        // The real drag uses the system pointer. Wait before putting up any
        // windows so that a person using the mouse retains control.
        let deadline = ProcessInfo.processInfo.systemUptime + 300
        let inputEvents: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp,
                                          .leftMouseDragged, .rightMouseDown, .scrollWheel, .keyDown]
        while NSEvent.pressedMouseButtons != 0 || inputEvents.contains(where: {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < 15
        }) {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                return XCTFail("Pointer was busy before WindowServer drag")
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        guard InteractiveTestScreen.require() != nil else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var dragTrace: [String] = [], mouseEvents: [String] = []
        ClipDropView.dragTrace = { dragTrace.append($0) }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { event in
            mouseEvents.append("\(event.type.rawValue):\(event.windowNumber)"); return event
        }
        defer { ClipDropView.dragTrace = nil; if let monitor { NSEvent.removeMonitor(monitor) } }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "drag-ui")
        var previews = 0
        model.previewRequested = { _, _ in previews += 1 }
        let ids = (0..<3).map { _ in UUID() }
        for (index, id) in ids.enumerated() {
            var value = content("Native drag card \(index)"); value.copiedAt = Date(timeIntervalSince1970: Double(index + 1))
            model.change(.insert(value), clip: id)
        }
        let window = ClipboardPanel(contentRect: NSRect(x: 100, y: 100, width: 1100, height: 313),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ClipboardView(model: model, panelState: window.panelState, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {}))
        host.sizingOptions = []
        window.isFloatingPanel = true; window.level = .floating
        window.contentView = host; window.makeKeyAndOrderFront(nil); window.orderFrontRegardless(); NSApp.activate(ignoringOtherApps: true)
        defer { window.orderOut(nil) }
        try await Task.sleep(nanoseconds: 300_000_000); host.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let cards = descendants(host).compactMap { $0 as? ClipDropView }.filter { !$0.subviews.isEmpty }
            .map { window.convertToScreen($0.convert($0.bounds, to: nil)) }.sorted { $0.minX < $1.minX }
        XCTAssertEqual(cards.count, 3); guard cards.count >= 2 else { return }
        XCTAssertEqual(cards[0].width, cards[0].height, accuracy: 1, "Initial-height cards keep their familiar width and square shape")
        let originalFrame = window.frame
        var larger = originalFrame; larger.size.height += 80; window.setFrame(larger, display: true)
        try await Task.sleep(nanoseconds: 150_000_000); host.layoutSubtreeIfNeeded()
        let resized = descendants(host).compactMap { $0 as? ClipDropView }.filter { !$0.subviews.isEmpty }.map(\.bounds).sorted { $0.width < $1.width }
        XCTAssertEqual(resized.first?.width ?? 0, cards[0].width, accuracy: 1, "Stretching must not narrow or widen cards")
        XCTAssertEqual(resized.first?.height ?? 0, cards[0].height + 80, accuracy: 1)
        window.setFrame(originalFrame, display: true)
        try await Task.sleep(nanoseconds: 150_000_000); host.layoutSubtreeIfNeeded()
        let primary = try XCTUnwrap(NSScreen.screens.first)
        let startCenter = NSPoint(x: cards[0].midX, y: cards[0].midY)
        guard NSEvent.pressedMouseButtons == 0,
              NSWindow.windowNumber(at: startCenter, belowWindowWithWindowNumber: 0) == window.windowNumber else {
            return XCTFail("Could not establish an unobstructed drag source in the test window")
        }
        let start = CGPoint(x: startCenter.x, y: primary.frame.maxY - startCenter.y)
        let end = CGPoint(x: cards[1].midX + cards[1].width * 0.25, y: primary.frame.maxY - cards[1].midY)
        guard InteractiveTestScreen.require() != nil else { return }
        let dragTask = Task.detached {
            let source = CGEventSource(stateID: .combinedSessionState)
            func event(_ type: CGEventType, _ point: CGPoint) {
                let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
                event?.flags = []; event?.setIntegerValueField(.mouseEventClickState, value: 1); event?.post(tap: .cgSessionEventTap)
            }
            event(.mouseMoved, start); try? await Task.sleep(nanoseconds: 100_000_000)
            event(.leftMouseDown, start); try? await Task.sleep(nanoseconds: 120_000_000)
            for step in 1...16 {
                let t = Double(step) / 16
                event(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
                try? await Task.sleep(nanoseconds: 35_000_000)
            }
            try? await Task.sleep(nanoseconds: 200_000_000); event(.leftMouseUp, end)
        }
        // XCTest pumps Foundation's run loop, not NSApplication's event queue.
        // Dispatch actual WindowServer mouse events through AppKit, just as the
        // packaged app's NSApplication.run() does.
        func dispatchAppKitEvents() {
            let deadline = Date().addingTimeInterval(2.5)
            while Date() < deadline {
                if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
        }
        dispatchAppKitEvents()
        await dragTask.value
        try await Task.sleep(nanoseconds: 300_000_000)
        guard !mouseEvents.isEmpty else { XCTFail("CI WindowServer did not deliver injected input. Window visible: \(window.isVisible), occlusion: \(window.occlusionState), screen: \(screen.frame)"); return }
        XCTAssertEqual(model.clips.map(\.id), [ids[1], ids[2], ids[0]], "Real drag trace: \(dragTrace); mouse events: \(mouseEvents); window: \(window.windowNumber); rects: \(cards); drag pasteboard: \(String(describing: NSPasteboard(name: .drag).types))")
        XCTAssertEqual(previews, 0, "Dragging must cancel the stationary long press")
        // Reordering and live resize can replace the cards. Hit-test the current
        // first card, not the coordinates from before both layout changes.
        host.layoutSubtreeIfNeeded()
        let current = descendants(host).compactMap { $0 as? ClipDropView }.filter { !$0.subviews.isEmpty }
            .map { window.convertToScreen($0.convert($0.bounds, to: nil)) }.min { $0.minX < $1.minX }
        let card = try XCTUnwrap(current)
        let center = NSPoint(x: card.midX, y: card.midY)
        let point = CGPoint(x: center.x, y: primary.frame.maxY - center.y)
        let source = CGEventSource(stateID: .combinedSessionState)
        func mouse(_ type: CGEventType) throws -> CGEvent {
            let event = try XCTUnwrap(CGEvent(mouseEventSource: source, mouseType: type,
                                             mouseCursorPosition: point, mouseButton: .left))
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            return event
        }
        let down = try mouse(.leftMouseDown), up = try mouse(.leftMouseUp)
        guard InteractiveTestScreen.require() != nil else { return }
        try mouse(.mouseMoved).post(tap: .cgSessionEventTap)
        try await Task.sleep(nanoseconds: 100_000_000)
        guard NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == window.windowNumber,
              NSEvent.pressedMouseButtons == 0, abs(NSEvent.mouseLocation.x - center.x) <= 2,
              abs(NSEvent.mouseLocation.y - center.y) <= 2 else {
            return XCTFail("Could not establish a stationary pointer over the current test card")
        }
        mouseEvents.removeAll()
        guard InteractiveTestScreen.require() != nil else { return }
        down.post(tap: .cgSessionEventTap)
        let release = Task.detached {
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            up.post(tap: .cgSessionEventTap)
        }
        dispatchAppKitEvents()
        await release.value
        XCTAssertEqual(previews, 1, "A stationary mouse hold opens exactly one preview. Events: \(mouseEvents)")
    }
    @MainActor private func renderPanel(_ model: AppModel, name: String, size: NSSize = NSSize(width: 1200, height: 300), dark: Bool = false) async throws {
        _ = NSApplication.shared
        let view = NSHostingView(rootView: ClipboardView(model: model, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {}))
        view.sizingOptions = []; view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view; window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); window.orderFront(nil)
        try await Task.sleep(nanoseconds: 150_000_000); view.layoutSubtreeIfNeeded()
        if name == "insertion" {
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let cards = descendants(view).compactMap { $0 as? ClipDropView }.filter { $0.receivePositioned != nil }
            if cards.count > 1 { cards[1].insertionChanged(false) }
            try await Task.sleep(nanoseconds: 200_000_000); view.layoutSubtreeIfNeeded()
        }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/qa")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("panel-devices-\(name).png"))
        window.orderOut(nil)
    }
    @MainActor func testLoopbackFeedServesXMLRegardlessOfSparkleAcceptOverride() async throws {
        let xml = Data("<?xml version=\"1.0\"?><rss version=\"2.0\"><channel/></rss>".utf8)
        let server = UpdateFeedServer(xml: xml); defer { server.stop() }
        let url = try await server.start()
        var request = URLRequest(url: url); request.setValue("application/rss+xml,*/*;q=0.1", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200); XCTAssertEqual(data, xml)
        let (_, bad) = try await URLSession.shared.data(from: url.deletingLastPathComponent().appendingPathComponent("wrong"))
        XCTAssertEqual((bad as? HTTPURLResponse)?.statusCode, 404)
    }
    @MainActor func testUpdateFeedRejectsGitHubJSONAndWrongArchive() throws {
        let archive = LentaUpdateChannel.assetURL(123), signature = Data(repeating: 1, count: 64).base64EncodedString()
        let xml = Data("<rss xmlns:sparkle=\"http://www.andymatuschak.org/xml-namespaces/sparkle\"><channel><sparkle:bundleIdentifier>org.lenta.clipboard</sparkle:bundleIdentifier><item><sparkle:version>30</sparkle:version><sparkle:shortVersionString>0.5.0</sparkle:shortVersionString><enclosure url=\"\(archive)\" length=\"400\" sparkle:edSignature=\"\(signature)\"/></item></channel></rss>".utf8)
        XCTAssertNoThrow(try AppUpdateService.validateFeed(xml, archive: archive, length: 400, version: "0.5.0"))
        XCTAssertThrowsError(try AppUpdateService.validateFeed(xml, archive: archive, length: 400, version: "0.5.1"))
        XCTAssertThrowsError(try AppUpdateService.validateFeed(Data("{\"name\":\"appcast.xml\"}".utf8), archive: archive, length: 400, version: "0.5.0"))
        let source = String(decoding: xml, as: UTF8.self)
        for malformed in [source.replacingOccurrences(of: "org.lenta.clipboard", with: "org.lenta.other"),
                          source.replacingOccurrences(of: "<sparkle:bundleIdentifier>org.lenta.clipboard</sparkle:bundleIdentifier>", with: ""),
                          source.replacingOccurrences(of: signature, with: "AQ=="),
                          source.replacingOccurrences(of: ">30<", with: ">0<"),
                          source.replacingOccurrences(of: "</item>", with: "<sparkle:deltas><enclosure/></sparkle:deltas></item>")] {
            XCTAssertThrowsError(try AppUpdateService.validateFeed(Data(malformed.utf8), archive: archive, length: 400, version: "0.5.0"))
        }
        let other = URL(string: "https://example.org/releases/assets/123")!
        let external = source.replacingOccurrences(of: archive.absoluteString, with: other.absoluteString)
        XCTAssertThrowsError(try AppUpdateService.validateFeed(Data(external.utf8), archive: other, length: 400, version: "0.5.0"))
        XCTAssertThrowsError(try AppUpdateService.validateFeed(xml, archive: archive, length: 401, version: "0.5.0"))
        XCTAssertThrowsError(try AppUpdateService.validateFeed(xml, archive: LentaUpdateChannel.assetURL(999), length: 400, version: "0.5.0"))
    }
    private func content(_ text: String) -> ClipContent { ClipContent(kind: .text, text: text, source: "Browser", deviceName: "Mac", fingerprint: text, sourceBundleID: "org.example.browser") }
}

@MainActor final class AccountCloud: AutomaticSyncProvider {
    let displayName = "Account cloud fixture"
    var keys: [String: Data] = [:], objects: [String: Data] = [:]
    var hideKeys = false
    var failList = false
    var devices: [String: SyncDevice] = [:]
    var catalog = CollectionCatalog()
    func synchronizeCollections(_ local: CollectionCatalog, device: String, cipher: any EnvelopeCipher) async throws -> CollectionCatalog { try catalog.merge(local); return catalog }
    func synchronizeDevices(_ current: SyncDevice) async throws -> [SyncDevice] { devices[current.id] = current; return Array(devices.values) }
    func listKeys() async throws -> [RemoteObject] { hideKeys ? [] : keys.keys.map { RemoteObject(id: $0, name: $0) } }
    func downloadKey(_ object: RemoteObject) async throws -> Data { keys[object.id]! }
    func uploadKey(name: String, bytes: Data) async throws { keys[name] = bytes }
    func list() async throws -> [RemoteObject] { if failList { throw HistoryError.corruptRecord }; return objects.keys.map { RemoteObject(id: $0, name: $0) } }
    func download(_ object: RemoteObject) async throws -> Data { objects[object.id]! }
    func upload(name: String, ciphertext: Data) async throws { objects[name] = ciphertext }
}
