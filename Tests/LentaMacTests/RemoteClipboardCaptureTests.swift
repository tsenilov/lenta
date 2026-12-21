import AppKit
import XCTest
import LentaCore
@testable import Lenta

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
