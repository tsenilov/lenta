import AppKit
import Foundation
import LentaCore
import XCTest
@testable import Lenta

@MainActor private final class GoogleDisconnectStore: SecretStore {
    enum Operation: Equatable { case get(String), set(String), remove(String) }
    struct Failure: Error, Equatable { let operation: Operation }
    var records: [String: Data]
    var failures: [Operation] = []
    private(set) var operations: [Operation] = []

    init(_ records: [String: Data]) { self.records = records }

    func get(_ account: String) throws -> Data? {
        try record(.get(account))
        return records[account]
    }

    func set(_ data: Data, account: String) throws {
        try record(.set(account))
        records[account] = data
    }

    func remove(_ account: String) throws {
        try record(.remove(account))
        records.removeValue(forKey: account)
    }

    private func record(_ operation: Operation) throws {
        operations.append(operation)
        if let index = failures.firstIndex(of: operation) {
            failures.remove(at: index)
            throw Failure(operation: operation)
        }
    }
}

private final class GoogleDisconnectNoNetwork: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTFail("Sign-out and local authorization commit must not use the network")
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

final class GoogleDisconnectTests: XCTestCase {
    private let marker = "google-signed-out"
    private let account = "google-tokens"
    private let folder = "google-folder-tokens"
    private let binding = "google-account-binding"
    private let unrelated = "unrelated-setting"
    private let originalID = "test-account"

    @MainActor func testFreshSignInAndLegacyReconnectOpenGoogleWithPKCE() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"installed":{"client_id":"bundle.apps.googleusercontent.com","client_secret":"fixture"}}"#.utf8).write(to: url)
        let (legacy, signedIn) = try fixture()
        try signedIn.disconnect()

        for (store, expectedClient) in [(GoogleDisconnectStore([:]), "bundle"), (legacy, "fixture")] {
            var opened: URL?
            let auth = GoogleOAuth(bundledClientURL: url, secrets: store, session: offlineSession()) {
                opened = $0
                return false // Stop before opening a browser or exchanging credentials.
            }
            XCTAssertTrue(auth.configured)
            XCTAssertFalse(auth.connected)
            do { try await auth.signIn(); XCTFail("Browser stub should stop sign-in") }
            catch { XCTAssertEqual(error.localizedDescription, L10n.tr("Не удалось открыть браузер.")) }
            let target = try XCTUnwrap(opened)
            XCTAssertEqual(target.scheme, "https")
            XCTAssertEqual(target.host, "accounts.google.com")
            XCTAssertEqual(target.path, "/o/oauth2/v2/auth")
            let items = try XCTUnwrap(URLComponents(url: target, resolvingAgainstBaseURL: false)?.queryItems)
            func value(_ key: String) -> String? { items.first { $0.name == key }?.value }
            XCTAssertEqual(value("client_id"), expectedClient + ".apps.googleusercontent.com")
            XCTAssertEqual(value("response_type"), "code")
            XCTAssertEqual(value("scope"), GoogleOAuth.scope)
            XCTAssertEqual(value("access_type"), "offline")
            XCTAssertEqual(value("code_challenge_method"), "S256")
            XCTAssertEqual(value("code_challenge")?.count, 43)
            XCTAssertEqual(value("state")?.count, 43)
            XCTAssertNil(value("client_secret"))
            XCTAssertNil(value("code_verifier"))
            let redirect = try XCTUnwrap(value("redirect_uri").flatMap { URL(string: $0) })
            XCTAssertEqual(redirect.scheme, "http")
            XCTAssertEqual(redirect.host, "127.0.0.1")
            XCTAssertNotNil(redirect.port)
            XCTAssertEqual(redirect.path, "/callback")
            XCTAssertFalse(auth.signingIn)
            XCTAssertNil(store.records[account])
        }
        XCTAssertNotNil(legacy.records[marker])
        assertPreservedSettings(legacy)
    }

    @MainActor func testUnreadableLegacyClientCannotPairExistingGrantsWithTheBundle() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"installed":{"client_id":"bundle.apps.googleusercontent.com"}}"#.utf8).write(to: url)
        let (store, _) = try fixture()
        store.failures = [.get("google-client")]
        let auth = GoogleOAuth(bundledClientURL: url, secrets: store, session: offlineSession())
        XCTAssertFalse(auth.configured)
        XCTAssertFalse(auth.connected)
        XCTAssertFalse(auth.hasFolderAccess)
        XCTAssertNotNil(store.records[account])
        XCTAssertNotNil(store.records[folder])
    }

    @MainActor func testPartialDisconnectLeavesLocalHistoryAndClearsStaleSyncState() async throws {
        for failure in [GoogleDisconnectStore.Operation.remove(account), .remove(folder), .set(marker)] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let board = NSPasteboard.withUniqueName()
            defer {
                board.releaseGlobally()
                try? FileManager.default.removeItem(at: root)
            }
            let (store, _) = try fixture()
            let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "local")
            model.auth.useSecretStore(store)
            model.auth.connected = true
            let cloud = AccountCloud()
            cloud.failList = true
            model.provider = cloud
            let id = UUID()
            let content = ClipContent(kind: .text, text: "Offline", source: "Test", deviceName: "Mac",
                                      fingerprint: "offline", sourceBundleID: "test.lenta")
            model.change(.insert(content), clip: id)
            model.change(.favorite(true), clip: id)
            await model.synchronize()
            XCTAssertTrue(model.syncFailed)
            XCTAssertNotNil(model.error)
            let operations = model.replica.operations
            model.lastSyncedAt = Date(timeIntervalSince1970: 1_700_000_000)
            XCTAssertTrue(model.auth.connected)
            store.failures = [failure]
            XCTAssertThrowsError(try model.disconnectGoogleDrive()) {
                XCTAssertEqual($0.localizedDescription, L10n.tr("Синхронизация остановлена. Не удалось полностью удалить данные входа в Google Drive. Проверьте подключение после перезапуска приложения."))
            }
            XCTAssertTrue(store.failures.isEmpty)
            XCTAssertEqual(Array(store.operations.suffix(3)), [.set(marker), .remove(account), .remove(folder)])
            XCTAssertFalse(model.canUseGoogleDrive)
            XCTAssertFalse(model.auth.connected)
            XCTAssertFalse(model.syncFailed)
            XCTAssertNil(model.error)
            XCTAssertNil(model.lastSyncedAt)
            XCTAssertEqual(model.status, L10n.tr("Локально · синхронизация отключена"))
            XCTAssertEqual(model.syncSummary, L10n.tr("Ожидаем обмена"))
            XCTAssertEqual(model.replica.operations, operations)
            let reopened = AppModel(testDirectory: root, pasteboard: board, deviceID: "local")
            XCTAssertEqual(reopened.replica.clips[id]?.content?.value.text, "Offline")
            XCTAssertEqual(reopened.replica.clips[id]?.isFavorite, true)
            assertPreservedSettings(store)
        }
    }

    @MainActor func testSuccessfulDisconnectPreservesUnrelatedErrorAndBusyGuard() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let (store, _) = try fixture()
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "local")
        model.auth.useSecretStore(store)
        model.auth.connected = true
        model.error = "Unrelated local problem"
        model.syncing = true
        model.status = "Busy"
        let previous = store.operations
        XCTAssertThrowsError(try model.disconnectGoogleDrive())
        XCTAssertTrue(model.auth.connected)
        XCTAssertEqual(model.status, "Busy")
        XCTAssertEqual(store.operations, previous)
        model.syncing = false
        try model.disconnectGoogleDrive()
        XCTAssertFalse(model.auth.connected)
        XCTAssertEqual(model.error, "Unrelated local problem")
        XCTAssertEqual(model.status, L10n.tr("Локально · синхронизация отключена"))
    }

    @MainActor func testEitherRemovalFailureKeepsBothScopesUnavailableOnRestart() throws {
        for failingRecord in [account, folder] {
            let (store, oauth) = try fixture()
            XCTAssertTrue(oauth.connected)
            XCTAssertTrue(oauth.hasFolderAccess)
            let failure: GoogleDisconnectStore.Operation = .remove(failingRecord)
            store.failures = [failure]
            XCTAssertThrowsError(try oauth.disconnect()) {
                XCTAssertEqual($0 as? GoogleDisconnectStore.Failure, .init(operation: failure))
            }
            XCTAssertEqual(Array(store.operations.suffix(3)), [.set(marker), .remove(account), .remove(folder)])
            XCTAssertFalse(oauth.connected)
            XCTAssertFalse(oauth.hasFolderAccess)
            XCTAssertNotNil(store.records[failingRecord])
            XCTAssertNil(store.records[failingRecord == account ? folder : account])

            let relaunched = GoogleOAuth(secrets: store, session: offlineSession())
            XCTAssertFalse(relaunched.connected)
            XCTAssertFalse(relaunched.hasFolderAccess)
            XCTAssertTrue(relaunched.configured)
            XCTAssertNil(store.records[account])
            XCTAssertNil(store.records[folder])
            XCTAssertNotNil(store.records[marker])
            assertPreservedSettings(store)
        }
    }

    @MainActor func testUnreadableMarkerDoesNotLoadSavedGrants() throws {
        let (store, _) = try fixture()
        store.failures = [.get(marker)]
        let count = store.operations.count
        let relaunched = GoogleOAuth(secrets: store, session: offlineSession())
        XCTAssertFalse(relaunched.connected)
        XCTAssertFalse(relaunched.hasFolderAccess)
        XCTAssertTrue(relaunched.configured)
        XCTAssertFalse(store.operations.dropFirst(count).contains(.get(account)))
        XCTAssertFalse(store.operations.dropFirst(count).contains(.get(folder)))
        assertPreservedSettings(store)
    }

    @MainActor func testMarkerWriteFailureStillAttemptsBothRemovalsAndReportsFailure() throws {
        let (store, oauth) = try fixture()
        store.failures = [.set(marker), .remove(account)]
        XCTAssertThrowsError(try oauth.disconnect()) {
            XCTAssertEqual($0 as? GoogleDisconnectStore.Failure, .init(operation: .set(marker)))
        }
        XCTAssertEqual(Array(store.operations.suffix(3)), [.set(marker), .remove(account), .remove(folder)])
        XCTAssertFalse(oauth.connected)
        XCTAssertFalse(oauth.hasFolderAccess)
        XCTAssertNil(store.records[folder])
        assertPreservedSettings(store)
    }

    @MainActor func testVerifiedReconnectKeepsBindingAndOnlyRestoresTheNewAccountGrant() throws {
        let (store, oauth) = try fixture()
        let staleFolder = try XCTUnwrap(store.records[folder])
        try oauth.disconnect()
        XCTAssertNil(store.records[account])
        XCTAssertNil(store.records[folder])
        store.records[folder] = staleFolder
        let fresh = tokens("fresh")
        XCTAssertThrowsError(try oauth.completeAccountAuthorization(fresh, accountID: "wrong-account"))
        XCTAssertNotNil(store.records[marker])
        XCTAssertFalse(oauth.connected)
        assertPreservedSettings(store)

        try oauth.completeAccountAuthorization(fresh, accountID: originalID)
        XCTAssertEqual(Array(store.operations.suffix(4)), [.remove(account), .remove(folder), .set(account), .remove(marker)])
        XCTAssertTrue(oauth.connected)
        XCTAssertFalse(oauth.hasFolderAccess)
        XCTAssertNil(store.records[marker])
        XCTAssertNil(store.records[folder])
        XCTAssertEqual(try decodedAccount(in: store).accessToken, fresh.accessToken)
        assertPreservedSettings(store)
        let relaunched = GoogleOAuth(secrets: store, session: offlineSession())
        XCTAssertTrue(relaunched.connected)
        XCTAssertFalse(relaunched.hasFolderAccess)
    }

    @MainActor func testReconnectCommitFailureLeavesTheMarkerAndPreventsRestore() throws {
        for failure: GoogleDisconnectStore.Operation in [.remove(folder), .set(account), .remove(marker)] {
            let (store, oauth) = try fixture()
            try oauth.disconnect()
            store.failures = [failure]
            XCTAssertThrowsError(try oauth.completeAccountAuthorization(tokens("fresh"), accountID: originalID))
            XCTAssertFalse(oauth.connected)
            XCTAssertFalse(oauth.hasFolderAccess)
            XCTAssertNotNil(store.records[marker])
            let relaunched = GoogleOAuth(secrets: store, session: offlineSession())
            XCTAssertFalse(relaunched.connected)
            XCTAssertFalse(relaunched.hasFolderAccess)
            XCTAssertNil(store.records[account])
            XCTAssertNil(store.records[folder])
            assertPreservedSettings(store)
        }
    }

    @MainActor private func fixture() throws -> (GoogleDisconnectStore, GoogleOAuth) {
        let encoder = JSONEncoder()
        let store = GoogleDisconnectStore([
            "google-client": try encoder.encode(GoogleClient(client_id: "fixture.apps.googleusercontent.com")),
            account: try encoder.encode(tokens("account")),
            folder: try encoder.encode(tokens("folder")),
            binding: Data(originalID.utf8),
            unrelated: Data("fixture-settings".utf8)
        ])
        return (store, GoogleOAuth(secrets: store, session: offlineSession()))
    }

    private func tokens(_ name: String) -> GoogleTokens {
        GoogleTokens(accessToken: name, refreshToken: "fixture", expiresAt: .distantFuture)
    }

    @MainActor private func decodedAccount(in store: GoogleDisconnectStore) throws -> GoogleTokens {
        try JSONDecoder().decode(GoogleTokens.self, from: XCTUnwrap(store.records[account]))
    }

    @MainActor private func assertPreservedSettings(_ store: GoogleDisconnectStore) {
        XCTAssertEqual(store.records[binding], Data(originalID.utf8))
        XCTAssertEqual(store.records[unrelated], Data("fixture-settings".utf8))
        XCTAssertNotNil(store.records["google-client"])
    }

    private func offlineSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GoogleDisconnectNoNetwork.self]
        return URLSession(configuration: config)
    }
}
