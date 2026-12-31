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

private final class GoogleReconnectHTTP: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body: String
        if request.url?.path == "/token" {
            body = #"{"access_token":"verified","expires_in":3600}"#
        } else {
            XCTAssertEqual(request.url?.path, "/drive/v3/about")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer verified")
            body = #"{"user":{"permissionId":"test-account"}}"#
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class GoogleDisconnectTests: XCTestCase {
    private let pending = "google-sign-out-pending"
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

    @MainActor func testUnreadableLegacyClientOnlyAllowsFreshConsentForTheBoundAccount() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"installed":{"client_id":"bundle.apps.googleusercontent.com"}}"#.utf8).write(to: url)
        for failure in ["read", "decode", "invalid"] {
            let (store, _) = try fixture()
            switch failure {
            case "read": store.failures = [.get("google-client")]
            case "decode": store.records["google-client"] = Data("broken".utf8)
            default: store.records["google-client"] = try JSONEncoder().encode(GoogleClient(client_id: "bad"))
            }
            let original = store.records
            var opened: URL?
            let auth = GoogleOAuth(bundledClientURL: url, secrets: store, session: offlineSession()) {
                opened = $0
                return false
            }
            XCTAssertTrue(auth.configured)
            XCTAssertTrue(auth.needsFreshSignIn)
            XCTAssertFalse(auth.connected)
            XCTAssertFalse(auth.hasFolderAccess)
            do { _ = try await auth.accessToken(); XCTFail("No legacy bearer token") } catch {}
            do { _ = try await auth.folderAccessToken(); XCTFail("No legacy folder token") } catch {}
            do { try await auth.signIn(); XCTFail("Browser stub") }
            catch { XCTAssertEqual(error.localizedDescription, L10n.tr("Не удалось открыть браузер.")) }
            let items = URLComponents(url: try XCTUnwrap(opened), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(items?.first { $0.name == "client_id" }?.value, "bundle.apps.googleusercontent.com")
            XCTAssertThrowsError(try auth.completeAccountAuthorization(tokens("new"), accountID: "different"))
            XCTAssertEqual(store.records, original)
            try auth.completeAccountAuthorization(tokens("new"), accountID: originalID)
            XCTAssertFalse(auth.needsFreshSignIn)
            XCTAssertEqual(store.records[binding], original[binding])
            XCTAssertNil(store.records[folder])
            XCTAssertNil(store.records["google-client"])
            XCTAssertEqual(try decodedAccount(in: store).clientID, "bundle.apps.googleusercontent.com")
            let reopened = GoogleOAuth(bundledClientURL: url, secrets: store, session: offlineSession())
            XCTAssertTrue(reopened.connected)
            let access = try await reopened.accessToken()
            XCTAssertEqual(access, "new")
            // Reintroducing a different client must not make a new grant portable.
            store.records["google-client"] = try JSONEncoder().encode(GoogleClient(client_id: "other.apps.googleusercontent.com"))
            XCTAssertFalse(GoogleOAuth(secrets: store, session: offlineSession()).connected)
        }
    }

    @MainActor func testUnverifiableHistoryBlocksConsentBeforeOpeningTheBrowser() async throws {
        for failure in ["read", "decode", "missing", "empty", "marker"] {
            let (store, _) = try fixture()
            store.records[binding] = nil
            switch failure {
            case "read": store.failures = [.get(account)]
            case "decode": store.records[account] = Data("broken".utf8)
            case "missing": store.records[account] = nil // orphaned folder
            case "empty": store.records[account] = try JSONEncoder().encode(tokens(""))
            default: store.records[marker] = Data([1])
            }
            let original = store.records
            let auth = GoogleOAuth(secrets: store, session: offlineSession()) { _ in
                XCTFail("Cannot establish original account")
                return false
            }
            XCTAssertFalse(auth.configured)
            XCTAssertFalse(auth.connected)
            XCTAssertFalse(auth.hasFolderAccess)
            do { try await auth.signIn(); XCTFail("Must fail closed") }
            catch { XCTAssertEqual(error.localizedDescription, GoogleOAuth.SignInBlock.unknownAccount.message) }
            XCTAssertThrowsError(try auth.completeAccountAuthorization(tokens("new"), accountID: "different"))
            XCTAssertEqual(store.records, original)
        }
    }

    @MainActor func testStoreRecoveryReloadsBindingAndPreservesItDuringReplacement() throws {
        let (store, _) = try fixture()
        store.records[account] = Data("broken".utf8)
        let auth = GoogleOAuth(secrets: MemorySecretStore(), session: offlineSession())
        auth.useSecretStore(store)
        XCTAssertTrue(auth.needsFreshSignIn)
        XCTAssertFalse(auth.connected)
        XCTAssertFalse(auth.hasFolderAccess)
        store.records[binding] = nil
        XCTAssertThrowsError(try auth.completeAccountAuthorization(tokens("new"), accountID: "different"))
        XCTAssertNil(store.records[binding])
        store.records[binding] = Data(originalID.utf8)
        try auth.completeAccountAuthorization(tokens("new"), accountID: originalID)
        assertPreservedSettings(store)
        XCTAssertNil(store.records[folder])
        XCTAssertTrue(auth.connected)
    }

    @MainActor func testSigningOutCannotBypassLegacyAccountVerification() throws {
        let (store, _) = try fixture()
        store.records[binding] = nil
        let auth = GoogleOAuth(secrets: store, session: offlineSession())
        XCTAssertTrue(auth.connected)
        try auth.disconnect()
        XCTAssertFalse(auth.configured)
        XCTAssertThrowsError(try auth.completeAccountAuthorization(tokens("new"), accountID: "different"))
        XCTAssertNil(store.records[binding])
        XCTAssertFalse(GoogleOAuth(secrets: store, session: offlineSession()).configured)
    }

    @MainActor func testFailedSignOutPreservesUnboundHistoryAcrossRestart() async throws {
        for missingAtLaunch in [true, false] {
            let (store, _) = try fixture()
            if missingAtLaunch { store.records[binding] = nil }
            let auth = GoogleOAuth(secrets: store, session: offlineSession())
            XCTAssertTrue(auth.connected)
            store.records[binding] = nil
            let original = store.records
            store.failures = [.set(marker)]
            XCTAssertThrowsError(try auth.disconnect()) {
                XCTAssertEqual($0 as? GoogleDisconnectStore.Failure, .init(operation: .set(marker)))
            }
            XCTAssertFalse(auth.connected)
            XCTAssertFalse(auth.hasFolderAccess)
            XCTAssertThrowsError(try auth.completeAccountAuthorization(tokens("new"), accountID: "different"))
            XCTAssertNil(store.records[binding])
            let isolated = try JSONDecoder().decode(GoogleTokens.self, from: XCTUnwrap(store.records[pending]))
            XCTAssertEqual(isolated.accessToken, "account")
            XCTAssertEqual(store.records[unrelated], original[unrelated])
            XCTAssertNil(store.records[account])
            XCTAssertNil(store.records[folder])

            let reopened = GoogleOAuth(secrets: store, session: offlineSession())
            XCTAssertFalse(reopened.connected)
            XCTAssertFalse(reopened.hasFolderAccess)
            do { _ = try await reopened.accessToken(); XCTFail("No account access") } catch {}
            do { _ = try await reopened.folderAccessToken(); XCTFail("No folder access") } catch {}
            XCTAssertThrowsError(try reopened.completeAccountAuthorization(tokens("new"), accountID: "different"))
            XCTAssertNil(store.records[binding])

            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [GoogleReconnectHTTP.self]
            let reconnect = GoogleOAuth(secrets: store, session: URLSession(configuration: config))
            try await reconnect.verifyOriginalAccountBeforeReconnect()
            XCTAssertFalse(reconnect.connected)
            XCTAssertNil(reconnect.revisionScope)
            XCTAssertThrowsError(try reconnect.completeAccountAuthorization(tokens("new"), accountID: "different"))
            assertPreservedSettings(store)
            try reconnect.completeAccountAuthorization(tokens("new"), accountID: originalID)
            XCTAssertNil(store.records[pending])
            XCTAssertTrue(GoogleOAuth(secrets: store, session: offlineSession()).connected)
        }
    }

    @MainActor func testUnboundSignOutWithoutWritableMarkersPreservesIdentityProof() throws {
        let (store, _) = try fixture()
        store.records[binding] = nil
        let auth = GoogleOAuth(secrets: store, session: offlineSession())
        let original = store.records
        store.failures = [.set(marker), .set(pending)]
        XCTAssertThrowsError(try auth.disconnect())
        XCTAssertFalse(auth.connected)
        XCTAssertFalse(auth.hasFolderAccess)
        XCTAssertFalse(auth.configured)
        XCTAssertThrowsError(try auth.completeAccountAuthorization(tokens("new"), accountID: "different"))
        XCTAssertEqual(store.records, original)
    }

    @MainActor func testBadFolderGrantOnlyPausesFolderAccess() throws {
        let (store, _) = try fixture()
        store.records[folder] = Data("bad".utf8)
        let auth = GoogleOAuth(secrets: store, session: offlineSession())
        XCTAssertTrue(auth.connected)
        XCTAssertFalse(auth.hasFolderAccess)
        XCTAssertEqual(auth.recoveryRequired, .folder)
        assertPreservedSettings(store)
    }

    @MainActor func testFirstFolderCancellationUsesLocalDisconnectCleanupEvenOnGrantRemovalFailure() throws {
        for failure in [false, true] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
            let (store, _) = try fixture()
            let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "mac")
            model.auth.useSecretStore(store)
            model.auth.connected = true
            model.migrationStatus = "Selecting"
            model.syncFailed = true
            model.lastSyncedAt = Date()
            let id = UUID()
            let content = ClipContent(kind: .text, text: "Saved", source: "Test", deviceName: "Mac", fingerprint: "saved")
            XCTAssertTrue(model.change(.insert(content), clip: id))
            XCTAssertFalse(try model.disconnectIfFirstFolderUnselected(.cancelled))
            model.onboardingDriveFolder = true
            XCTAssertFalse(try model.disconnectIfFirstFolderUnselected(.selected))
            XCTAssertTrue(model.auth.connected)
            if failure {
                store.failures = [.remove(folder)]
                XCTAssertThrowsError(try model.disconnectIfFirstFolderUnselected(.failed("Picker failed")))
            } else {
                XCTAssertTrue(try model.disconnectIfFirstFolderUnselected(.cancelled))
            }
            XCTAssertFalse(model.auth.connected)
            XCTAssertFalse(model.syncFailed)
            XCTAssertNil(model.lastSyncedAt)
            XCTAssertTrue(model.migrationStatus.isEmpty)
            XCTAssertEqual(model.syncSummary, L10n.tr("Ожидаем обмена"))
            XCTAssertEqual(model.replica.clips[id]?.content?.value.text, "Saved")
            assertPreservedSettings(store)
        }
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
        XCTAssertFalse(relaunched.configured)
        XCTAssertEqual(relaunched.signInBlock?.message, GoogleOAuth.SignInBlock.storage.message)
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
        XCTAssertEqual(Array(store.operations.suffix(4)), [.set(marker), .remove(account), .remove(folder), .set(pending)])
        let reopened = GoogleOAuth(secrets: store, session: offlineSession())
        XCTAssertFalse(reopened.connected)
        XCTAssertFalse(reopened.hasFolderAccess)
        XCTAssertThrowsError(try reopened.completeAccountAuthorization(tokens("new"), accountID: "different"))
        store.failures = [.remove(pending)]
        XCTAssertThrowsError(try reopened.completeAccountAuthorization(tokens("new"), accountID: originalID))
        XCTAssertFalse(GoogleOAuth(secrets: store, session: offlineSession()).connected)
        XCTAssertFalse(oauth.connected)
        XCTAssertFalse(oauth.hasFolderAccess)
        XCTAssertNil(store.records[folder])
        assertPreservedSettings(store)
    }

    @MainActor func testPreviousAccountHintOnlyWhileDisconnectedFromKnownAccount() throws {
        let fresh = GoogleOAuth(secrets: GoogleDisconnectStore([:]), session: offlineSession())
        XCTAssertFalse(fresh.showPreviousAccountHint)
        let (store, auth) = try fixture()
        XCTAssertFalse(auth.showPreviousAccountHint)
        try auth.disconnect()
        XCTAssertTrue(auth.showPreviousAccountHint)
        let reopened = GoogleOAuth(secrets: store, session: offlineSession())
        XCTAssertTrue(reopened.showPreviousAccountHint)
        XCTAssertThrowsError(try reopened.completeAccountAuthorization(tokens("other"), accountID: "different"))
        XCTAssertTrue(reopened.showPreviousAccountHint)
        try reopened.completeAccountAuthorization(tokens("reconnected"), accountID: originalID)
        XCTAssertFalse(reopened.showPreviousAccountHint)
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
