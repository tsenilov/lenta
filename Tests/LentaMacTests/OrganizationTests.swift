import XCTest
import AppKit
import SwiftUI
import VisionKit
import Darwin
import LentaCore
@testable import Lenta

final class OrganizationTests: XCTestCase {
    @MainActor func testDeleteCollectionPreservesQueuedMoveAfterReload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "fixture")
        let id = UUID()
        XCTAssertTrue(model.change(.insert(CardText.content("Test item", device: "fixture")), clip: id))
        XCTAssertTrue(model.change(.collection("A"), clip: id))
        try model.createCollection("B", select: false)
        XCTAssertTrue(model.requestDrop([id], into: "B"))
        model.requestClearSection("A", delete: true)
        await model.waitForPendingEdits()
        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "fixture")
        for current in [model, reopened] {
            XCTAssertEqual(current.records(in: "B").map(\.id), [id])
            XCTAssertFalse(current.collections.contains("A"))
        }
    }

    @MainActor func testQueuedCollectionClearPreservesMovedAndNewCardsAfterRenameAndReload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "fixture")
        let moved = UUID(), remaining = UUID(), late = UUID()
        for id in [moved, remaining, late] {
            let content = ClipContent(kind: .text, text: id.uuidString, source: "test",
                                      deviceName: "fixture", fingerprint: id.uuidString)
            XCTAssertTrue(model.change(.insert(content), clip: id))
        }
        for id in [moved, remaining] {
            XCTAssertTrue(model.change(.collection("A"), clip: id))
        }
        try model.renameCollection("A", to: "Shelf")
        model.requestClearSection("Shelf", delete: false)

        // Stay on the main actor until all changes following confirmation are committed.
        try model.renameCollection("Shelf", to: "Renamed")
        XCTAssertTrue(model.change(.collection("B"), clip: moved))
        XCTAssertTrue(model.change(.collection("Renamed"), clip: late))
        await model.waitForPendingEdits()

        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "fixture")
        for current in [model, reopened] {
            XCTAssertEqual(current.replica.clips[moved]?.collection?.value, "B")
            XCTAssertEqual(current.replica.clips[remaining]?.collection?.value, "")
            XCTAssertEqual(current.replica.clips[late]?.collection?.value, "A")
            XCTAssertEqual(current.records(in: "Renamed").map(\.id), [late])
            XCTAssertEqual(current.records(in: "B").map(\.id), [moved])
            XCTAssertEqual(current.replica.visible.count, 3)
        }
    }

    @MainActor func testCollectionListKeepsManualOrderAndUniqueDisplayNames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "collections.byName")
        defer {
            defaults.set(previous, forKey: "collections.byName")
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        var catalog = CollectionCatalog(), other = CollectionCatalog()
        try catalog.create("A", device: "one")
        try catalog.rename("A", to: "Notes", device: "one")
        try other.create("B", device: "two")
        try other.rename("B", to: "Notes", device: "two")
        try catalog.merge(other)
        for name in ["Notes (2)", "Shelf 10", "Shelf 2", "Removed"] { try catalog.create(name, device: "one") }
        try catalog.remove("Removed", device: "one")
        catalog.place("B", adjacentTo: "A", after: false, device: "one")
        let store = try LocalSecretStore(directory: root.appendingPathComponent("Local"))
        try store.set(JSONEncoder().encode(catalog), account: "collections")
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "fixture")
        let clip = UUID()
        model.change(.insert(ClipContent(kind: .text, text: "test", source: "test", deviceName: "fixture", fingerprint: "legacy")), clip: clip)
        model.change(.collection("Legacy"), clip: clip)

        model.orderCollectionsByName = false
        XCTAssertEqual(model.collections, ["Notes (2)", "Notes", "Notes (2) (2)", "Shelf 10", "Shelf 2", "Legacy"])
        model.orderCollectionsByName = true
        XCTAssertEqual(model.collections, ["Legacy", "Notes", "Notes (2)", "Notes (2) (2)", "Shelf 2", "Shelf 10"])
    }

    @MainActor func testInvalidCollectionMovesKeepAlphabeticalOrderAndCatalogAfterReopening() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = UserDefaults.standard
        let board = NSPasteboard.withUniqueName()
        let previous = defaults.object(forKey: "collections.byName")
        defer {
            board.releaseGlobally()
            defaults.set(previous, forKey: "collections.byName")
            try? manager.removeItem(at: root)
        }

        let device = "invalid-move"
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: device)
        try model.createCollection("Bravo", select: false)
        try model.createCollection("Alpha", select: false)
        try model.createCollection("Gone", select: false)
        try model.deleteCollection("Gone")
        XCTAssertTrue(model.moveCollection("Bravo", adjacentTo: "Alpha", after: false))
        XCTAssertEqual(model.collections, ["Bravo", "Alpha"])
        let catalog = model.collectionCatalog

        let invalidMoves = [(source: "Gone", target: "Alpha"), (source: "Bravo", target: "Gone"), (source: "Alpha", target: "Alpha")]
        for move in invalidMoves {
            model.orderCollectionsByName = true
            XCTAssertEqual(model.collections, ["Alpha", "Bravo"])
            let description = "\(move.source) before \(move.target)"

            XCTAssertFalse(model.moveCollection(move.source, adjacentTo: move.target, after: false), description)
            XCTAssertTrue(model.orderCollectionsByName, description)
            XCTAssertEqual(model.collections, ["Alpha", "Bravo"], description)
            XCTAssertEqual(model.collectionCatalog, catalog, description)

            let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: device)
            XCTAssertTrue(reopened.orderCollectionsByName, description)
            XCTAssertEqual(reopened.collections, ["Alpha", "Bravo"], description)
            XCTAssertEqual(reopened.collectionCatalog, catalog, description)
        }

        model.orderCollectionsByName = true
        XCTAssertTrue(model.moveCollection("Bravo", adjacentTo: "Alpha", after: false))
        XCTAssertFalse(model.orderCollectionsByName)
        XCTAssertEqual(model.collections, ["Bravo", "Alpha"])

        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: device)
        XCTAssertFalse(reopened.orderCollectionsByName)
        XCTAssertEqual(reopened.collections, ["Bravo", "Alpha"])
    }

    @MainActor func testFailedCollectionMoveKeepsAlphabeticalOrderAfterReopening() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = UserDefaults.standard
        let board = NSPasteboard.withUniqueName()
        let previous = defaults.object(forKey: "collections.byName")
        defer {
            board.releaseGlobally()
            defaults.set(previous, forKey: "collections.byName")
            try? manager.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "sort-test")
        try model.createCollection("Bravo", select: false)
        try model.createCollection("Alpha", select: false)
        XCTAssertTrue(model.moveCollection("Bravo", adjacentTo: "Alpha", after: false))
        model.orderCollectionsByName = true
        XCTAssertEqual(model.collections, ["Alpha", "Bravo"])

        let catalog = root.appendingPathComponent("Local/collections.secret")
        let saved = root.appendingPathComponent("saved-catalog")
        try manager.moveItem(at: catalog, to: saved)
        try manager.createDirectory(at: catalog, withIntermediateDirectories: false)
        XCTAssertFalse(model.moveCollection("Bravo", adjacentTo: "Alpha", after: false))
        XCTAssertTrue(model.orderCollectionsByName)
        XCTAssertTrue(defaults.bool(forKey: "collections.byName"))
        try manager.removeItem(at: catalog)
        try manager.moveItem(at: saved, to: catalog)
        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "sort-test")
        XCTAssertTrue(reopened.orderCollectionsByName)
        XCTAssertEqual(reopened.collections, ["Alpha", "Bravo"])
        XCTAssertTrue(reopened.moveCollection("Bravo", adjacentTo: "Alpha", after: false))
        let moved = AppModel(testDirectory: root, pasteboard: board, deviceID: "sort-test")
        XCTAssertFalse(moved.orderCollectionsByName)
        XCTAssertEqual(moved.collections, ["Bravo", "Alpha"])
    }

    @MainActor func testInvalidBackupDeviceNameCannotPartiallyRestoreLayout() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let originalPanel = defaults.object(forKey: "panelPercent")
        let originalSidebar = defaults.object(forKey: "sidebar.collapsed")
        let originalName = defaults.object(forKey: "deviceName")
        defer {
            defaults.set(originalPanel, forKey: "panelPercent")
            defaults.set(originalSidebar, forKey: "sidebar.collapsed")
            defaults.set(originalName, forKey: "deviceName")
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "device-import")
        let panel = model.panelPercent, sidebar = model.sidebarCollapsed, oldOrders = model.sectionOrders
        var snapshot = SettingsSnapshot(model: model)
        snapshot.deviceName = "Desk\tMac"
        snapshot.cardOrders["Review"] = [UUID()]
        snapshot.panelPercent = panel == 50 ? 25 : 50
        snapshot.sidebarCollapsed = !sidebar
        let bytes = try JSONEncoder().encode(snapshot)
        XCTAssertThrowsError(try SettingsSnapshot.decode(bytes))
        XCTAssertThrowsError(try model.restoreSettings(snapshot))
        XCTAssertEqual(model.panelPercent, panel)
        XCTAssertEqual(model.sidebarCollapsed, sidebar)
        XCTAssertEqual(model.sectionOrders, oldOrders)
        let restarted = AppModel(testDirectory: root, pasteboard: board, deviceID: "device-import")
        XCTAssertEqual(restarted.sectionOrders, oldOrders)
        snapshot.deviceName = "Desk\rMac"
        XCTAssertThrowsError(try snapshot.validate())
        snapshot.deviceName = "\t Desk Mac  "
        let valid = try SettingsSnapshot.decode(JSONEncoder().encode(snapshot))
        try model.restoreSettings(valid)
        XCTAssertEqual(model.deviceName, "Desk Mac")
        XCTAssertEqual(model.panelPercent, snapshot.panelPercent)
        XCTAssertEqual(model.sectionOrders["Review"], snapshot.cardOrders["Review"])
        let restored = AppModel(testDirectory: root, pasteboard: board, deviceID: "device-import")
        XCTAssertEqual(restored.sectionOrders["Review"], snapshot.cardOrders["Review"])
        snapshot.deviceName = "Desk Mac\n"
        XCTAssertThrowsError(try snapshot.validate())
    }

    @MainActor func testMultiCardDropsPreserveVisibleOrderAndRejectInvalidSelections() throws {
        let ids = (0..<7).map { _ in UUID() }
        let unknown = UUID()
        let cases: [(selection: [Int], target: Int, after: Bool?, expected: [Int])] = [
            ([5, 1, 4, 1], 3, nil, [0, 2, 3, 1, 4, 5, 6]),
            ([5, 1, 4, 1], 3, true, [0, 2, 3, 1, 4, 5, 6]),
            ([5, 1, 4, 1], 3, false, [0, 2, 1, 4, 5, 3, 6]),
            ([5, 4], 3, nil, [0, 1, 2, 4, 5, 3, 6]),
            ([6, 5], 0, nil, [5, 6, 0, 1, 2, 3, 4]),
            ([1, 0], 6, nil, [2, 3, 4, 5, 6, 0, 1])
        ]
        for item in cases {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let model = AppModel(testDirectory: root, pasteboard: isolatedPasteboard(), deviceID: "multi-drop")
            for (i, id) in ids.enumerated() {
                let clip = ClipContent(kind: .text, text: "Card \(i)", source: "Test", deviceName: "Mac",
                                       copiedAt: Date(timeIntervalSince1970: Double(7 - i)), fingerprint: id.uuidString)
                model.change(.insert(clip), clip: id)
            }
            XCTAssertEqual(model.orderedHistory.map(\.id), ids)
            let selection = item.selection.map { ids[$0] }
            let expected = item.expected.map { ids[$0] }
            func move(_ group: [UUID], to target: UUID) -> Bool {
                if let after = item.after { return model.moveCards(group, adjacentTo: target, after: after) }
                return model.moveCards(group, onto: target)
            }
            XCTAssertTrue(move(selection, to: ids[item.target]))
            let firstMoved = try XCTUnwrap(item.selection.min())
            XCTAssertEqual(model.selected, ids[firstMoved])
            XCTAssertEqual(model.orderedHistory.map(\.id), expected)
            for (group, target) in [([], ids[3]), ([ids[1], unknown], ids[3]), ([ids[1], ids[3]], ids[3]), ([ids[1]], unknown)] {
                XCTAssertFalse(move(group, to: target))
                XCTAssertEqual(model.historyOrder, expected)
            }
            XCTAssertEqual(AppModel(testDirectory: root, pasteboard: isolatedPasteboard(), deviceID: "multi-drop").orderedHistory.map(\.id), expected)
        }
    }
    @MainActor func testFavoriteAndCollectionOrdersSurviveChronologicalViewAndReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let m = AppModel(testDirectory: root, pasteboard: isolatedPasteboard(), deviceID: "sort-scope")
        let ids = (0..<3).map { _ in UUID() }
        for (i, id) in ids.enumerated() {
            m.change(.insert(ClipContent(kind: .text, text: "\(i)", source: "Test", deviceName: "Mac", copiedAt: Date(timeIntervalSince1970: Double(i)), fingerprint: id.uuidString)), clip: id)
            m.change(.favorite(true), clip: id); m.change(.collection("Project"), clip: id)
        }
        for section in ["История", "Избранное", "Project"] {
            m.section = section
            XCTAssertTrue(m.moveCards([ids[0]], adjacentTo: ids[2], after: false))
            XCTAssertEqual(m.clips.map(\.id), [ids[0],ids[2],ids[1]])
            m.sortCardsByDate(in: section); XCTAssertEqual(m.clips.map(\.id), [ids[2],ids[1],ids[0]])
            m.restoreManualOrder(in: section); XCTAssertEqual(m.clips.map(\.id), [ids[0],ids[2],ids[1]])
            let loaded = AppModel(testDirectory: root, pasteboard: isolatedPasteboard(), deviceID: "sort-scope"); loaded.section = section
            XCTAssertEqual(loaded.clips.map(\.id), m.clips.map(\.id))
        }
        let snapshot = SettingsSnapshot(model: m)
        m.sortCardsByDate(in: "Project")
        try m.restoreSettings(snapshot)
        XCTAssertEqual(m.clips.map(\.id), [ids[0],ids[2],ids[1]], "Backup restores saved manual layout")
        try m.clearSection("Избранное"); XCTAssertEqual(m.favoriteCount, 0); XCTAssertEqual(m.replica.visible.count, 3)
        try m.deleteCollection("Project"); XCTAssertFalse(m.collections.contains("Project")); XCTAssertEqual(m.replica.visible.count, 3)
        XCTAssertTrue(m.replica.visible.allSatisfy { $0.collection?.value == "" })
        XCTAssertFalse(AppModel(testDirectory: root, pasteboard: isolatedPasteboard(), deviceID: "sort-scope").collections.contains("Project"))
    }
    @MainActor func testBinaryContentCannotBePastedAsPlainText() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), pb = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); pb.releaseGlobally() }
        let m = AppModel(testDirectory: root, pasteboard: pb), id = UUID()
        m.change(.insert(ClipContent(kind: .image, text: "Image", source: "Test", deviceName: "Mac", fingerprint: "image", representations: ["public.png": Data([1,2,3])])), clip: id)
        XCTAssertFalse(try XCTUnwrap(m.replica.clips[id]).content!.value.supportsPlainText)
        pb.setString("Unchanged", forType: .string)
        XCTAssertFalse(m.copy(try XCTUnwrap(m.replica.clips[id]), plain: true)); XCTAssertEqual(pb.string(forType: .string), "Unchanged")
    }
    @MainActor func testSettingsExportPreservesReadableFileWhenOrderExceedsLimit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board)
        let url = root.appendingPathComponent("settings.json")
        var snapshot = SettingsSnapshot(model: model)
        let ids = (0..<60).map { _ in UUID() }
        snapshot.cardOrders = Dictionary(uniqueKeysWithValues: (0..<1000).map { ("section-\($0)", ids) })
        let original = try snapshot.data()
        try original.write(to: url, options: .atomic)
        XCTAssertEqual(try SettingsSnapshot.decode(original).cardOrders, snapshot.cardOrders)

        snapshot.cardOrders["one more"] = [UUID()]
        XCTAssertThrowsError(try snapshot.data().write(to: url, options: .atomic))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    @MainActor func testSettingsExportEnforcesExactEncodedByteLimit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        var snapshot = SettingsSnapshot(model: AppModel(testDirectory: root, pasteboard: board))
        snapshot.applicationVersion = ""
        let remaining = 4_000_000 - (try snapshot.data().count)
        snapshot.applicationVersion = String(repeating: "v", count: remaining)
        let atLimit = try snapshot.data()
        XCTAssertEqual(atLimit.count, 4_000_000)
        XCTAssertEqual(try SettingsSnapshot.decode(atLimit).applicationVersion.count, remaining)

        snapshot.applicationVersion.append("v")
        XCTAssertThrowsError(try snapshot.data())
    }

    @MainActor func testSettingsBackupIsPortableAndDoesNotContainSecretsOrHistory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let m = AppModel(testDirectory: root, pasteboard: isolatedPasteboard()), data = try SettingsSnapshot(model: m).data()
        let decoded = try SettingsSnapshot.decode(data); XCTAssertEqual(decoded.retentionDays, m.retentionDays)
        XCTAssertEqual(decoded.mouseSpeed, m.mouse.speed)
        XCTAssertEqual(decoded.mouseMinimumStep, m.mouse.minimumStep)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "mouseSpeed"); legacy.removeValue(forKey: "mouseMinimumStep")
        let oldSettings = try SettingsSnapshot.decode(JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(oldSettings.mouseSpeed); XCTAssertNil(oldSettings.mouseMinimumStep)
        let string = String(decoding: data, as: UTF8.self)
        for forbidden in ["accessToken", "refreshToken", "master.key", "vault-key", "representations"] { XCTAssertFalse(string.contains(forbidden)) }
        var invalid = decoded; invalid.panelPercent = .infinity; XCTAssertThrowsError(try invalid.validate())
        invalid = decoded; invalid.retentionDays = -1; XCTAssertThrowsError(try invalid.validate())
        invalid = decoded; invalid.mouseSpeed = .infinity; XCTAssertThrowsError(try invalid.validate())
        invalid = decoded; invalid.mouseMinimumStep = -1; XCTAssertThrowsError(try invalid.validate())
    }
    @MainActor func testSettingsSnapshotAllowsUUIDAcrossShelvesButRejectsWithinShelfDuplicate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let m = AppModel(testDirectory: root, pasteboard: isolatedPasteboard())
        let snapshot = SettingsSnapshot(model: m)
        let sharedID = UUID()
        var valid = snapshot
        valid.cardOrders = ["shelf-one": [sharedID], "shelf-two": [sharedID]]

        let decoded = try SettingsSnapshot.decode(valid.data())
        XCTAssertEqual(decoded.cardOrders["shelf-one"], [sharedID])
        XCTAssertEqual(decoded.cardOrders["shelf-two"], [sharedID])

        var invalid = valid
        invalid.cardOrders["shelf-one"] = [sharedID, sharedID]
        XCTAssertThrowsError(try SettingsSnapshot.decode(invalid.data()))
    }

    @MainActor func testShortcutConflictsDoNotReplaceWorkingConfiguration() throws {
        let d = UserDefaults.standard, old = d.object(forKey: "keyboard.shortcuts")
        defer { d.set(old, forKey: "keyboard.shortcuts") }
        d.removeObject(forKey: "keyboard.shortcuts")
        let keys = KeyboardShortcuts()
        XCTAssertThrowsError(try keys.set(keys.binding(.paste), for: .preview))
        XCTAssertEqual(keys.binding(.preview), ShortcutAction.preview.initial)
        let custom = KeyBinding(code: 8, modifiers: NSEvent.ModifierFlags.command.union(.control).rawValue, key: "C")
        try keys.set(custom, for: .open); XCTAssertEqual(KeyboardShortcuts().binding(.open), custom)
        keys.validateGlobal = { _, _ in throw LentaError.message("Busy") }
        XCTAssertThrowsError(try keys.reset(.open)); XCTAssertEqual(keys.binding(.open), custom)
    }
    @MainActor func testSystemLiveTextAndFullPreviewRenderWithoutCloud() async throws {
        let image = NSImage(size: NSSize(width: 800, height: 220))
        image.lockFocus(); NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 800, height: 220).fill()
        ("LENTA PREVIEW" as NSString).draw(at: NSPoint(x: 40, y: 75), withAttributes: [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black])
        image.unlockFocus()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let content = ClipContent(kind: .image, text: "Preview image", source: "Test", deviceName: "Mac", fingerprint: "preview-fixture", representations: ["public.png": png])
        let host = NSHostingView(rootView: ClipPreviewView(content: content, copy: {}, close: {}, fullscreen: {}))
        host.sizingOptions = []; host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host; window.orderFront(nil); defer { window.orderOut(nil) }
        try await Task.sleep(nanoseconds: 150_000_000); host.layoutSubtreeIfNeeded()
        let rendered = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: rendered)
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/qa")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try XCTUnwrap(rendered.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("quick-preview-image.png"))
        guard ImageAnalyzer.isSupported else { throw XCTSkip("Live Text is unsupported on this CI Mac; full preview rendered") }
        let analysis = try await NativeTextRecognition.analyze(image)
        XCTAssertTrue(analysis.hasResults(for: .text))
    }

    @MainActor func testRecordingAnExistingShortcutDoesNotInvokeItsAction() async throws {
        guard InteractiveTestScreen.require() != nil else { return }
        let watchdog = RecorderWatchdog()
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { watchdog.expire() }
        defer { watchdog.finish() }
        func mark(_ value: String) { print("RECORDER_TEST_STAGE: " + value); fflush(stdout) }
        mark("application")
        _ = NSApplication.shared
        let policy = NSApp.activationPolicy(); _ = NSApp.setActivationPolicy(.regular)
        let button = RecorderButton(); button.frame = NSRect(x: 10, y: 20, width: 200, height: 30)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 220, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 90)); container.addSubview(button)
        window.contentView = container; window.level = .floating; window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        defer { ShortcutCapture.receive = nil; window.orderOut(nil); _ = NSApp.setActivationPolicy(policy == .prohibited ? .accessory : policy) }
        func pump(_ seconds: Double) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            }
        }
        var captured: KeyBinding?, invoked = false
        button.changed = { captured = $0 }
        mark("begin recording with WindowServer click")
        guard InteractiveTestScreen.require() != nil else { return }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        func ready() -> Bool {
            NSApp.isActive && window.isKeyWindow &&
                NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == window.windowNumber
        }
        while !ready() && ProcessInfo.processInfo.systemUptime < deadline { pump(0.03) }
        guard ready() else { return XCTFail("The recording button did not become the foreground target") }

        // Send a real click only to this test process. Never move the owner's pointer.
        let number = Int64(window.windowNumber), pid = getpid()
        let marker = Int64.random(in: 1...Int64(Int32.max))
        var received = [NSEvent.EventType]()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) == marker else { return event }
            guard event.window === window else { XCTFail("Recorder click window \(event.windowNumber), expected \(number)"); return nil }
            XCTAssertTrue(rect.contains(window.convertPoint(toScreen: event.locationInWindow)))
            received.append(event.type)
            return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        func target(_ type: NSEvent.EventType) throws -> CGEvent {
            let mouse = try XCTUnwrap(NSEvent.mouseEvent(with: type,
                location: window.convertPoint(fromScreen: center), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(number),
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            let event = try XCTUnwrap(mouse.cgEvent)
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: number)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: number)
            return event
        }
        let down = try target(.leftMouseDown), up = try target(.leftMouseUp)
        guard InteractiveTestScreen.require() != nil else { return }
        let click = Task.detached {
            down.postToPid(pid)
            try? await Task.sleep(nanoseconds: 80_000_000)
            up.postToPid(pid)
        }
        let end = ProcessInfo.processInfo.systemUptime + 2
        while (!button.recording || !ready()) && ProcessInfo.processInfo.systemUptime < end { pump(0.03) }
        await click.value
        guard received == [.leftMouseDown, .leftMouseUp], button.recording, ready() else {
            return XCTFail("Recorder did not start after window-targeted input, events=\(received.count) active=\(NSApp.isActive) key=\(window.isKeyWindow) recording=\(button.recording)")
        }
        mark("recording started")
        ShortcutCapture.dispatch(ShortcutAction.open.initial) { invoked = true }
        mark("shortcut captured")
        XCTAssertFalse(invoked); XCTAssertEqual(captured, ShortcutAction.open.initial); XCTAssertFalse(button.recording)
        ShortcutCapture.dispatch(ShortcutAction.open.initial) { invoked = true }
        XCTAssertTrue(invoked, "Normal shortcut behavior resumes after recording")
        captured = nil
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
        XCTAssertTrue(button.recording)
        mark("before focus loss")
        window.orderOut(nil)
        mark("after focus loss")
        ShortcutCapture.dispatch(ShortcutAction.open.initial) { invoked = true }
        XCTAssertNil(captured, "An inactive editor must not capture a global shortcut")
        pump(0.15); try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(button.recording)
    }

}

private final class RecorderWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true
    func finish() { lock.lock(); running = false; lock.unlock() }
    func expire() {
        lock.lock(); let expired = running; lock.unlock()
        if expired { fputs("RECORDER_TEST_TIMED_OUT\n", stderr); fflush(stderr); Darwin.exit(124) }
    }
}


@MainActor private final class LayoutTestStore: SecretStore {
    enum Failure: Error { case read, write, registration, rollback }
    var entries: [String: Data] = [:]
    var failRead: String?
    var failWrite: String?
    var failRollback: String?
    var writeBeforeThrow = false
    var writes: [String] = []
    func get(_ account: String) throws -> Data? {
        if failRead == account { throw Failure.read }
        return entries[account]
    }
    func set(_ data: Data, account: String) throws {
        writes.append(account)
        if failWrite == account {
            failWrite = nil
            if writeBeforeThrow { entries[account] = data }
            throw Failure.write
        }
        if failRollback == account, writes.filter({ $0 == account }).count > 1 { throw Failure.rollback }
        entries[account] = data
    }
    func remove(_ account: String) throws { entries.removeValue(forKey: account) }
}

final class SettingsLayoutRestoreTests: XCTestCase {
    @MainActor func testThemeWriteFailureRestoresPriorLayoutAndCatalog() throws {
        let suite = "Lenta.LayoutTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcuts = KeyboardShortcuts(defaults: defaults)
        let store = LayoutTestStore()
        let original = ["history-order": Data("[]".utf8), "collections": Data("{}".utf8)]
        store.entries = original
        store.failWrite = "collections"
        store.writeBeforeThrow = true
        var catalog = CollectionCatalog()
        try catalog.setTheme(.eleven, device: "a")
        XCTAssertThrowsError(try AppModel.persistRestoredLayout(["История": [UUID()]], chronological: [],
            bindings: [:], shortcuts: shortcuts, store: store, catalog: catalog))
        XCTAssertTrue(store.writes.contains("collections"))
        XCTAssertEqual(store.entries, original)
    }

    @MainActor func testReadAndRegistrationFailuresLeaveNoPartialLayoutAndRetryWorks() throws {
        let suite = "Lenta.LayoutTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcuts = KeyboardShortcuts(defaults: defaults)
        let store = LayoutTestStore()
        let history = [UUID()], section = [UUID()]
        let bindings = [ShortcutAction.open.rawValue: ShortcutAction.open.initial]
        func restore() throws {
            _ = try AppModel.persistRestoredLayout(["История": history, "Work": section], chronological: ["Work"],
                                                   bindings: bindings, shortcuts: shortcuts, store: store)
        }
        store.failRead = "chronological-sections"
        XCTAssertThrowsError(try restore())
        XCTAssertTrue(store.writes.isEmpty)
        store.failRead = nil
        shortcuts.validateGlobals = { _ in throw LayoutTestStore.Failure.registration }
        XCTAssertThrowsError(try restore())
        XCTAssertEqual(store.writes.count, 3)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertNil(defaults.data(forKey: "keyboard.shortcuts"))
        shortcuts.validateGlobals = nil
        try restore()
        XCTAssertEqual(KeyboardShortcuts(defaults: defaults).custom, bindings)
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode([UUID].self, from: XCTUnwrap(store.entries["history-order"])), history)
        XCTAssertEqual(try decoder.decode([String: [UUID]].self, from: XCTUnwrap(store.entries["section-orders"])), ["Work": section])
        XCTAssertEqual(try decoder.decode(Set<String>.self, from: XCTUnwrap(store.entries["chronological-sections"])), ["Work"])
    }

    @MainActor func testRollbackStillRestoresEarlierEntriesAfterSecondFailure() throws {
        let suite = "Lenta.LayoutTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LayoutTestStore()
        let oldHistory = Data("[]".utf8)
        store.entries = ["history-order": oldHistory, "section-orders": Data("{}".utf8)]
        store.failWrite = "chronological-sections"
        store.failRollback = "section-orders"
        XCTAssertThrowsError(try AppModel.persistRestoredLayout(
            ["История": [UUID()], "Work": [UUID()]], chronological: ["Work"],
            bindings: [:], shortcuts: KeyboardShortcuts(defaults: defaults), store: store)) { error in
            XCTAssertTrue(error.localizedDescription.contains(L10n.tr("Восстановление не завершено: ")))
        }
        XCTAssertEqual(store.entries["history-order"], oldHistory)
        XCTAssertNil(defaults.data(forKey: "keyboard.shortcuts"))
    }

    @MainActor func testEveryStorageErrorPreservesOriginalLayoutAndShortcuts() throws {
        let suite = "Lenta.LayoutTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let accounts = ["history-order", "section-orders", "chronological-sections"]
        let bindings = [ShortcutAction.open.rawValue: ShortcutAction.open.initial]
        for account in accounts {
            for afterWrite in [false, true] {
                let store = LayoutTestStore()
                store.entries = ["history-order": Data("[]".utf8), "chronological-sections": Data("[]".utf8)]
                let original = store.entries
                store.failWrite = account
                store.writeBeforeThrow = afterWrite
                defaults.removeObject(forKey: "keyboard.shortcuts")
                let shortcuts = KeyboardShortcuts(defaults: defaults)
                var registrations = 0
                shortcuts.validateGlobals = { _ in registrations += 1 }
                XCTAssertThrowsError(try AppModel.persistRestoredLayout(
                    ["История": [UUID()], "Work": [UUID()]], chronological: ["Work"],
                    bindings: bindings, shortcuts: shortcuts, store: store))
                XCTAssertEqual(store.entries, original, account)
                XCTAssertEqual(registrations, 0)
                XCTAssertTrue(shortcuts.custom.isEmpty)
                XCTAssertNil(defaults.data(forKey: "keyboard.shortcuts"))
                XCTAssertTrue(KeyboardShortcuts(defaults: defaults).custom.isEmpty)
            }
        }
    }
}
