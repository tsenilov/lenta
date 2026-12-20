import AppKit
import XCTest
import LentaCore
@testable import Lenta

final class Release37PairTests: XCTestCase {
    @MainActor func testTwoIndependentProfilesMergeRulesAndOfflineChangesAfterRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let boards = [NSPasteboard.withUniqueName(), NSPasteboard.withUniqueName()]
        let suites = (0...1).map { "LentaPair.\(root.lastPathComponent).\($0)" }
        let cloud = AccountCloud()
        defer {
            for board in boards { board.releaseGlobally() }
            for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
            try? FileManager.default.removeItem(at: root)
        }
        @MainActor func make(_ n: Int) throws -> AppModel {
            let id = "profile-\(n)"
            let model = AppModel(testDirectory: root.appendingPathComponent(id), pasteboard: boards[n],
                                 deviceID: id, settingsDefaults: try XCTUnwrap(UserDefaults(suiteName: suites[n])),
                                 updateChannelEnabled: false)
            model.auth.connected = true
            model.provider = cloud
            return model
        }
        let counts = boards.map(\.changeCount)
        let left = try make(0), right = try make(1)
        @MainActor func exchange(_ a: AppModel, _ b: AppModel) async {
            for mac in [a, b, a, b] { await mac.synchronize() }
            for mac in [a, b] { XCTAssertFalse(mac.syncFailed, mac.error ?? "") }
        }
        @MainActor func add(_ model: AppModel, _ host: String) -> UUID {
            let id = UUID()
            var content = CardText.content("https://\(host)/trip", device: model.deviceID)
            content.kind = .link
            content.sourceBundleID = "org.fixture.browser"
            XCTAssertTrue(model.change(.insert(content), clip: id))
            return id
        }
        let first = add(left, "docs.example.org")
        let excluded = add(left, "ads.example.org")
        var rule = SmartCollection(name: "Travel", query: "trip", filter: ClipFilter())
        rule.conditions.domains = "example.org"
        rule.conditions.excludedDomains = "ads.example.org"
        rule.conditions.sources = ["org.fixture.browser", "org.fixture.reader"]
        try left.saveRule(rule)
        try left.setPinned(first, true)
        await exchange(left, right)
        XCTAssertEqual(right.smartCollections, [rule])
        right.openSection(rule.destination)
        XCTAssertEqual(right.clips.map(\.id), [first])
        XCTAssertTrue(right.isPinned(first))
        let third = add(right, "example.org")
        let fourth = add(left, "other.test")
        XCTAssertTrue(right.change(.favorite(true), clip: third))
        rule.conditions.domains = "example.org, other.test"
        try left.saveRule(rule)
        await exchange(left, right)
        for mac in [left, right] {
            mac.openSection(rule.destination)
            XCTAssertEqual(Set(mac.clips.map(\.id)), [first, third, fourth])
            XCTAssertTrue(mac.replica.clips[third]?.isFavorite == true)
            XCTAssertEqual(mac.replica.visible.count, 4)
        }
        left.requestChange(.delete, clip: excluded)
        await left.waitForPendingEdits()
        await exchange(left, right)
        await right.prepareForTermination()
        let restarted = try make(1)
        await exchange(left, restarted)
        restarted.openSection(rule.destination)
        XCTAssertEqual(restarted.smartCollections, [rule])
        XCTAssertEqual(Set(restarted.clips.map(\.id)), [first, third, fourth])
        XCTAssertEqual(restarted.replica.visible.count, 3)
        XCTAssertEqual(boards.map(\.changeCount), counts)
        await left.prepareForTermination()
        await restarted.prepareForTermination()
    }
}
