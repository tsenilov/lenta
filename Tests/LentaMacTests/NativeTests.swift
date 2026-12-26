import XCTest
import AppKit
import SwiftUI
import CryptoKit
import Sparkle
import LentaCore
@testable import Lenta

final class NativeTests: XCTestCase {
    @MainActor func testOfflineCaptureReloadAndLegacyArchiveUntouched() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pb = NSPasteboard.withUniqueName()
        let oldRecording = UserDefaults.standard.object(forKey: "recordingEnabled")
        defer {
            try? FileManager.default.removeItem(at: directory); pb.releaseGlobally()
            UserDefaults.standard.set(oldRecording, forKey: "recordingEnabled")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacyURL = directory.appendingPathComponent("vault.bin"), legacy = Data("inaccessible legacy archive".utf8)
        try legacy.write(to: legacyURL)
        UserDefaults.standard.set(false, forKey: "recordingEnabled")
        let model = AppModel(testDirectory: directory, pasteboard: pb)
        XCTAssertNil(model.fatalError); XCTAssertFalse(model.temporaryStorage)
        XCTAssertTrue(model.paused); XCTAssertFalse(model.auth.connected)
        model.toggleRecording(); XCTAssertFalse(model.paused)
        pb.clearContents(); pb.setString("Offline capture without Apple services", forType: .string)
        model.capture(sourceApplication: nil)
        XCTAssertEqual(model.clips.first?.content?.value.text, "Offline capture without Apple services")
        let reloaded = AppModel(testDirectory: directory, pasteboard: pb)
        XCTAssertNil(reloaded.fatalError); XCTAssertEqual(reloaded.clips.count, 1)
        XCTAssertEqual(reloaded.clips.first?.content?.value.text, "Offline capture without Apple services")
        XCTAssertEqual(try Data(contentsOf: legacyURL), legacy)
    }
    @MainActor func testLocalSecretsEncryptedAndCloudSetupKeepsCredentials() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = AppModel(testDirectory: directory)
        let root = directory.appendingPathComponent("Local")
        let store = try LocalSecretStore(directory: root)
        let credential = Data("test-google-refresh-token".utf8)
        try store.set(credential, account: "google-tokens")
        XCTAssertNotEqual(try Data(contentsOf: root.appendingPathComponent("google-tokens.secret")), credential)
        let reopened = try LocalSecretStore(directory: root)
        XCTAssertEqual(try reopened.get("google-tokens"), credential)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("master.key").path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertThrowsError(try store.get("../outside"))
        try store.remove("google-tokens"); XCTAssertNil(try store.get("google-tokens"))
    }
    @MainActor func testStorageRecoveryKeepsSavedAndTemporaryCollectionsAfterAnotherEdit() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? manager.removeItem(at: root) }
        let original = AppModel(testDirectory: root, pasteboard: board, deviceID: "catalog-test")
        try original.createCollection("Saved", select: false)
        try original.renameCollection("Saved", to: "Before interruption")
        let local = root.appendingPathComponent("Local")
        let saved = root.appendingPathComponent("unavailable")
        try manager.moveItem(at: local, to: saved)
        try Data().write(to: local)

        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "catalog-test")
        XCTAssertTrue(model.temporaryStorage)
        try model.createCollection("During interruption", select: false)
        try manager.removeItem(at: local)
        try manager.moveItem(at: saved, to: local)
        XCTAssertTrue(model.loadStorage(interactive: true))
        XCTAssertEqual(Set(model.collections), ["Before interruption", "During interruption"])
        XCTAssertEqual(model.collectionIdentity("Before interruption"), "Saved")
        let recovered = AppModel(testDirectory: root, pasteboard: board, deviceID: "catalog-test")
        XCTAssertEqual(Set(recovered.collections), ["Before interruption", "During interruption"])
        try model.createCollection("After recovery", select: false)
        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "catalog-test")
        XCTAssertEqual(Set(reopened.collections), ["Before interruption", "During interruption", "After recovery"])
        XCTAssertEqual(reopened.collectionIdentity("Before interruption"), "Saved")
    }

    @MainActor func testStorageRecoveryKeepsBothCatalogsOnInvalidDataOrConflictingRename() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? manager.removeItem(at: root) }
        let original = AppModel(testDirectory: root, pasteboard: board, deviceID: "catalog-test")
        try original.createCollection("Common", select: false)
        try original.renameCollection("Common", to: "Saved name")
        let local = root.appendingPathComponent("Local")
        let unavailable = root.appendingPathComponent("unavailable")
        try manager.moveItem(at: local, to: unavailable)
        try Data().write(to: local)
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "catalog-test")
        XCTAssertTrue(model.temporaryStorage)
        try model.createCollection("Common", select: false)
        try model.renameCollection("Common", to: "Temporary name")
        let clipID = UUID()
        let content = ClipContent(kind: .text, text: "Recorded while storage was unavailable",
                                  source: "Fixture", deviceName: "Mac", fingerprint: "temporary-clip")
        XCTAssertTrue(model.change(.insert(content), clip: clipID))
        try manager.removeItem(at: local)
        try manager.moveItem(at: unavailable, to: local)

        let store = try LocalSecretStore(directory: local)
        let savedCatalog = try XCTUnwrap(store.get("collections"))
        let invalid = Data("invalid fixture".utf8)
        try store.set(invalid, account: "collections")
        XCTAssertFalse(model.loadStorage(interactive: true))
        XCTAssertTrue(model.temporaryStorage)
        XCTAssertEqual(try store.get("collections"), invalid)
        try store.set(savedCatalog, account: "collections")
        XCTAssertFalse(model.loadStorage(interactive: true))
        XCTAssertTrue(model.temporaryStorage)
        XCTAssertEqual(model.collections, ["Temporary name"])
        XCTAssertEqual(try store.get("collections"), savedCatalog)
        // A quit before resolving the name must not discard already captured clips.
        let restarted = AppModel(testDirectory: root, pasteboard: board, deviceID: "catalog-test")
        XCTAssertEqual(restarted.replica.clips[clipID]?.content?.value.text, content.text)
        XCTAssertEqual(restarted.collectionIdentity("Saved name"), "Common")

        try model.renameCollection("Temporary name", to: "Resolved name")
        XCTAssertTrue(model.loadStorage(interactive: true))
        let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "catalog-test")
        XCTAssertEqual(reopened.collectionIdentity("Resolved name"), "Common")
        XCTAssertEqual(reopened.clips.map(\.id), [clipID])
    }

    @MainActor func testMissingMasterKeyDoesNotReplaceArchiveAndStillRecordsInMemory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pb = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: directory); pb.releaseGlobally() }
        _ = AppModel(testDirectory: directory, pasteboard: pb)
        let master = directory.appendingPathComponent("Local/master.key"), originalKey = try Data(contentsOf: master)
        try FileManager.default.removeItem(at: master)
        let model = AppModel(testDirectory: directory, pasteboard: pb)
        XCTAssertNil(model.fatalError); XCTAssertTrue(model.temporaryStorage)
        if model.paused { model.toggleRecording() }
        pb.clearContents(); pb.setString("Temporary but usable", forType: .string); model.capture(sourceApplication: nil)
        XCTAssertEqual(model.clips.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: master.path))
        try originalKey.write(to: master)
        XCTAssertTrue(model.loadStorage(interactive: false)); XCTAssertFalse(model.temporaryStorage)
        XCTAssertEqual(AppModel(testDirectory: directory).clips.first?.content?.value.text, "Temporary but usable")
    }
    @MainActor func testFavoriteAndCollectionDropsPersistAndRejectUnknownIDs() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pb = NSPasteboard.withUniqueName(); defer { pb.releaseGlobally() }
        let model = AppModel(testDirectory: directory, pasteboard: pb)
        XCTAssertNil(model.fatalError)
        let id = UUID()
        model.change(.insert(ClipContent(kind: .text, text: "Dragged text", source: "Test", deviceName: "CI", fingerprint: "drop")), clip: id)
        XCTAssertTrue(model.acceptDrop([id], into: "Избранное")); XCTAssertEqual(model.favoriteCount, 1)
        let operations = model.replica.operations.count
        XCTAssertTrue(model.acceptDrop([id, id], into: "Избранное")); XCTAssertEqual(model.replica.operations.count, operations)
        XCTAssertTrue(model.acceptDrop([id], into: "Работа")); XCTAssertEqual(model.collections, ["Работа"])
        XCTAssertTrue(model.acceptDrop([id], into: "История")); XCTAssertEqual(model.collections, ["Работа"])
        XCTAssertFalse(model.acceptDrop([UUID()], into: "Избранное"))
        model.change(.delete, clip: id); XCTAssertFalse(model.acceptDrop([id], into: "Избранное"))
    }
    @MainActor func testRichAndPlainCopyUseCorrectPasteboardRepresentations() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pb = NSPasteboard.withUniqueName(); defer { pb.releaseGlobally() }
        let model = AppModel(testDirectory: directory, pasteboard: pb)
        let id = UUID(), html = Data("<b>Hello</b>".utf8)
        model.change(.insert(ClipContent(kind: .text, text: "Hello", source: "Test", deviceName: "CI", fingerprint: "copy",
            representations: [NSPasteboard.PasteboardType.string.rawValue: Data("Hello".utf8), NSPasteboard.PasteboardType.html.rawValue: html])), clip: id)
        let clip = try XCTUnwrap(model.replica.clips[id])
        XCTAssertTrue(model.copy(clip)); XCTAssertEqual(pb.data(forType: .html), html)
        XCTAssertTrue(model.copy(clip, plain: true)); XCTAssertEqual(pb.string(forType: .string), "Hello"); XCTAssertNil(pb.data(forType: .html))
    }
    @MainActor func testBundledGoogleConfigurationIsReadyWithoutKeychainOrUserImport() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("{\"installed\":{\"client_id\":\"test.apps.googleusercontent.com\"}}".utf8).write(to: url)
        let auth = GoogleOAuth(loadSavedCredentials: false, bundledClientURL: url)
        XCTAssertTrue(auth.configured); XCTAssertFalse(auth.connected)
    }
    @MainActor func testDisabledChannelSkipsNetwork() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateHTTPStub.self]
        UpdateHTTPStub.configure(statuses: [401])
        let service = AppUpdateService(session: URLSession(configuration: config), channelEnabled: false)
        service.start()
        await service.refreshIfNeeded()
        await service.check()
        await service.check(userInitiated: false)
        XCTAssertNil(service.lastCheckAttempt)
        XCTAssertTrue(UpdateHTTPStub.requests().isEmpty)
    }

    private func signedFeed(_ content: String, key: Curve25519.Signing.PrivateKey) throws -> String {
        let bytes = Data(content.utf8)
        let signature = try key.signature(for: bytes).base64EncodedString()
        return content + "<!-- sparkle-signatures:\nedSignature: \(signature)\nlength: \(bytes.count)\n-->\n"
    }

    @MainActor func testSparkleFeedRequiresAuthenticBytesBeforeParsingOrDisplayingNotes() throws {
        let key = Curve25519.Signing.PrivateKey()
        let content = "<rss><channel><item><description>Новая версия</description></item></channel></rss>"
        let signed = try signedFeed(content, key: key)
        let publicKey = key.publicKey.rawRepresentation
        XCTAssertEqual(try AppUpdateService.authenticatedFeed(Data(signed.utf8), publicKey: publicKey), Data(content.utf8))
        for bad in [content, signed.replacingOccurrences(of: "Новая", with: "Чужая"),
                    signed.replacingOccurrences(of: "length:", with: "length: 0"),
                    signed + " ", String(signed.dropLast()), signed + signed] {
            XCTAssertThrowsError(try AppUpdateService.authenticatedFeed(Data(bad.utf8), publicKey: publicKey))
        }
        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        XCTAssertThrowsError(try AppUpdateService.authenticatedFeed(Data(signed.utf8), publicKey: other))
    }

    @MainActor func testPublicUpdateAndProbeResolveOnlyAnonymousReleaseAssets() async throws {
        let archive = LentaUpdateChannel.assetURL(8)
        let signature = Data(repeating: 1, count: 64).base64EncodedString()
        let key = Curve25519.Signing.PrivateKey()
        let feed = try signedFeed("""
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><sparkle:bundleIdentifier>org.lenta.clipboard</sparkle:bundleIdentifier><item>
        <sparkle:version>50</sparkle:version>
        <sparkle:shortVersionString>0.5.30</sparkle:shortVersionString>
        <enclosure url="\(archive)" length="1000" sparkle:edSignature="\(signature)"/>
        </item></channel></rss>
        """, key: key)
        let metadata = """
        {"tag_name":"v0.5.30","draft":false,"prerelease":false,
         "assets":[{"id":7,"name":"appcast.xml","size":\(feed.utf8.count)},{"id":8,"name":"Lenta-0.5.30-macOS.zip","size":1000}]}
        """
        for (installed, probe) in [("0.5.29", false), ("0.5.30", true)] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [UpdateHTTPStub.self]
            config.httpAdditionalHeaders = ["Authorization": "synthetic", "Cookie": "synthetic"]
            let service = AppUpdateService(session: URLSession(configuration: config), installedVersion: installed,
                                           installedBuild: probe ? 50 : 49, feedPublicKey: key.publicKey.rawRepresentation)
            UpdateHTTPStub.configure(responses: [(200, [:], metadata), (200, [:], feed)])
            let release = try await service.resolveRelease(probe: probe)
            XCTAssertEqual(release?.archive, archive)
            XCTAssertEqual(release?.xml, Data(feed.utf8))
            let requests = UpdateHTTPStub.requests()
            XCTAssertEqual(requests.map(\.url), [LentaUpdateChannel.latest, LentaUpdateChannel.assetURL(7)])
            XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Accept") },
                           ["application/vnd.github+json", "application/octet-stream"])
            for request in requests {
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2022-11-28")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            }
        }
        for (installed, build, probe) in [("0.5.29", 50, false), ("0.5.29", 51, false),
                                          ("0.5.30", 49, true), ("0.5.31", 49, true)] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [UpdateHTTPStub.self]
            let service = AppUpdateService(session: URLSession(configuration: config), installedVersion: installed,
                                           installedBuild: build, feedPublicKey: key.publicKey.rawRepresentation)
            UpdateHTTPStub.configure(responses: [(200, [:], metadata), (200, [:], feed)])
            do {
                _ = try await service.resolveRelease(probe: probe)
                XCTFail("Accepted an inconsistent version/build pair")
            } catch UpdateReleaseError.incomplete {}
        }
    }

    @MainActor func testPublicUpdatePreferencesOfferRetryAfterError() async {
        let service = updateService(release: "2.1.0", feedStatus: 403)
        await service.check()
        XCTAssertEqual(service.stage, "error")
        XCTAssertEqual(service.status, L10n.tr("GitHub не отдал список обновлений."))

        _ = NSApplication.shared
        let host = NSHostingView(rootView: UpdatePreferencesView(updater: service).environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        var nodes: [NSObject] = [host, window]
        var seen = Set<ObjectIdentifier>(), labels = Set<String>()
        func attribute(_ node: NSObject, _ name: String) -> AnyObject? {
            let selector = NSSelectorFromString(name)
            guard node.responds(to: selector) else { return nil }
            return node.perform(selector)?.takeUnretainedValue()
        }
        while let node = nodes.popLast(), seen.count < 300 {
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            for name in ["accessibilityTitle", "accessibilityLabel", "accessibilityValue"] {
                if let label = attribute(node, name) as? String { labels.insert(label) }
            }
            nodes += attribute(node, "accessibilityChildren") as? [NSObject] ?? []
            nodes += attribute(node, "accessibilityChildrenInNavigationOrder") as? [NSObject] ?? []
        }
        XCTAssertTrue(labels.contains(L10n.tr("Проверить обновления")), "Expected the updater's accessibility tree")
        XCTAssertFalse(labels.contains("GitHub token"))
    }

    @MainActor func testRejectedUpdateCheckAdvancesAttemptAndPreservesLastChecked() async throws {
        let service = updateService(release: "2.0.0", feedStatus: 200)
        XCTAssertNil(service.lastCheckAttempt)
        XCTAssertNil(service.lastChecked)
        await service.check()
        XCTAssertEqual(service.stage, "current")
        let firstAttempt = try XCTUnwrap(service.lastCheckAttempt)
        let lastChecked = try XCTUnwrap(service.lastChecked)
        XCTAssertLessThanOrEqual(firstAttempt, lastChecked)

        UpdateHTTPStub.configure(statuses: [404])
        await service.check(userInitiated: false)
        XCTAssertEqual(service.stage, "error")
        XCTAssertEqual(service.lastChecked, lastChecked)
        let failedAttempt = try XCTUnwrap(service.lastCheckAttempt)
        XCTAssertGreaterThan(failedAttempt, firstAttempt)
        XCTAssertGreaterThanOrEqual(failedAttempt, lastChecked)
    }

    @MainActor func testPublicChannelDoesNotRetryRejectedOrMissingRelease() async {
        for code in [401, 403, 404] {
            let service = updateService(release: "2.1.0", feedStatus: 200)
            UpdateHTTPStub.configure(statuses: [code])
            await service.check()
            let expected = code == 404 ? UpdateReleaseError.incomplete.localizedDescription :
                L10n.tr("Проверка обновлений не удалась (GitHub {0}).", arguments: [String(code)])
            XCTAssertEqual(service.stage, "error")
            XCTAssertEqual(service.status, expected)
            XCTAssertEqual(UpdateHTTPStub.requests().map(\.url), [LentaUpdateChannel.latest])
            XCTAssertNil(UpdateHTTPStub.requests().first?.value(forHTTPHeaderField: "Authorization"))
        }
    }

    @MainActor func testUpdateCheckReportsGitHubRateLimitsWithoutRetry() async {
        let cases: [(Int, [String: String], String)] = [
            (403, ["X-RateLimit-Remaining": "0"], "{}"), (403, ["x-ratelimit-remaining": " 0 "], "{}"),
            (403, ["Retry-After": "60"], "{}"), (429, [:], "{}"),
            (403, [:], #"{"message":"You have exceeded a SECONDARY RATE LIMIT."}"#)
        ]
        for response in cases {
            let service = updateService(release: "2.1.0", feedStatus: 200)
            UpdateHTTPStub.configure(responses: [response])
            await service.check()
            XCTAssertEqual(UpdateHTTPStub.requests().count, 1)
            XCTAssertEqual(service.stage, "error")
            XCTAssertEqual(service.status, L10n.tr("GitHub временно ограничил запросы. Проверьте обновления позже."))
        }
    }

    @MainActor func testUpdaterKeepsCurrentStatusOnlyForSparklesNoUpdateCallback() {
        let service = AppUpdateService(installedVersion: "2.0.0")
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: service, delegate: service)
        let code = Int(SUError.noUpdateError.rawValue)
        service.updaterDidNotFindUpdate(updater)
        let current = service.status
        service.updater(updater, didAbortWithError: NSError(domain: SUSparkleErrorDomain, code: code))
        XCTAssertEqual(service.stage, "current")
        XCTAssertEqual(service.status, current)
        service.updater(updater, didAbortWithError: NSError(domain: NSURLErrorDomain, code: code))
        XCTAssertEqual(service.stage, "error")
        service.updaterDidNotFindUpdate(updater)
        service.updater(updater, didAbortWithError: NSError(domain: SUSparkleErrorDomain, code: 3002))
        XCTAssertEqual(service.stage, "error")
    }

    @MainActor func testUpdaterFailedRecheckClearsDismissedOfferAndNotes() async {
        for feedStatus in [200, 503] {
            let service = updateService(release: "2.1.0", feedStatus: feedStatus)
            service.offeredVersion = "2.0.1"
            service.releaseNotes = "Previous version only"
            var dismissals = 0
            service.cancelUpdate = { dismissals += 1 }
            service.cancelCurrentUpdate()
            await service.check()
            XCTAssertEqual(UpdateHTTPStub.requests().count, 2)
            XCTAssertEqual(service.stage, "error")
            XCTAssertNil(service.offeredVersion)
            XCTAssertTrue(service.releaseNotes.isEmpty)
            XCTAssertEqual(dismissals, 1)
            XCTAssertNil(service.lastChecked)
        }
    }

    @MainActor func testUpdaterFreshCheckClearsOldOfferBeforeFirstResponseAndCoalescesRechecks() async {
        let service = updateService(release: "2.0.0", feedStatus: 200)
        let paused = expectation(description: "Metadata request is in flight")
        let resume = DispatchSemaphore(value: 0)
        UpdateHTTPStub.configure(responses: [(503, [:], "{}")]) { index in
            if index == 1 {
                paused.fulfill()
                XCTAssertEqual(resume.wait(timeout: .now() + 10), .success)
            }
        }
        service.offeredVersion = "2.0.1"
        service.releaseNotes = "Previous version only"
        service.progress = 0.5
        service.updateReply = { _ in XCTFail("Stale reply invoked") }
        service.cancelUpdate = { XCTFail("Stale cancellation invoked") }
        let check = Task { await service.check() }
        await fulfillment(of: [paused], timeout: 5)
        XCTAssertTrue(service.checking)
        XCTAssertNil(service.offeredVersion)
        XCTAssertTrue(service.releaseNotes.isEmpty)
        XCTAssertNil(service.progress)
        XCTAssertNil(service.updateReply)
        XCTAssertNil(service.cancelUpdate)
        let activeAttempt = service.lastCheckAttempt
        XCTAssertNotNil(activeAttempt)
        await service.check()
        XCTAssertEqual(service.lastCheckAttempt, activeAttempt)
        resume.signal()
        await check.value
        XCTAssertEqual(UpdateHTTPStub.requests().count, 1)
        XCTAssertEqual(service.stage, "error")
        XCTAssertFalse(service.checking)
    }

    @MainActor func testUpdaterSkipsOfflineFeedForEqualAndOlderReleases() async {
        for release in ["2.0.0", "1.9.0"] {
            let service = updateService(release: release, feedStatus: 503)
            service.offeredVersion = "old offer"
            service.progress = 0.5
            service.updateReply = { _ in XCTFail("A version check must not act on a prior offer") }
            await service.check()
            XCTAssertEqual(UpdateHTTPStub.requests().map(\.url), [LentaUpdateChannel.latest], release)
            XCTAssertEqual(service.stage, "current", release)
            XCTAssertNotNil(service.lastChecked, release)
            XCTAssertNil(service.offeredVersion, release)
            XCTAssertNil(service.progress, release)
            XCTAssertNil(service.updateReply, release)
            XCTAssertFalse(service.checking, release)
        }
    }
    @MainActor func testUpdaterStillValidatesFeedForNewerReleasesAndProbes() async {
        for (release, probe) in [("2.1.0", false), ("2.0.0", true)] {
            let service = updateService(release: release, feedStatus: 200)
            await service.check(userInitiated: false, probe: probe)
            XCTAssertEqual(UpdateHTTPStub.requests().map(\.url), [LentaUpdateChannel.latest, LentaUpdateChannel.assetURL(7)])
            XCTAssertEqual(service.stage, "error", "Malformed feed must fail validation")
            XCTAssertNil(service.lastChecked)
            XCTAssertFalse(service.checking)
        }
    }
    @MainActor func testUpdaterRejectsInvalidReleaseMetadataBeforeCheckingCurrentVersion() async {
        let service = updateService(release: "2.0.0", feedStatus: 503, includeArchive: false)
        await service.check()
        XCTAssertEqual(UpdateHTTPStub.requests().map(\.url), [LentaUpdateChannel.latest])
        XCTAssertEqual(service.stage, "error")
        XCTAssertNil(service.lastChecked)
        XCTAssertFalse(service.checking)
    }
    @MainActor private func updateService(release: String, feedStatus: Int, includeArchive: Bool = true) -> AppUpdateService {
        let archive = includeArchive ? ", {\"id\": 8, \"name\": \"Lenta-\(release)-macOS.zip\", \"size\": 1000}" : ""
        let metadata = """
        {"tag_name":"v\(release)","draft":false,"prerelease":false,
         "assets":[{"id":7,"name":"appcast.xml","size":100}\(archive)]}
        """
        UpdateHTTPStub.configure(responses: [(200, [:], metadata), (feedStatus, [:], "{}")])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateHTTPStub.self]
        return AppUpdateService(session: URLSession(configuration: config), installedVersion: "2.0.0")
    }
    @MainActor func testGoogleMissingConfigurationReportsActionableError() async {
        let auth = GoogleOAuth(loadSavedCredentials: false)
        XCTAssertFalse(auth.configured); XCTAssertFalse(auth.connected)
        do { try await auth.signIn(); XCTFail("Expected configuration error") }
        catch { XCTAssertEqual(error.localizedDescription, L10n.tr("Для входа через Google установите официальную версию Ленты.")) }
        XCTAssertFalse(auth.signingIn)
    }
    @MainActor func testBundledWebClientDoesNotEnableGoogleSignIn() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("{\"web\":{\"client_id\":\"invalid\"}}".utf8).write(to: url)
        let auth = GoogleOAuth(loadSavedCredentials: false, bundledClientURL: url)
        XCTAssertFalse(auth.configured); XCTAssertFalse(auth.signingIn)
    }
    @MainActor func testNativeWheelReversePreservesFractionalFieldsAndOtherFlags() throws {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 3, wheel2: -2, wheel3: 0))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 1.5)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: 12.25)
        event.flags = .maskShift
        let beforeFixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let beforePoint = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        MouseScrollController.reverseEvent(event)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), -3)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis2), 2)
        XCTAssertEqual(event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), -beforeFixed, accuracy: 0.001)
        XCTAssertEqual(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1), -beforePoint, accuracy: 0.001)
        XCTAssertEqual(event.flags, .maskShift)
    }
    func testRealAESRoundTripAndWrongKey() throws {
        let first = try Vault(rawKey: Vault.randomKey()), second = try Vault(rawKey: Vault.randomKey())
        let plain = Data("Lenta native encrypted journal".utf8), cipher = try first.seal(plain)
        XCTAssertEqual(try first.open(cipher), plain); XCTAssertThrowsError(try second.open(cipher))
    }
    @MainActor func testSettingsRenderAllTabsAtMinimumAndDefaultSizes() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(testDirectory: directory, pasteboard: .withUniqueName(), testVersion: try MediaBuild.load().version)
        let qa = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/qa")
        try FileManager.default.createDirectory(at: qa, withIntermediateDirectories: true)
        for (name, size) in [("minimum", NSSize(width: 600, height: 540)), ("default", NSSize(width: 660, height: 680)), ("dark", NSSize(width: 600, height: 540))] {
            for page in PreferencesView.Page.allCases {
                let view = NSHostingView(rootView: PreferencesView(model: model, auth: model.auth, page: page))
                view.sizingOptions = []; view.frame = NSRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = view; window.appearance = NSAppearance(named: name == "dark" ? .darkAqua : .aqua)
                window.orderFront(nil)
                try await Task.sleep(nanoseconds: 150_000_000)
                view.layoutSubtreeIfNeeded()
                XCTAssertEqual(view.bounds.size, size)
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                XCTAssertGreaterThan(png.count, 2000)
                try png.write(to: qa.appendingPathComponent("settings-\(page)-\(name).png"))
                window.orderOut(nil)
            }
        }
        // Rendering never starts capture, event taps or OAuth.
    }
}

private final class UpdateHTTPStub: URLProtocol {
    private static let lock = NSLock()
    private static var responses: [(Int, [String: String], String)] = []
    private static var captured: [URLRequest] = []
    private static var beforeResponse: ((Int) -> Void)?
    static func configure(statuses: [Int]) {
        configure(responses: statuses.map { ($0, [:], "{}") })
    }
    static func configure(responses: [(Int, [String: String], String)], beforeResponse: ((Int) -> Void)? = nil) {
        lock.lock(); defer { lock.unlock() }
        Self.responses = responses; captured = []; Self.beforeResponse = beforeResponse
    }
    static func requests() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return captured }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.captured.append(request)
        let hook = Self.beforeResponse, requestNumber = Self.captured.count
        let (status, headers, body) = Self.responses.isEmpty ? (500, [:], "{}") : Self.responses.removeFirst(); Self.lock.unlock()
        hook?(requestNumber)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
