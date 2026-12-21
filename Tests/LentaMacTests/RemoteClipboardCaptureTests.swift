import AppKit
import XCTest
import LentaCore
@testable import Lenta

// A promised pasteboard representation can supply additional types during a
// read without replacing the item or incrementing the pasteboard generation.
private final class DeferredRemoteCopy: NSObject, NSPasteboardItemDataProvider {
    let board: NSPasteboard
    let value: String
    init(_ board: NSPasteboard, value: String) {
        self.board = board
        self.value = value
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        item.setString(value, forType: type)
        let marker = NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")
        board.addTypes([marker], owner: nil)
        board.setData(Data(), forType: marker)
    }
}

@MainActor final class RemoteClipboardCaptureTests: XCTestCase {
    func testRemoteMarkerSuppressesWholeCaptureButAllowsExplicitReadAndLocalRecopy() async throws {
        for useAsync in [false, true] {
            let suite = "org.lenta.remote-copy." + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
            let board = NSPasteboard.withUniqueName()
            defer {
                board.releaseGlobally()
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: root)
            }
            defaults.set(true, forKey: "recordingEnabled")
            defaults.set("", forKey: "excludedApps")
            defaults.set(true, forKey: "excludedApps.explicit")
            let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "fixture",
                                 settingsDefaults: defaults, updateChannelEnabled: false)

            model.paused = false
            @MainActor func capture() async {
                if useAsync { await model.captureAsync(sourceApplication: nil) }
                else { model.capture(sourceApplication: nil) }
                await model.waitForPendingEdits()
            }

            for index in [0, 1] {
                let items = [NSPasteboardItem(), NSPasteboardItem()]
                XCTAssertTrue(items[0].setString("first", forType: .string))
                XCTAssertTrue(items[1].setString("second", forType: .string))
                XCTAssertTrue(items[index].setData(Data(), forType: .init("com.apple.is-remote-clipboard")))
                board.clearContents()
                XCTAssertTrue(board.writeObjects(items))
                await capture()
                XCTAssertTrue(model.library.visible.isEmpty)
                XCTAssertEqual(CardText.readText(board), "first")
            }

            board.clearContents()
            XCTAssertTrue(board.setString("first", forType: .string))
            await capture()
            XCTAssertEqual(model.library.visible.compactMap { $0.content?.value.text }, ["first"])
            await model.prepareForTermination()
        }
    }

    private func exchange(_ home: AppModel, _ work: AppModel) async {
        for mac in [home, work, home, work] {
            await mac.synchronize()
            XCTAssertFalse(mac.syncFailed, mac.error ?? "")
        }
    }

    func testLateRemoteMarkerSkipsWholeBatchDuringStartup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let suite = "org.lenta.startup.remote." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "recordingEnabled")
        defaults.set("", forKey: "excludedApps")
        defaults.set(true, forKey: "excludedApps.explicit")
        let work = AppModel(testDirectory: root, pasteboard: board, deviceID: "work",
                            deferHistory: true, settingsDefaults: defaults, updateChannelEnabled: false)
        work.beginStartupObservation()
        XCTAssertFalse(work.paused)
        let first = NSPasteboardItem(), second = NSPasteboardItem()
        let provider = DeferredRemoteCopy(board, value: "second")
        XCTAssertTrue(first.setString("first", forType: .string))
        XCTAssertTrue(second.setDataProvider(provider, forTypes: [.string]))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([first, second]))
        await work.captureAsync(sourceApplication: nil)
        withExtendedLifetime(provider) {}
        XCTAssertTrue(board.types?.contains(.init("com.apple.is-remote-clipboard")) == true)
        XCTAssertFalse(work.hasPendingWrites)
        board.clearContents()
        XCTAssertTrue(board.setString("local", forType: .string))
        await work.captureAsync(sourceApplication: nil)
        await work.openInitialHistory()
        await work.waitForPendingEdits()
        XCTAssertEqual(work.clips.map(\.displayTitle), ["local"])
        await work.prepareForTermination()
    }

    func testLateRemoteMarkerDoesNotCreateAnUnpinnedWorkCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let homeBoard = NSPasteboard.withUniqueName(), workBoard = NSPasteboard.withUniqueName()
        defer { homeBoard.releaseGlobally(); workBoard.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let home = AppModel(testDirectory: root.appendingPathComponent("home"), pasteboard: homeBoard, deviceID: "home")
        let work = AppModel(testDirectory: root.appendingPathComponent("work"), pasteboard: workBoard, deviceID: "work")
        let cloud = AccountCloud()
        home.deviceName = "Mac Home"
        work.deviceName = "Mac Work"
        for model in [home, work] {
            model.paused = false
            model.provider = cloud
            model.auth.connected = true
        }
        await exchange(home, work)
        let marker = NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")
        let text = "продолжай"
        homeBoard.clearContents()
        XCTAssertTrue(homeBoard.setString(text, forType: .string))
        await home.captureAsync(sourceApplication: nil)
        let homeID = try XCTUnwrap(home.clips.first?.id)
        XCTAssertFalse(home.isPinned(homeID))
        work.openSection("История")
        for asynchronous in [true, false] {
            let item = NSPasteboardItem()
            let provider = DeferredRemoteCopy(workBoard, value: text)
            XCTAssertTrue(item.setDataProvider(provider, forTypes: [.string]))
            workBoard.clearContents()
            XCTAssertTrue(workBoard.writeObjects([item]))
            let count = workBoard.changeCount
            XCTAssertFalse(workBoard.types?.contains(marker) == true)
            if asynchronous { await work.captureAsync(sourceApplication: nil) }
            else { work.capture(sourceApplication: nil) }
            withExtendedLifetime(provider) {}
            XCTAssertEqual(workBoard.changeCount, count)
            XCTAssertTrue(workBoard.types?.contains(marker) == true)
            XCTAssertEqual(CardText.readText(workBoard), text)
            XCTAssertTrue(work.clips.isEmpty)
            await exchange(home, work)
            XCTAssertTrue(work.query.isEmpty)
            XCTAssertTrue(work.clips.isEmpty)
            XCTAssertEqual(work.historySidebarCount, 0)
            XCTAssertEqual(home.historyCount(on: "work"), 0)
            XCTAssertEqual(work.records(in: AppModel.deviceSection("home")).map(\.id), [homeID])
        }
        work.openSection(AppModel.deviceSection("home"))
        XCTAssertEqual(work.clips.map(\.id), [homeID])
        work.openSection("История")
        workBoard.clearContents()
        XCTAssertTrue(workBoard.setString(text, forType: .string))
        await work.captureAsync(sourceApplication: nil)
        await exchange(home, work)
        XCTAssertEqual(work.clips.count, 1)
        XCTAssertEqual(work.clips.first?.content?.stamp.device, "work")
        XCTAssertNotEqual(work.clips.first?.id, homeID)
        await work.prepareForTermination()
        await home.prepareForTermination()
    }

    func testHomeCopyBelongsOnlyToHomeHistoryEvenAfterPinAndRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let boards = [NSPasteboard.withUniqueName(), NSPasteboard.withUniqueName()]
        let cloud = AccountCloud()
        defer {
            for board in boards { board.releaseGlobally() }
            try? FileManager.default.removeItem(at: root)
        }
        @MainActor func profile(_ index: Int) -> AppModel {
            let device = index == 0 ? "home" : "work"
            let model = AppModel(testDirectory: root.appendingPathComponent(device), pasteboard: boards[index],
                                 deviceID: device, updateChannelEnabled: false)
            model.deviceName = index == 0 ? "Mac Home" : "Mac Work"
            model.provider = cloud
            model.auth.connected = true
            model.paused = false
            return model
        }
        let home = profile(0), work = profile(1)
        await exchange(home, work)
        work.openSection("История")
        let untouched = boards[1].changeCount
        boards[0].clearContents()
        XCTAssertTrue(boards[0].setString("продолжай", forType: .string))
        await home.captureAsync(sourceApplication: nil)
        let homeID = try XCTUnwrap(home.clips.first?.id)
        await exchange(home, work)
        XCTAssertTrue(work.query.isEmpty)
        XCTAssertTrue(work.clips.isEmpty)
        XCTAssertEqual(work.records(in: AppModel.deviceSection("home")).map(\.id), [homeID])

        try home.setPinned(homeID, true)
        await exchange(home, work)
        XCTAssertTrue(work.isPinned(homeID))
        XCTAssertTrue(work.clips.isEmpty)
        XCTAssertEqual(work.historySidebarCount, 0)
        XCTAssertTrue(work.clipsForSelectedPaste.isEmpty)
        XCTAssertEqual(boards[1].changeCount, untouched)
        let local = UUID()
        XCTAssertTrue(work.change(.insert(CardText.content("Local", device: "Mac Work")), clip: local))
        try work.setPinned(local, true)
        await exchange(home, work)
        XCTAssertEqual(work.clips.map(\.id), [local])
        XCTAssertEqual(home.clips.map(\.id), [homeID])
        let recent = UUID()
        XCTAssertTrue(home.change(.insert(CardText.content("Newer", device: "Mac Home")), clip: recent))
        await exchange(home, work)
        XCTAssertEqual(home.clips.map(\.id), [homeID, recent])
        XCTAssertEqual(work.historySidebarCount, 1)
        work.filter.type = .text
        XCTAssertEqual(work.clips.map(\.id), [local])
        work.openSection(AppModel.deviceSection("home"))
        XCTAssertEqual(work.clips.map(\.id), [homeID, recent])
        work.openSection("История")
        XCTAssertEqual(work.clips.map(\.id), [local])
        await work.prepareForTermination()
        let reopened = profile(1)
        XCTAssertEqual(reopened.clips.map(\.id), [local])
        XCTAssertEqual(reopened.historySidebarCount, 1)
        reopened.openSection(AppModel.deviceSection("home"))
        XCTAssertEqual(reopened.clips.map(\.id), [homeID, recent])
        await reopened.prepareForTermination()
        await home.prepareForTermination()
    }

    func testWorkCopyMirroredToHomeIsNotUploadedBackAsHomeHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let local = NSPasteboard.withUniqueName(), mirror = NSPasteboard.withUniqueName()
        defer { local.releaseGlobally(); mirror.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let work = AppModel(testDirectory: root.appendingPathComponent("work"), pasteboard: local, deviceID: "work")
        let home = AppModel(testDirectory: root.appendingPathComponent("home"), pasteboard: mirror, deviceID: "home")
        let cloud = AccountCloud()
        work.deviceName = "Mac Work"
        home.deviceName = "Mac Home"
        for model in [work, home] {
            model.paused = false
            model.provider = cloud
            model.auth.connected = true
        }
        func exchange() async {
            for _ in 0..<3 { await work.synchronize(); await home.synchronize() }
        }
        mirror.clearContents()
        XCTAssertTrue(mirror.setString("Home only", forType: .string))
        await home.captureAsync(sourceApplication: nil)
        await exchange()
        work.openSection(AppModel.deviceSection("home"))
        XCTAssertEqual(work.clips.map(\.displayTitle), ["Home only"])
        local.clearContents()
        XCTAssertTrue(local.setString("Work only", forType: .string))
        await work.captureAsync(sourceApplication: nil)
        let id = try XCTUnwrap(work.library.devices["work"]?.first?.id)
        mirror.clearContents()
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString("Work only", forType: .string))
        XCTAssertTrue(item.setData(Data(), forType: .init("com.apple.is-remote-clipboard")))
        XCTAssertTrue(mirror.writeObjects([item]))
        let version = mirror.changeCount
        await home.captureAsync(sourceApplication: nil)
        await exchange()
        XCTAssertEqual(mirror.changeCount, version)
        XCTAssertEqual(work.query, "")
        XCTAssertEqual(work.section, AppModel.deviceSection("home"))
        XCTAssertEqual(work.clips.map(\.displayTitle), ["Home only"])
        XCTAssertEqual(work.historyCount(on: "home"), 1)
        XCTAssertEqual(home.library.devices["work"]?.map(\.id), [id])
        XCTAssertEqual(work.library.visible.count, 2)
        // A genuine local copy of identical text still belongs on Home.
        mirror.clearContents()
        XCTAssertTrue(mirror.setString("Work only", forType: .string))
        await home.captureAsync(sourceApplication: nil)
        await exchange()
        XCTAssertEqual(work.historyCount(on: "home"), 2)
        XCTAssertTrue(work.clips.allSatisfy { $0.content?.stamp.device == "home" })
        XCTAssertFalse(work.clips.contains { $0.id == id })
        await work.prepareForTermination()
        await home.prepareForTermination()
    }
}
