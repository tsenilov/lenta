import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class LibraryOrganizationTests: XCTestCase {
    @MainActor private func fixture(_ test: (AppModel, URL, NSPasteboard) async throws -> Void) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let defaults = UserDefaults.standard
        let saved = ["sidebar.collapsed", "sidebar.width", "recordingEnabled"].map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in saved { defaults.set(value, forKey: key) }
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "left", testVersion: try MediaBuild.load().version)
        try await test(model, root, board)
        await model.waitForPendingEdits()
    }

    @MainActor @discardableResult private func add(_ text: String, to model: AppModel, source: String = "Browser B",
                                                    days: Int = 0, kind: ClipKind = .link) -> UUID {
        let id = UUID()
        var content = ClipContent(kind: kind, text: text, source: source, deviceName: "MacBook", fingerprint: id.uuidString)
        content.copiedAt = Date().addingTimeInterval(-Double(days) * 86400)
        XCTAssertTrue(model.change(.insert(content), clip: id))
        return id
    }

    @MainActor func testDraftCountUsesAllDevicesFiltersAndCurrentHistoryWithoutChangingShelf() async throws {
        try await fixture { model, _, _ in
            let note = add("rail", to: model, kind: .text)
            add("rail", to: model, days: 8)
            add("rail", to: model, source: "Finder")
            add("other", to: model)
            let link = add("rail", to: model)
            let deleted = add("rail", to: model)
            XCTAssertTrue(model.change(.delete, clip: deleted))
            model.openSection("Избранное")
            model.filter.type = .images
            var filter = ClipFilter()
            filter.type = .links
            filter.period = .week
            filter.source = "Browser B"
            var draft = SmartCollection(name: "", query: "", filter: filter)
            draft.query = " rail  "
            let input = SmartMatchPreview(draft, model: model)
            var remote = Replica(device: "other")
            remote.make(.insert(ClipContent(kind: .link, text: "rail", source: "Browser B",
                                            deviceName: "Remote", fingerprint: "remote")), clipID: UUID())
            let records = model.replica.clips.merging(remote.clips) { local, _ in local }
            let preview = try await input.scan(records, recognized: [:], unindexed: [])
            XCTAssertEqual(preview.count, 2)
            XCTAssertEqual(model.section, "Избранное")
            XCTAssertEqual(model.filter.type, .images)
            XCTAssertTrue(model.clips.isEmpty)
            draft.name = "Trains"
            XCTAssertEqual(input, SmartMatchPreview(draft, model: model))
            XCTAssertTrue(model.change(.title("rail"), clip: note))
            XCTAssertNotEqual(input, SmartMatchPreview(draft, model: model))
            draft.query = ""
            let filtered = try await SmartMatchPreview(draft, model: model).scan(model.replica.clips, recognized: [:], unindexed: [])
            XCTAssertEqual(filtered.count, 2)
            try model.saveRule(draft)
            XCTAssertEqual(model.clips.count, filtered.count)
            XCTAssertTrue(model.clips.contains { $0.id == link })
        }
    }

    @MainActor func testAdvancedPreviewAndSavedRuleAgreeAfterChangingCombination() async throws {
        try await fixture { model, _, _ in
            let a = add("https://sub.example.org/rail", to: model, source: "A")
            let b = add("https://example.org/rail", to: model, source: "B")
            let other = add("https://notexample.org/rail", to: model, source: "A")
            let third = add("https://example.org/rail3", to: model, source: "C")
            add("https://ads.example.org/rail", to: model, source: "A")
            add("https://example.org/rail4", to: model, source: "D")
            add("https://example.org/bus", to: model, source: "B")
            var rule = SmartCollection(name: "Travel", query: "rail", filter: ClipFilter())
            rule.conditions.sources = ["A", "B"]
            rule.conditions.excludedSources = ["D"]
            rule.conditions.domains = "Example.ORG, example.net"
            rule.conditions.excludedDomains = "ads.example.org"
            for any in [false, true] {
                rule.conditions.any = any
                let matches = any ? [a, b, other, third] : [a, b]
                let preview = try await SmartMatchPreview(rule, model: model).scan(model.replica.clips, recognized: [:], unindexed: [])
                XCTAssertEqual(preview.count, matches.count)
                let examples = preview.examples(in: model.replica.clips)
                XCTAssertEqual(examples.count, min(3, matches.count))
                XCTAssertTrue(Set(examples.map(\.id)).isSubset(of: Set(matches)))
                try model.saveRule(rule)
                XCTAssertEqual(Set(model.clips.map(\.id)), Set(matches))
            }
        }
    }

    @MainActor func testRecentExamplesTrackOCRAndDeletionWithoutSelectingOrCopying() async throws {
        try await fixture { model, _, board in
            add("rail secret", to: model, days: 5, kind: .text)
            let third = add("rail secret", to: model, days: 3, kind: .text)
            let first = add("https://example.org/rail?key=secret", to: model, days: 1)
            let second = add("rail secret", to: model, days: 2, kind: .text)
            let image = add("", to: model, kind: .image)
            let selection = model.selected
            let version = board.changeCount
            var rule = SmartCollection(name: "Travel", query: "rail", filter: ClipFilter())
            let input = SmartMatchPreview(rule, model: model)
            var result = try await input.scan(model.replica.clips, recognized: [:], unindexed: [image])
            XCTAssertEqual(result.count, 4)
            let initial = result.examples(in: model.replica.clips)
            XCTAssertEqual(initial.map(\.id), [first, second, third])
            XCTAssertEqual(initial.first?.title, "example.org")
            XCTAssertFalse(initial.contains { $0.title.contains("secret") || $0.detail.contains("secret") })
            let entry = LocalTextIndex.Entry(fingerprint: image.uuidString, text: "rail secret", formatVersion: 2)
            for _ in 0..<2 {
                result.include(image, entry: entry, clip: model.replica.clips[image], query: input.query)
            }
            XCTAssertEqual(result.count, 5)
            XCTAssertEqual(result.examples(in: model.replica.clips).map(\.id), [image, first, second])
            XCTAssertEqual(model.selected, selection)
            XCTAssertEqual(board.changeCount, version)
            rule.query = "bus"
            XCTAssertNotEqual(input, SmartMatchPreview(rule, model: model))
            rule.query = "rail"
            XCTAssertTrue(model.change(.delete, clip: first))
            XCTAssertNotEqual(input, SmartMatchPreview(rule, model: model))
            XCTAssertEqual(result.examples(in: model.replica.clips).map(\.id), [image, second])
            let updated = try await SmartMatchPreview(rule, model: model).scan(
                model.replica.clips, recognized: [image: entry], unindexed: [])
            XCTAssertEqual(updated.examples(in: model.replica.clips).map(\.id), [image, second, third])
        }
    }

    @MainActor func testExampleUsesSeparateURLAndScanHonorsCancellation() async throws {
        try await fixture { model, _, _ in
            let id = UUID()
            let url = "https://user:secret@docs.example.org/private?token=secret#secret"
            let content = ClipContent(kind: .text, text: "https://wrong.org", source: "Browser",
                                      deviceName: "Mac", fingerprint: id.uuidString,
                                      representations: ["public.url": Data(url.utf8)])
            XCTAssertTrue(model.change(.insert(content), clip: id))
            XCTAssertTrue(model.change(.title(url), clip: id))
            let rule = SmartCollection(name: "Docs", query: "", filter: ClipFilter())
            let input = SmartMatchPreview(rule, model: model)
            let records = model.replica.clips
            let result = try await input.scan(records, recognized: [:], unindexed: [])
            let example = try XCTUnwrap(result.examples(in: records).first)
            XCTAssertEqual(example.title, "docs.example.org")
            XCTAssertEqual(example.detail, "Browser")
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await input.scan(records, recognized: [:], unindexed: [])
            }
            do {
                _ = try await task.value
                XCTFail("Cancelled preview returned a result")
            } catch is CancellationError {}
        }
    }

    @MainActor func testLinksAcrossBrowsersAndOptionalSourceFilter() async throws {
        try await fixture { model, _, board in
            let browsers = [("Browser A", "org.example.browser.a"), ("Browser B", "org.example.browser.b"),
                            ("Browser C", "org.example.browser.c"), ("Browser D", "org.example.browser.d")]
            var filter = ClipFilter()
            filter.type = .links
            filter.period = .week
            var rule = SmartCollection(name: "Links", query: "", filter: filter)
            try model.saveRule(rule)
            for (index, browser) in browsers.enumerated() {
                let address = "https://example.org/browser-\(index)?q=1"
                let item = NSPasteboardItem()
                if index != 1 { item.setString(index == 2 ? "Title" : address, forType: .string) }
                if index != 0 { item.setString(address, forType: .URL) }
                board.clearContents()
                XCTAssertTrue(board.writeObjects([item]))
                let captured = try XCTUnwrap(RichClipboard.read(board, skipped: { XCTFail($0) }).items.first)
                let text = try XCTUnwrap(captured.text)
                let kind = AppModel.captureKind(captured, text: text)
                XCTAssertEqual(kind, .link)
                let content = ClipContent(kind: kind, text: text, source: browser.0, deviceName: "Mac",
                                          fingerprint: address, representations: captured.representations, sourceBundleID: browser.1)
                XCTAssertTrue(content.containsText("browser-\(index)"))
                XCTAssertTrue(model.change(.insert(content), clip: UUID()))
            }
            XCTAssertEqual(model.clips.count, browsers.count)
            rule.filter.source = "org.example.browser.a"
            try model.saveRule(rule)
            XCTAssertEqual(model.clips.compactMap { $0.content?.value.source }, ["Browser A"])
            for value in ["file:///tmp/sample", "javascript:void(0)", "http://", "https://example.org and text"] {
                XCTAssertEqual(AppModel.captureKind(ClipItem(representations: [:]), text: value), .text)
            }
        }
    }

    @MainActor func testRulesFollowNewMatchesAcrossReopenAndDeleteOnlyTheirDefinition() async throws {
        try await fixture { model, root, board in
            var filter = ClipFilter()
            filter.type = .links
            filter.period = .week
            filter.source = "Browser B"
            let rule = SmartCollection(name: "Travel", query: " rail ", filter: filter)
            let first = add("https://rail.example", to: model)
            add("rail", to: model, days: 8)
            add("rail", to: model, source: "Finder")
            add("rail", to: model, kind: .text)
            try model.saveRule(rule)
            XCTAssertEqual(model.clips.map(\.id), [first])
            XCTAssertEqual(model.activeRule, rule)
            let next = add("https://rail.example/map", to: model)
            XCTAssertEqual(model.clips.map(\.id), [next, first])
            XCTAssertFalse(model.canReorderCards)
            model.openSection("История")
            XCTAssertEqual(model.query, "")
            XCTAssertFalse(model.filter.active)
            XCTAssertEqual(model.clips.count, 5)
            let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "left")
            XCTAssertEqual(reopened.smartCollections, [rule])
            reopened.openSection(rule.destination)
            XCTAssertEqual(reopened.clips.map(\.id), [next, first])
            var edited = rule
            edited.query = ""
            edited.filter.type = .text
            try reopened.saveRule(edited)
            XCTAssertEqual(reopened.clips.count, 3)
            try reopened.removeRule(edited)
            XCTAssertEqual(reopened.section, "История")
            XCTAssertEqual(reopened.clips.count, 5)
            XCTAssertTrue(reopened.smartCollections.isEmpty)
        }
    }

    @MainActor func testOneInboxDismissalIsLocalSurvivesRestartAndAllowsRedelivery() async throws {
        try await fixture { sender, root, board in
            let home = root.appendingPathComponent("receiver")
            let receiver = AppModel(testDirectory: home, pasteboard: board, deviceID: "right")
            let cloud = AccountCloud()
            for model in [sender, receiver] { model.provider = cloud; model.auth.connected = true }
            let first = add("first", to: sender, kind: .text)
            let other = add("other", to: sender, kind: .text)
            let count = board.changeCount
            await sender.synchronize()
            await receiver.synchronize()
            await sender.synchronize()
            for id in [first, other] { try sender.sendCard(id, to: receiver.deviceID) }
            await sender.synchronize()
            await receiver.synchronize()
            receiver.openSection(AppModel.inbox)
            XCTAssertEqual(Set(receiver.clips.map(\.id)), [first, other])
            let old = receiver.inboxDeliveryIDs(for: first)
            XCTAssertEqual(old.count, 1)
            receiver.markAll()
            let catalog = receiver.collectionCatalog
            try receiver.dismissInboxDeliveries(old)
            XCTAssertEqual(receiver.collectionCatalog, catalog)
            XCTAssertEqual(receiver.clips.map(\.id), [other])
            XCTAssertEqual(receiver.marked, [other])
            XCTAssertEqual(receiver.clipsForSelectedPaste.map(\.id), [other])
            XCTAssertEqual(Set(receiver.library.visible.map(\.id)), [first, other])
            let reopened = AppModel(testDirectory: home, pasteboard: board, deviceID: "right")
            XCTAssertEqual(reopened.inboxClips.map(\.id), [other])
            await receiver.synchronize()
            await sender.synchronize()
            XCTAssertEqual(Set(sender.library.visible.map(\.id)), [first, other])
            try sender.sendCard(first, to: receiver.deviceID)
            await sender.synchronize()
            await receiver.synchronize()
            try receiver.dismissInboxDeliveries(old)
            XCTAssertEqual(Set(receiver.clips.map(\.id)), [first, other])
            XCTAssertTrue(old.isDisjoint(with: receiver.inboxDeliveryIDs(for: first)))
            for id in [first, other] { try receiver.dismissInboxDeliveries(receiver.inboxDeliveryIDs(for: id)) }
            XCTAssertTrue(receiver.inboxClips.isEmpty)
            XCTAssertEqual(receiver.section, "История")
            XCTAssertEqual(board.changeCount, count)
        }
    }

    @MainActor func testNamesPinsAndInboxSyncWithoutChangingClipboard() async throws {
        try await fixture { left, root, board in
            let rightPath = root.appendingPathComponent("right")
            let right = AppModel(testDirectory: rightPath, pasteboard: board, deviceID: "right")
            let cloud = AccountCloud()
            left.auth.connected = true
            right.auth.connected = true
            left.provider = cloud
            right.provider = cloud
            right.setSharesSettings(false)
            let reopened = AppModel(testDirectory: rightPath, pasteboard: board, deviceID: "right")
            XCTAssertFalse(reopened.sharesSettings)
            XCTAssertTrue(left.sharesSettings)
            let id = add("Hello", to: left, kind: .text)
            let newer = add("Another", to: left, kind: .text)
            try left.renameCard(id, to: " Greeting ")
            await left.waitForPendingEdits()
            try left.setPinned(id, true)
            XCTAssertEqual(left.clips.map(\.id), [id, newer])
            XCTAssertFalse(left.canClean(try XCTUnwrap(left.replica.clips[id])))
            let rule = SmartCollection(name: "Snippets", query: "Greeting", filter: ClipFilter())
            try left.saveRule(rule)
            XCTAssertEqual(left.clips.map(\.id), [id])
            XCTAssertEqual(left.clips.first?.content?.value.text, "Hello")
            let changeCount = board.changeCount
            await left.synchronize()
            await right.synchronize()
            await left.synchronize()
            await right.synchronize()
            try left.sendCard(id, to: right.deviceID)
            await left.synchronize()
            await right.synchronize()
            XCTAssertFalse(right.syncFailed, right.error ?? "")
            XCTAssertEqual(board.changeCount, changeCount)
            XCTAssertEqual(right.inboxClips.map(\.id), [id])
            XCTAssertTrue(left.inboxClips.isEmpty)
            XCTAssertTrue(right.isPinned(id))
            XCTAssertEqual(right.smartCollections, [rule])
            right.openSection(rule.destination)
            XCTAssertEqual(right.clips.map(\.id), [id])
            XCTAssertEqual(right.clips.first?.displayTitle, "Greeting")
            right.openSection(AppModel.inbox)
            try right.clearInbox()
            XCTAssertTrue(right.inboxClips.isEmpty)
            try left.sendCard(id, to: right.deviceID)
            await left.synchronize()
            await right.synchronize()
            XCTAssertEqual(right.inboxClips.map(\.id), [id])
            try left.renameCard(id, to: "")
            await left.waitForPendingEdits()
            XCTAssertTrue(left.clips.isEmpty)
            XCTAssertThrowsError(try left.renameCard(id, to: String(repeating: "a", count: 121)))
        }
    }

    @MainActor func testTemporarySessionCanEraseWithoutWritingPrivateCardsToDisk() async throws {
        try await fixture { _, root, board in
            let broken = root.appendingPathComponent("temporary")
            try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
            try Data().write(to: broken.appendingPathComponent("Local"))
            let model = AppModel(testDirectory: broken, pasteboard: board, deviceID: "temp")
            XCTAssertTrue(model.temporaryStorage)
            let id = add("Temporary content", to: model, kind: .text)
            model.requestChange(.delete, clip: id)
            await model.waitForPendingEdits()
            XCTAssertTrue(model.library.visible.isEmpty)
            XCTAssertNil(model.replica.clips[id]?.content)
            XCTAssertFalse(FileManager.default.fileExists(atPath: broken.appendingPathComponent("Local/Trash").path))
        }
    }

    @MainActor func testClearingSearchKeepsRuleAndExplicitNavigationRestoresHistoryPins() async throws {
        try await fixture { model, _, _ in
            let id = add("text", to: model)
            let next = add("test", to: model)
            let rule = SmartCollection(name: "Look up", query: "test", filter: ClipFilter())
            try model.saveRule(rule)
            XCTAssertEqual(model.query, "")
            model.query = "text"
            XCTAssertTrue(model.clips.isEmpty)
            model.query = ""
            XCTAssertEqual(model.section, rule.destination)
            XCTAssertEqual(model.clips.map(\.id), [next])
            XCTAssertEqual(model.smartCollections, [rule])
            model.openSection("История")
            try model.setPinned(id, true)
            XCTAssertFalse(model.moveCards([next], onto: id))
            XCTAssertEqual(model.clips.map(\.id), [id, next])
            model.openSection(rule.destination)
            XCTAssertEqual(model.clips.map(\.id), [next])
        }
    }

    @MainActor func testSmartRefinementKeepsSavedTextAndFiltersAcrossEscapeAndCatalogUpdates() async throws {
        try await fixture { model, _, _ in
            let first = add("https://rail.example", to: model)
            XCTAssertTrue(model.change(.title("Summer route"), clip: first))
            let second = add("https://rail.example/winter", to: model)
            add("https://air.example/summer", to: model)
            add("rail summer", to: model, source: "Finder")
            add("rail summer", to: model, days: 8)
            add("rail summer", to: model, kind: .text)
            var filter = ClipFilter()
            filter.type = .links
            filter.source = "Browser B"
            filter.period = .week
            var rule = SmartCollection(name: "Trains", query: "rail", filter: filter)
            model.query = "global"
            try model.saveRule(rule)
            model.restoreSearch()
            XCTAssertTrue(model.query.isEmpty)
            XCTAssertFalse(model.filter.active)
            XCTAssertEqual(model.clips.map(\.id), [second, first])
            model.displayedShortcutIDs = [second, first]
            model.query = "  SUMMER "
            XCTAssertNil(model.clipForShortcut(at: 0))
            XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [first])
            XCTAssertEqual(model.activeRule, rule)
            XCTAssertFalse(model.isGlobalSearch)
            XCTAssertFalse(model.canReorderCards)
            model.filter.source = "Finder"
            XCTAssertTrue(model.clips.isEmpty)
            model.filter = ClipFilter()
            XCTAssertEqual(model.clips.map(\.id), [first])
            model.markAll()
            XCTAssertTrue(model.cancelPanelSelectionOrSearch())
            XCTAssertEqual(model.query, "  SUMMER ")
            XCTAssertTrue(model.cancelPanelSelectionOrSearch())
            XCTAssertFalse(model.cancelPanelSelectionOrSearch())
            XCTAssertEqual(model.section, rule.destination)
            XCTAssertEqual(model.clips.map(\.id), [second, first])
            model.query = "summer"
            model.beginSmartCollection(name: "Another")
            XCTAssertEqual(model.editingRule?.query, rule.query)
            XCTAssertEqual(model.editingRule?.filter, rule.filter)
            XCTAssertNotEqual(model.editingRule?.id, rule.id)
            model.editingRule = nil
            rule.query = "winter"
            try model.updateOrganization(.save(rule))
            XCTAssertEqual(model.query, "summer")
            XCTAssertTrue(model.clips.isEmpty)
            model.query = ""
            XCTAssertEqual(model.clips.map(\.id), [second])
            model.query = "winter"
            try model.removeRule(rule)
            XCTAssertEqual(model.section, "История")
            XCTAssertTrue(model.query.isEmpty)
            XCTAssertEqual(model.previousSearch, "global")
            model.restoreSearch()
            XCTAssertEqual(model.query, "global")
            XCTAssertTrue(model.isGlobalSearch)
        }
    }

    @MainActor func testDuplicateChoiceAppliesToBothCapturePaths() async throws {
        try await fixture { model, _, board in
            model.paused = false
            model.keepDuplicates = false
            for index in 0..<4 {
                board.clearContents()
                XCTAssertTrue(board.setString("Again", forType: .string))
                if index == 2 { model.keepDuplicates = true }
                if index.isMultiple(of: 2) { model.capture(sourceApplication: nil) }
                else { await model.captureAsync(sourceApplication: nil) }
                XCTAssertEqual(model.library.visible.count, [1, 1, 2, 3][index])
            }
        }
    }

    @MainActor func testWordAndNearbyViewsPreserveSearchAndClipboard() async throws {
        try await fixture { model, _, board in
            let previous = board.changeCount
            add("Hotel Astoria", to: model, kind: .text)
            let id = add("Booking 7842 · Berlin", to: model, source: "Tickets", kind: .text)
            add("Berlin Hbf", to: model, source: "Tickets", kind: .text)
            model.query = "Berlin 7842"
            model.sidebarCollapsed = true
            let panel = ClipboardView(model: model, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {})
            let capture = ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1"
            if capture { try await render(panel, name: "words-offer", width: 992, height: 224) }
            model.setSearchAllWords(true)
            let anchor = try XCTUnwrap(model.focusedClip)
            XCTAssertEqual(anchor.id, id)
            if capture {
                try await render(panel, name: "words", width: 992, height: 300)
                try await render(NearbyCardsView(model: model, clip: anchor) { _ in XCTFail("Opening the sheet must not preview a card") },
                                 name: "nearby", width: 470, height: 260)
            }
            XCTAssertEqual(model.focusedClip?.id, id)
            XCTAssertEqual(model.query, "Berlin 7842")
            XCTAssertEqual(board.changeCount, previous)
        }
    }

    @MainActor func testMarkedQueueFromSearchSurvivesClearingQueryAndSelection() async throws {
        try await fixture { model, _, board in
            let ticket = "ICE 714"
            add("ICE 721 · Hamburg", to: model, kind: .text)
            for value in ["Berlin Hbf", "08:45", "A-217"] {
                add(ticket + " · " + value, to: model, source: "Tickets", kind: .text)
            }
            model.query = ticket
            let ordered = model.clips.map(\.id)
            XCTAssertEqual(ordered.count, 3)
            let previous = board.changeCount
            model.markAll()
            model.startMarkedSequence()
            XCTAssertEqual(model.sequenceRemaining, 3)
            if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
                model.sidebarCollapsed = true
                let panel = ClipboardView(model: model, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {})
                try await render(panel, name: "marked-sequence", width: 1060, height: 384)
            }
            model.query = ""
            XCTAssertTrue(model.marked.isEmpty)
            XCTAssertEqual(board.changeCount, previous)
            for id in ordered {
                let entry = try XCTUnwrap(model.prepareNextSequenceEntry())
                XCTAssertEqual(entry.clipID, id)
                model.finishSequenceEntry(entry.id)
            }
            XCTAssertNil(model.prepareNextSequenceEntry())
        }
    }

    @MainActor func testScopedPanelPreservesIdentityAndNeverBroadensAfterDeletion() async throws {
        try await fixture { model, _, _ in
            let name = L10n.language == .ru ? "Билеты" : "Tickets"
            let term = L10n.language == .ru ? "Берлин" : "Berlin"
            try model.createCollection(name)
            let identity = try XCTUnwrap(model.collectionIdentity(name))
            let id = add("🚆  " + term + " · 08:45", to: model, kind: .text)
            XCTAssertTrue(model.change(.collection(identity), clip: id))
            add(term + " · 11:15", to: model, kind: .text)
            model.query = term
            XCTAssertEqual(model.clips.count, 2)
            model.searchCurrentSection(true)
            XCTAssertEqual(model.clips.map(\.id), [id])
            if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
                model.sidebarCollapsed = false
                let panel = ClipboardView(model: model, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {})
                try await render(panel, name: "section-search", width: 992, height: 360)
            }
            try model.renameCollection(name, to: "Trips")
            XCTAssertEqual(model.sectionSearch, .collection(identity))
            XCTAssertEqual(model.clips.map(\.id), [id])
            try model.deleteCollection("Trips")
            XCTAssertNil(model.sectionSearch)
            XCTAssertEqual(model.section, "История")
            XCTAssertTrue(model.query.isEmpty)
            XCTAssertNil(model.previousSearch)
        }
    }

    @MainActor func testSmartCollectionViews() async throws {
        try await fixture { model, _, _ in
            model.sidebarCollapsed = false
            model.setSidebarWidth(210)
            let first = add("https://developer.apple.com", to: model)
            try model.renameCard(first, to: "Apple Developer")
            try model.setPinned(first, true)
            add("https://swift.org/documentation", to: model)
            add("https://developer.apple.com/swiftui", to: model)
            await model.waitForPendingEdits()
            var filter = ClipFilter()
            filter.type = .links
            filter.period = .week
            filter.source = "Browser B"
            let rule = SmartCollection(name: L10n.language == .ru ? "Ссылки за неделю" : "Links this week", query: "", filter: filter)
            try model.saveRule(rule)
            try model.createCollection(L10n.language == .ru ? "Проекты" : "Projects", select: false)
            let panel = ClipboardView(model: model, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {})
            try await render(panel, name: "smart", width: 1120, height: 384)
            try await render(SmartCollectionEditor(model: model, draft: rule), name: "editor", width: 424, height: 352)
            let preview = try await SmartMatchPreview(rule, model: model).scan(
                model.replica.clips, recognized: [:], unindexed: [])
            try await render(SmartMatchExamples(examples: preview.examples(in: model.replica.clips)),
                             name: "smart-examples", width: 316, height: 164)
            var advanced = rule
            advanced.conditions.domains = "example.org"
            advanced.conditions.excludedDomains = "ads.example.org"
            advanced.conditions.sources = ["Browser A", "Browser B"]
            try await render(SmartCollectionEditor(model: model, draft: advanced), name: "editor-expanded", width: 424, height: 488)
            try await render(StorageManagementView(model: model), name: "space", width: 640, height: 500)
            try await render(QuickSearchView(model: model, index: model.textIndex, selection: QuickSelection(), paste: { _ in }),
                             name: "quick", width: 620, height: 372)
        }
    }

    @MainActor private func render<V: View>(_ view: V, name: String, width: CGFloat, height: CGFloat) async throws {
        let host = NSHostingView(rootView: view.environment(\.locale, L10n.locale).background(Color(nsColor: .windowBackgroundColor)))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(nanoseconds: 300_000_000)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, width, accuracy: 1)
        XCTAssertLessThanOrEqual(host.fittingSize.width, width + 1)
        window.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/qa/sidebar")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent(L10n.language.rawValue + "-" + name + ".png"))
    }
}
