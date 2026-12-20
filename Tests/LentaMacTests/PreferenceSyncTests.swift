import AppKit
import XCTest
import LentaCore
@testable import Lenta

@MainActor private final class PreferenceCloud: SettingsSyncTransport, AutomaticSyncProvider {
    let account = AccountCloud()
    let displayName = "Test account"
    func list() async throws -> [RemoteObject] { try await account.list() }
    func download(_ object: RemoteObject) async throws -> Data { try await account.download(object) }
    func upload(name: String, ciphertext: Data) async throws { try await account.upload(name: name, ciphertext: ciphertext) }
    func listKeys() async throws -> [RemoteObject] { try await account.listKeys() }
    func downloadKey(_ object: RemoteObject) async throws -> Data { try await account.downloadKey(object) }
    func uploadKey(name: String, bytes: Data) async throws { try await account.uploadKey(name: name, bytes: bytes) }
    func synchronizeDevices(_ current: SyncDevice) async throws -> [SyncDevice] { try await account.synchronizeDevices(current) }
    func synchronizeCollections(_ local: CollectionCatalog, device: String, cipher: any EnvelopeCipher) async throws -> CollectionCatalog {
        try await account.synchronizeCollections(local, device: device, cipher: cipher)
    }

    var files: [(name: String, bytes: Data)] = []
    var failWrite = false
    var duringRead: (() -> Void)?

    func settingsSyncObjects() async throws -> [StorageObject] {
        files.indices.map { StorageObject(id: String($0), name: files[$0].name, version: "1") }
    }

    func readSettingsSync(_ object: StorageObject) async throws -> Data {
        guard let index = Int(object.id), files.indices.contains(index) else { throw HistoryError.invalidOperation }
        let bytes = files[index].bytes
        duringRead?()
        return bytes
    }

    func writeSettingsSync(name: String, ciphertext: Data, isEnabled: @escaping @MainActor () -> Bool) async throws {
        guard isEnabled() else { throw CancellationError() }
        try SettingsSyncKey.validateTransport(ciphertext)
        if failWrite { throw URLError(.notConnectedToInternet) }
        files.append((name, ciphertext))
    }
}

final class PreferenceSyncTests: XCTestCase {
    @MainActor private struct Pair {
        let left: AppModel
        let right: AppModel
        let reopenRight: @MainActor () -> AppModel
        let cloud = PreferenceCloud()
        let cipher: Vault

        func sync(_ model: AppModel) async throws {
            try await model.synchronizePreferences(with: cloud, cipher: cipher)
        }
    }

    @MainActor private func withPair(_ body: @MainActor (Pair) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let suites = ["left", "right"].map { "PreferenceSyncTests.\(root.lastPathComponent).\($0)" }
        let leftDefaults = try XCTUnwrap(UserDefaults(suiteName: suites[0]))
        let rightDefaults = try XCTUnwrap(UserDefaults(suiteName: suites[1]))

        // The switch and local theme use per-Mac suites. Other settings still
        // persist through standard defaults in the app, shared by this process.
        let defaults = UserDefaults.standard
        let keys = ["panelPercent", "sidebar.width", "sidebar.collapsed", "cornerDelay",
                    "excludedApps", "keyboard.shortcuts", "keyboard.controlCommandV.defaultMigrated",
                    "mouse.enabled", "mouse.reverse", "mouse.smooth", "mouse.response",
                    "mouse.speed", "mouse.minimumStep", "mouse.excluded", "mouse.tuningVersion",
                    L10n.preferenceKey, "hotCorner", "cornerOption", "collections.byName", "updates.automatic"]
        let previous = keys.map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in previous { defaults.set(value, forKey: key) }
            for suite in suites { defaults.removePersistentDomain(forName: suite) }
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        for key in keys { defaults.removeObject(forKey: key) }
        @MainActor func mac(_ id: String, _ suite: UserDefaults) -> AppModel {
            let model = AppModel(testDirectory: root.appendingPathComponent(id), pasteboard: board,
                                 deviceID: id, settingsDefaults: suite)
            model.auth.connected = true
            return model
        }
        let pair = Pair(left: mac("left", leftDefaults), right: mac("right", rightDefaults),
                        reopenRight: { mac("right", rightDefaults) }, cipher: try Vault(rawKey: Vault.randomKey()))
        XCTAssertTrue(pair.left.sharesSettings)
        XCTAssertTrue(pair.right.sharesSettings)
        try await body(pair)
    }

    @MainActor func testRealKeyExchangeSharesPreferencesAndHonorsIndependentTheme() async throws {
        try await withPair { pair in
            let left = pair.left, right = pair.right
            left.provider = pair.cloud
            right.provider = pair.cloud
            left.theme = .goldenGate
            left.panelPercent = 43
            right.panelPercent = 25
            await left.synchronize()
            await right.synchronize()
            // The first Mac must wrap its key for the new arrival before it can read.
            XCTAssertEqual(pair.cloud.files.count, 1)
            await left.synchronize()
            await right.synchronize()
            XCTAssertNil(right.settingsSyncError)
            XCTAssertFalse(right.syncFailed)
            XCTAssertEqual(right.panelPercent, 43)
            XCTAssertEqual(right.theme, .goldenGate)
            right.setSharesSettings(false)
            right.theme = .eleven
            right.panelPercent = 28
            left.theme = .cinnamonBun
            await left.synchronize()
            await right.synchronize()
            await left.synchronize()
            XCTAssertEqual(right.theme, .eleven)
            XCTAssertEqual(left.theme, .cinnamonBun)
            XCTAssertEqual(left.panelPercent, 43)
            right.setSharesSettings(true)
            await right.synchronize()
            XCTAssertEqual(right.theme, .cinnamonBun)
            XCTAssertEqual(right.panelPercent, 43)
            XCTAssertEqual(pair.cloud.files.count, 2)
        }
    }

    @MainActor func testFirstPublicationPullAndBidirectionalEdits() async throws {
        try await withPair { pair in
            let left = pair.left, right = pair.right
            left.panelPercent = 42
            left.theme = .goldenGate
            right.panelPercent = 25
            try await pair.sync(left)
            XCTAssertEqual(pair.cloud.files.count, 1)
            let first = try XCTUnwrap(pair.cloud.files.first)
            XCTAssertNotNil(SettingsSyncKey(name: first.name))
            XCTAssertNil(first.bytes.range(of: Data("panelPercent".utf8)))
            try await pair.sync(right)
            XCTAssertEqual(SharedPreferences(model: right), SharedPreferences(model: left))
            XCTAssertEqual(pair.cloud.files.count, 1)

            right.theme = .eleven
            right.setSidebarWidth(310)
            try await pair.sync(right)
            try await pair.sync(left)
            XCTAssertEqual(left.theme, .eleven)
            XCTAssertEqual(left.sidebarWidth, 310)
            XCTAssertEqual(pair.cloud.files.count, 2)

            let reopened = pair.reopenRight()
            XCTAssertTrue(reopened.sharesSettings)
            XCTAssertEqual(reopened.theme, .eleven)
            reopened.cornerDelay = 800
            try await pair.sync(reopened)
            try await pair.sync(left)
            XCTAssertEqual(left.cornerDelay, 800)
            XCTAssertEqual(pair.cloud.files.count, 3)
        }
    }

    @MainActor func testOptOutSurvivesRestartAndRejoiningPullsBeforePublishing() async throws {
        try await withPair { pair in
            let left = pair.left, right = pair.right
            left.panelPercent = 40
            left.theme = .goldenGate
            try await pair.sync(left)
            try await pair.sync(right)
            right.setSharesSettings(false)
            right.theme = .cinnamonBun
            right.panelPercent = 26
            XCTAssertFalse(right.sharesSettings)
            XCTAssertTrue(left.sharesSettings)
            XCTAssertEqual(right.collectionCatalog.theme, .goldenGate)

            let reopened = pair.reopenRight()
            XCTAssertFalse(reopened.sharesSettings)
            XCTAssertEqual(reopened.theme, .cinnamonBun)
            XCTAssertEqual(reopened.panelPercent, 26)
            left.theme = .eleven
            left.panelPercent = 44
            try await pair.sync(left)
            do { try await pair.sync(reopened) } catch is CancellationError {}
            XCTAssertEqual(reopened.theme, .cinnamonBun)
            XCTAssertEqual(reopened.panelPercent, 26)
            XCTAssertEqual(pair.cloud.files.count, 2)

            reopened.setSharesSettings(true)
            XCTAssertTrue(reopened.sharesSettings)
            try await pair.sync(reopened)
            XCTAssertEqual(reopened.theme, .eleven)
            XCTAssertEqual(reopened.panelPercent, 44)
            try await pair.sync(left)
            XCTAssertEqual(left.theme, .eleven)
            XCTAssertEqual(left.panelPercent, 44)
            XCTAssertEqual(pair.cloud.files.count, 2)
        }
    }

    @MainActor func testIndependentOfflineEditsMergeAndConverge() async throws {
        try await withPair { pair in
            let left = pair.left, right = pair.right
            left.panelPercent = 30
            left.setSidebarWidth(210)
            try await pair.sync(left)
            try await pair.sync(right)
            left.panelPercent = 48
            right.setSidebarWidth(312)
            try await pair.sync(left)
            try await pair.sync(right)
            try await pair.sync(left)
            try await pair.sync(right)
            for mac in [left, right] {
                XCTAssertEqual(mac.panelPercent, 48)
                XCTAssertEqual(mac.sidebarWidth, 312)
            }
            XCTAssertEqual(pair.cloud.files.count, 3)
        }
    }

    @MainActor func testOptOutDuringReadDiscardsInFlightSnapshot() async throws {
        try await withPair { pair in
            let left = pair.left, right = pair.right
            left.panelPercent = 45
            left.theme = .goldenGate
            right.panelPercent = 31
            try await pair.sync(left)
            let before = SharedPreferences(model: right)
            pair.cloud.duringRead = { right.setSharesSettings(false) }
            do { try await pair.sync(right) } catch is CancellationError {}
            XCTAssertFalse(right.sharesSettings)
            XCTAssertEqual(SharedPreferences(model: right), before)
            XCTAssertEqual(pair.cloud.files.count, 1)
        }
    }

    @MainActor func testCorruptedAndRenamedSnapshotsFailWithoutReplacingLocalSettings() async throws {
        try await withPair { pair in
            let left = pair.left, right = pair.right
            left.panelPercent = 47
            right.panelPercent = 28
            try await pair.sync(left)
            let original = try XCTUnwrap(pair.cloud.files.first)
            let key = try XCTUnwrap(SettingsSyncKey(name: original.name))
            let renamed = SettingsSyncKey(device: key.device, revision: key.revision + 1)
            var damaged = original.bytes
            damaged[damaged.count - 1] ^= 1
            let before = SharedPreferences(model: right)
            for (name, bytes) in [(original.name, damaged), (renamed.name, original.bytes)] {
                pair.cloud.files = [(name, bytes)]
                do {
                    try await pair.sync(right)
                    XCTFail("Accepted invalid settings snapshot")
                } catch {
                    XCTAssertFalse(error is CancellationError)
                }
                XCTAssertEqual(SharedPreferences(model: right), before)
                XCTAssertEqual(pair.cloud.files.count, 1)
            }
            pair.cloud.files = [original]
            try await pair.sync(right)
            XCTAssertEqual(right.panelPercent, 47)
            XCTAssertEqual(pair.cloud.files.count, 1)
        }
    }
    @MainActor func testConcurrentRevisionAndIdenticalDuplicateConverge() async throws {
        try await withPair { pair in
            let left = pair.left, right = pair.right
            left.panelPercent = 30
            left.setSidebarWidth(210)
            try await pair.sync(left)
            try await pair.sync(right)
            left.panelPercent = 48
            right.setSidebarWidth(312)
            try await pair.sync(left)
            // Simulate two lists taken before either upload was visible.
            let concurrent = pair.cloud.files.removeLast()
            try await pair.sync(right)
            pair.cloud.files.append(concurrent)
            pair.cloud.files.append(concurrent)
            try await pair.sync(left)
            try await pair.sync(right)
            XCTAssertEqual(SharedPreferences(model: left), SharedPreferences(model: right))
            XCTAssertEqual(left.panelPercent, 48)
            XCTAssertEqual(left.sidebarWidth, 312)
            XCTAssertEqual(pair.cloud.files.count, 4)
        }
    }

    @MainActor func testFailedPublishDoesNotTurnDownloadedValuesIntoLocalEdits() async throws {
        try await withPair { pair in
            let left = pair.left, right = pair.right
            left.panelPercent = 30
            try await pair.sync(left)
            try await pair.sync(right)
            left.panelPercent = 40
            right.setSidebarWidth(312)
            try await pair.sync(left)
            pair.cloud.failWrite = true
            do { try await pair.sync(right); XCTFail("Expected upload failure") }
            catch let failure as URLError { XCTAssertEqual(failure.code, .notConnectedToInternet) }
            pair.cloud.failWrite = false
            left.panelPercent = 45
            try await pair.sync(left)
            try await pair.sync(right)
            try await pair.sync(left)
            XCTAssertEqual(right.panelPercent, 45)
            XCTAssertEqual(left.sidebarWidth, 312)
        }
    }

    @MainActor func testLegacyExclusionsMigrateOnJoinWithoutDeletingExplicitPeerChoice() async throws {
        try await withPair { pair in
            let preset = "com.agilebits.onepassword7\ncom.1password.1password\ncom.apple.Passwords\ncom.bitwarden.desktop"
            let store = MemorySecretStore()
            let scope = "test"
            @MainActor func exchange() async throws {
                try await PreferenceSync.exchange(model: pair.left, store: store, scope: scope,
                                                  transport: pair.cloud, cipher: pair.cipher, active: { true })
            }

            // Fixture from a previous version. The first Mac has only its
            // checkpoint, while the second joins without one.
            var old = SharedPreferences(model: pair.left)
            old.excludedApps = preset
            old.explicitExclusions = nil
            let value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old))
            let device = CloudVault.identity(Data(pair.left.deviceID.utf8))
            let name = SettingsSyncKey(device: device, revision: 1).name
            let header = SettingsSyncKey.marker + Data(name.utf8) + Data([0])
            let payload = try JSONSerialization.data(withJSONObject: ["value": value])
            let bytes = SettingsSyncKey.marker + (try pair.cipher.seal(header + payload))
            pair.cloud.files.append((name, bytes))
            let checkpoint: [String: Any] = ["scope": scope, "revision": 1, "authors": [device], "value": value]
            try store.set(JSONSerialization.data(withJSONObject: checkpoint), account: PreferenceSync.checkpoint)
            try await pair.sync(pair.right)
            XCTAssertTrue(pair.right.excludedApps.isEmpty)
            XCTAssertEqual(pair.cloud.files.count, 2)

            pair.right.excludedApps = "com.apple.Passwords"
            try await pair.sync(pair.right)
            try await exchange()
            XCTAssertEqual(pair.left.excludedApps, pair.right.excludedApps)
            XCTAssertEqual(pair.cloud.files.count, 3)

            let readded = preset.components(separatedBy: "\n").sorted().joined(separator: "\n")
            pair.right.excludedApps = readded
            try await pair.sync(pair.right)
            try await exchange()
            XCTAssertEqual(pair.left.excludedApps, readded)

            // An old reader of a new publication would omit only the unknown
            // marker on re-encode. A change to another field is still a collision.
            let accepted = try XCTUnwrap(store.get(PreferenceSync.checkpoint))
            var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: accepted) as? [String: Any])
            var profile = try XCTUnwrap(saved["value"] as? [String: Any])
            profile.removeValue(forKey: "explicitExclusions")
            saved["value"] = profile
            try store.set(JSONSerialization.data(withJSONObject: saved), account: PreferenceSync.checkpoint)
            pair.left.excludedApps = "" // Migrated locally before seeing the remote marker.
            try await exchange()
            XCTAssertEqual(pair.left.excludedApps, readded)
            XCTAssertEqual(pair.cloud.files.count, 4)
            profile["excludedApps"] = "org.other"
            saved["value"] = profile
            try store.set(JSONSerialization.data(withJSONObject: saved), account: PreferenceSync.checkpoint)
            do {
                try await exchange()
                XCTFail("Accepted different exclusions at the same revision")
            } catch HistoryError.identityCollision {}
        }
    }

    @MainActor func testConcurrentFirstPublicationsKeepBothExclusionLists() async throws {
        try await withPair { pair in
            let left = pair.left, right = pair.right
            left.excludedApps = "org.first"
            right.excludedApps = "org.second"
            try await pair.sync(left)
            let concurrent = pair.cloud.files.removeLast()
            try await pair.sync(right)
            pair.cloud.files.append(concurrent)
            try await pair.sync(left)
            try await pair.sync(right)
            XCTAssertEqual(left.excludedApps, "org.first\norg.second")
            XCTAssertEqual(right.excludedApps, left.excludedApps)
            XCTAssertEqual(pair.cloud.files.count, 2)

            right.excludedApps = "org.second"
            try await pair.sync(right)
            try await pair.sync(left)
            XCTAssertEqual(left.excludedApps, "org.second", "Explicit removal after merging must still sync")
            XCTAssertEqual(pair.cloud.files.count, 3)
        }
    }

    @MainActor func testNextRevisionCannotRemoveAnExclusionItsAuthorNeverSaw() async throws {
        try await withPair { pair in
            let left = pair.left, right = pair.right
            left.panelPercent = 30
            try await pair.sync(left)
            try await pair.sync(right)
            left.excludedApps = "org.private"
            try await pair.sync(left)
            let concurrent = pair.cloud.files.removeLast()
            right.panelPercent = 40
            try await pair.sync(right)
            right.panelPercent = 42
            try await pair.sync(right)
            right.panelPercent = 45
            try await pair.sync(right)
            pair.cloud.files.append(concurrent)
            try await pair.sync(left)
            try await pair.sync(right)
            XCTAssertEqual(left.panelPercent, 45)
            XCTAssertEqual(left.excludedApps, "org.private")
            XCTAssertEqual(right.excludedApps, left.excludedApps)

            right.excludedApps = ""
            try await pair.sync(right)
            right.panelPercent = 41
            try await pair.sync(right)
            try await pair.sync(left)
            XCTAssertEqual(left.excludedApps, "", "An observed removal must survive a later unrelated edit")
        }
    }

    @MainActor func testExclusionsPreservePrivateAppsOnJoinAndConcurrentEdits() async throws {
        try await withPair { pair in
            let left = pair.left, right = pair.right
            left.excludedApps = "org.first"
            right.excludedApps = "org.second"
            try await pair.sync(left)
            try await pair.sync(right)
            try await pair.sync(left)
            XCTAssertEqual(left.excludedApps, "org.first\norg.second")
            left.excludedApps += "\norg.third"
            right.excludedApps += "\norg.fourth"
            try await pair.sync(left)
            try await pair.sync(right)
            try await pair.sync(left)
            XCTAssertEqual(left.excludedApps, "org.first\norg.fourth\norg.second\norg.third")
            XCTAssertEqual(left.excludedApps, right.excludedApps)
        }
    }
}
