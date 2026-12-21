import AppKit
import LentaCore
import SwiftUI
import XCTest
@testable import Lenta

private actor ModelSpotlightBackend: SpotlightBackend {
    private(set) var records: [UUID: SpotlightRecord] = [:]
    private(set) var submitted = Set<UUID>()
    func open() async throws {}
    func clear() async throws { records.removeAll() }
    func delete(_ ids: [UUID]) async throws {
        for id in ids { records.removeValue(forKey: id) }
    }
    func index(_ records: [SpotlightRecord]) async throws {
        submitted.formUnion(records.map(\.id))
        for record in records { self.records[record.id] = record }
    }
}

@MainActor final class SpotlightModelTests: XCTestCase {
    private func waitForIndex(_ backend: ModelSpotlightBackend,
                              _ predicate: ([UUID: SpotlightRecord]) -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        repeat {
            if predicate(await backend.records) { return }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        XCTFail("The model did not reconcile Spotlight with the committed history")
    }

    func testCommitSyncScopeAndDeletionUpdateSpotlightWithoutSharingPermission() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "org.lenta.spotlight.model." + UUID().uuidString
        let homeDefaults = try XCTUnwrap(UserDefaults(suiteName: suite + ".home"))
        let workDefaults = try XCTUnwrap(UserDefaults(suiteName: suite + ".work"))
        let homeBoard = NSPasteboard.withUniqueName()
        let workBoard = NSPasteboard.withUniqueName()
        defer {
            homeDefaults.removePersistentDomain(forName: suite + ".home")
            workDefaults.removePersistentDomain(forName: suite + ".work")
            homeBoard.releaseGlobally()
            workBoard.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let backend = ModelSpotlightBackend(), homeBackend = ModelSpotlightBackend()
        let index = SpotlightIndex(defaults: workDefaults, backend: backend)
        let homeIndex = SpotlightIndex(defaults: homeDefaults, backend: homeBackend)
        let home = AppModel(testDirectory: directory.appendingPathComponent("home"), pasteboard: homeBoard,
                            deviceID: "home", settingsDefaults: homeDefaults, updateChannelEnabled: false,
                            testSpotlightIndex: homeIndex)
        let work = AppModel(testDirectory: directory.appendingPathComponent("work"), pasteboard: workBoard,
                            deviceID: "work", settingsDefaults: workDefaults, updateChannelEnabled: false,
                            testSpotlightIndex: index)
        index.start()
        homeIndex.start()
        XCTAssertTrue(work.spotlightSupported && home.spotlightSupported)
        XCTAssertFalse(work.spotlightEnabled)
        XCTAssertEqual(work.spotlightScope, .local)

        let cloud = AccountCloud()
        home.provider = cloud; home.auth.connected = true
        work.provider = cloud; work.auth.connected = true
        func sync() async {
            for model in [home, work, home, work] {
                await model.synchronize()
                XCTAssertFalse(model.syncFailed, model.error ?? "")
            }
        }
        await sync()
        let local = UUID(), remote = UUID()
        XCTAssertTrue(home.change(.insert(CardText.content("Remote", device: "Home")), clip: remote))
        XCTAssertTrue(work.change(.insert(CardText.content("Local", device: "Work")), clip: local))
        await sync()
        XCTAssertNil(work.spotlightClip(id: local))
        work.spotlightEnabled = true
        try await waitForIndex(backend) { Set($0.keys) == [local] }
        XCTAssertEqual(work.spotlightClip(id: local)?.id, local)
        XCTAssertNil(work.spotlightClip(id: remote))

        work.spotlightScope = .allDevices
        try await waitForIndex(backend) { Set($0.keys) == [local, remote] }
        XCTAssertEqual(work.spotlightClip(id: remote)?.id, remote)

        XCTAssertTrue(work.change(.title("Renamed local card"), clip: local))
        try await waitForIndex(backend) { $0[local]?.title == "Renamed local card" }
        XCTAssertTrue(home.change(.favorite(true), clip: remote))
        await sync()
        work.spotlightScope = .favorites
        try await waitForIndex(backend) { Set($0.keys) == [remote] }
        XCTAssertNil(work.spotlightClip(id: local))

        XCTAssertTrue(home.change(.delete, clip: remote))
        await sync()
        try await waitForIndex(backend) { $0.isEmpty }
        XCTAssertNil(work.spotlightClip(id: remote))

        work.spotlightScope = .local
        try await waitForIndex(backend) { Set($0.keys) == [local] }
        work.fatalError = "History unavailable"
        XCTAssertFalse(work.spotlightHistoryReady)
        XCTAssertNil(work.spotlightClip(id: local))
        work.spotlightEnabled = false
        XCTAssertFalse(work.spotlightEnabled)
        work.spotlightEnabled = true
        XCTAssertFalse(work.spotlightEnabled)
        XCTAssertNil(work.spotlightClip(id: local))
        work.fatalError = nil
        await work.prepareForTermination()
        let final = await backend.records
        XCTAssertTrue(final.isEmpty)
        XCTAssertFalse(homeDefaults.bool(forKey: "search.spotlight.enabled"))
        XCTAssertFalse(home.spotlightEnabled)
        XCTAssertEqual(home.spotlightScope, .local)
        let otherCards = await homeBackend.records
        XCTAssertTrue(otherCards.isEmpty)
        XCTAssertEqual(work.historyCount(on: "work"), 1)
        await home.prepareForTermination()
    }

    func testOCRConsentUpdatesTheSystemProjectionOfExistingImages() async throws {
        let suite = "org.lenta.spotlight.ocr." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let board = NSPasteboard.withUniqueName()
        let priorOCR = UserDefaults.standard.object(forKey: "search.ocr.enabled")
        defer {
            UserDefaults.standard.set(priorOCR, forKey: "search.ocr.enabled")
            defaults.removePersistentDomain(forName: suite)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let backend = ModelSpotlightBackend()
        let spotlight = SpotlightIndex(defaults: defaults, backend: backend)
        let ocr = LocalTextIndex(store: MemorySecretStore(), recognize: { _ in "Recognized fixture" },
                                 isLowPower: { false })
        ocr.enabled = false
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "fixture",
                             testTextIndex: ocr, settingsDefaults: defaults, updateChannelEnabled: false,
                             testSpotlightIndex: spotlight)
        spotlight.start()
        model.spotlightEnabled = true
        let id = UUID()
        let content = ClipContent(kind: .image, text: "Synthetic image", source: "Fixture", deviceName: "Mac",
                                  fingerprint: "image", representations: ["public.png": Data([1])])
        XCTAssertTrue(model.change(.insert(content), clip: id))
        try await waitForIndex(backend) { $0[id]?.text == "Synthetic image" }
        ocr.enabled = true
        ocr.schedule(model.library.visible)
        try await waitForIndex(backend) { $0[id]?.text.contains("Recognized fixture") == true }
        ocr.enabled = false
        try await waitForIndex(backend) { $0[id]?.text == "Synthetic image" }
        XCTAssertEqual(model.spotlightClip(id: id)?.id, id)
        try ocr.clear()
        model.spotlightEnabled = false
        await model.prepareForTermination()
        let final = await backend.records
        XCTAssertTrue(final.isEmpty)
    }

    func testChoosingFavoritesBeforeEnablingNeverSubmitsOrdinaryCards() async throws {
        let suite = "org.lenta.spotlight.scope." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let board = NSPasteboard.withUniqueName()
        defer {
            defaults.removePersistentDomain(forName: suite)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let backend = ModelSpotlightBackend()
        let spotlight = SpotlightIndex(defaults: defaults, backend: backend)
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "settings",
                             settingsDefaults: defaults, updateChannelEnabled: false, testSpotlightIndex: spotlight)
        spotlight.start()
        let favorite = UUID()
        XCTAssertTrue(model.change(.insert(CardText.content("Ordinary", device: "Mac")), clip: UUID()))
        XCTAssertTrue(model.change(.insert(CardText.content("Favorite", device: "Mac")), clip: favorite))
        XCTAssertTrue(model.change(.favorite(true), clip: favorite))
        model.spotlightScope = .favorites
        XCTAssertFalse(model.spotlightEnabled)
        XCTAssertFalse(spotlight.hasPendingWork)
        model.spotlightEnabled = true
        try await waitForIndex(backend) { Set($0.keys) == [favorite] }
        await model.prepareForTermination()
        let submitted = await backend.submitted
        XCTAssertEqual(submitted, [favorite])
    }

    func testSpotlightSettingsCanBeFoundAndRenderedInBothStates() async throws {
        _ = NSApplication.shared
        _ = NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let suite = "org.lenta.spotlight.settings." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let board = NSPasteboard.withUniqueName()
        defer {
            defaults.removePersistentDomain(forName: suite)
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let spotlight = SpotlightIndex(defaults: defaults, backend: ModelSpotlightBackend())
        let model = AppModel(testDirectory: directory, pasteboard: board, deviceID: "settings",
                             settingsDefaults: defaults, updateChannelEnabled: false, testSpotlightIndex: spotlight)
        let previews = ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1"
        for enabled in [false, true] {
            model.spotlightEnabled = enabled
            let host = NSHostingView(rootView: PreferencesView(model: model, auth: model.auth, page: .general)
                .environment(\.accessibilityEnabled, true))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 680),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.appearance = NSAppearance(named: .aqua)
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(150))
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
            XCTAssertTrue(window.performKeyEquivalent(with: event))
            try await Task.sleep(for: .milliseconds(120))
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
            editor.insertText("Spotlight", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(160))
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            try await Task.sleep(for: .milliseconds(380))
            let visible = SettingsDestination.results("Spotlight")
            XCTAssertTrue(visible.contains { $0.page == .privacy && $0.heading == L10n.tr("Поиск Spotlight") })
            // The privacy content fits at this window height, so zero scroll
            // offset is valid. Render the selected pane and check its controls
            // with the same native AX reader used by the rest of the settings.
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            XCTAssertGreaterThan(try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).count, 2000)
            if let helper = ProcessInfo.processInfo.environment["LENTA_AX_READER"] {
                window.title = "Lenta AX fixture Spotlight \(UUID().uuidString)"
                let controls = [
                    ("AXPopUpButton|AXComboBox|AXMenuButton|AXButton", L10n.tr("Область индексации")),
                    ("AXCheckBox|AXSwitch", L10n.tr("Показывать историю в Spotlight"))
                ]
                let result = try await inspectFixture(window: window, helper: helper, controls: controls)
                if result != 3 { XCTAssertEqual(result, 0) }
            }
            XCTAssertEqual(model.spotlightEnabled, enabled)
            if previews { try captureSettingsPreview(host, name: enabled ? "spotlight-enabled" : "spotlight-disabled") }
        }
        model.spotlightEnabled = false
        await model.prepareForTermination()
    }

}
