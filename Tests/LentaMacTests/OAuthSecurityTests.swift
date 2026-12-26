import XCTest
import AppKit
import LentaCore
@testable import Lenta

private final class OAuthTestHTTP: URLProtocol {
    static var reply: (URLRequest) -> (Int, Data) = { _ in (500, Data()) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (code, data) = Self.reply(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: [:])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
final class OAuthSecurityTests: XCTestCase {
    @MainActor func testRevisionScopeCannotFollowAChangedOrMissingBinding() throws {
        let store = MemorySecretStore()
        let auth = GoogleOAuth(loadSavedCredentials: false, secrets: store)
        try auth.completeAccountAuthorization(GoogleTokens(accessToken: "fixture", refreshToken: "fixture",
            expiresAt: Date().addingTimeInterval(3600)), accountID: "original")
        let scope = try XCTUnwrap(auth.revisionScope)
        try store.set(Data("different".utf8), account: "google-account-binding")
        XCTAssertNil(auth.revisionScope)
        XCTAssertThrowsError(try auth.publicationGate())
        try store.remove("google-account-binding")
        XCTAssertNil(auth.revisionScope)
        try store.set(Data("original".utf8), account: "google-account-binding")
        XCTAssertEqual(auth.revisionScope, scope)
    }

    @MainActor func testSuccessfulCallbackRepliesAndClosesTheListener() async throws {
        let receiver = LoopbackReceiver(expectedState: "qa-state")
        defer { receiver.cancel() }
        let redirect = try await receiver.start()
        var target = try XCTUnwrap(URLComponents(string: redirect))
        target.queryItems = [URLQueryItem(name: "state", value: "qa-state"),
                             URLQueryItem(name: "code", value: "qa-code"),
                             URLQueryItem(name: "picked_file_ids", value: "qa-folder")]
        let url = try XCTUnwrap(target.url)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 3
        let browser = URLSession(configuration: config)
        defer { browser.invalidateAndCancel() }
        let (_, reply) = try await browser.data(from: url)
        XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, 200)
        let code = try await receiver.code()
        XCTAssertEqual(code, "qa-code")
        XCTAssertEqual(receiver.pickedIDs, ["qa-folder"])

        do {
            _ = try await browser.data(from: url)
            XCTFail("The completed OAuth listener still accepted a connection")
        } catch is URLError {}
    }

    @MainActor func testLegacyAccountAndFolderRefreshWithTheirOriginalClient() async throws {
        for hasPersonalClient in [false, true] {
            let store = MemorySecretStore()
            if hasPersonalClient {
                let client = GoogleClient(client_id: "personal.apps.googleusercontent.com", client_secret: "legacy")
                try store.set(JSONEncoder().encode(client), account: "google-client")
            }
            let folder = GoogleTokens(accessToken: "folder", refreshToken: "folder-refresh", expiresAt: .distantPast)
            try store.set(JSONEncoder().encode(folder), account: "google-folder-tokens")
            let oauth = try auth(store, expires: .distantPast)
            XCTAssertTrue(oauth.connected)
            XCTAssertTrue(oauth.hasFolderAccess)
            var forms: [Set<String>] = []
            OAuthTestHTTP.reply = { request in
                XCTAssertEqual(request.url?.absoluteString, "https://oauth2.googleapis.com/token")
                var data = request.httpBody ?? Data()
                if let stream = request.httpBodyStream, data.isEmpty {
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 1024)
                    while true {
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        guard count > 0 else { break }
                        data.append(buffer, count: count)
                    }
                }
                forms.append(Set(String(decoding: data, as: UTF8.self).components(separatedBy: "&")))
                return (200, Data(#"{"access_token":"fresh","expires_in":3600}"#.utf8))
            }
            _ = try await oauth.accessToken()
            _ = try await oauth.folderAccessToken()
            let client: Set<String> = hasPersonalClient
                ? ["client_id=personal.apps.googleusercontent.com", "client_secret=legacy"]
                : ["client_id=test.apps.googleusercontent.com"]
            XCTAssertEqual(forms, ["test-refresh", "folder-refresh"].map {
                client.union(["refresh_token=" + $0, "grant_type=refresh_token"])
            })
        }
    }

    @MainActor func testOversizedTokenAndAccountResponsesDoNotChangeSavedCredentials() async throws {
        let store = MemorySecretStore(), oauth = try auth(store, expires: .distantPast)
        let before = try store.get("google-tokens")
        OAuthTestHTTP.reply = { _ in (200,Data(repeating:65,count:64001)) }
        do { _ = try await oauth.accessToken(); XCTFail("Token response must be bounded before decoding") }
        catch { XCTAssertEqual(error as? HistoryError,.oversizedRecord) }
        XCTAssertEqual(try store.get("google-tokens"),before)
        let active = try auth(store,expires:Date().addingTimeInterval(600))
        do { try await active.ensureAccountBinding(); XCTFail("Account metadata must be bounded") }
        catch { XCTAssertEqual(error as? HistoryError,.oversizedRecord) }
        XCTAssertNil(try store.get("google-account-binding"))
    }
    @MainActor private func auth(_ store: MemorySecretStore, expires: Date? = nil) throws -> GoogleOAuth {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try Data("{\"installed\":{\"client_id\":\"test.apps.googleusercontent.com\"}}".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        if let expires { try store.set(JSONEncoder().encode(GoogleTokens(accessToken: "test", refreshToken: "test-refresh", expiresAt: expires)), account: "google-tokens") }
        return GoogleOAuth(bundledClientURL: url, secrets: store, session: session())
    }
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [OAuthTestHTTP.self]
        return URLSession(configuration: config)
    }
    @MainActor func testAnotherAccountCannotReuseBoundArchiveOrClearBindingOnDisconnect() async throws {
        let store = MemorySecretStore(), oauth = try auth(store, expires: Date().addingTimeInterval(600))
        OAuthTestHTTP.reply = { _ in (200, Data("{\"user\":{\"permissionId\":\"account-a\"}}".utf8)) }
        try await oauth.ensureAccountBinding()
        XCTAssertEqual(try store.get("google-account-binding"), Data("account-a".utf8))
        try oauth.disconnect()
        XCTAssertNil(try store.get("google-tokens")); XCTAssertEqual(try store.get("google-account-binding"), Data("account-a".utf8))
        let another = try auth(store, expires: Date().addingTimeInterval(600))
        OAuthTestHTTP.reply = { _ in (200, Data("{\"user\":{\"permissionId\":\"account-b\"}}".utf8)) }
        do { try await another.ensureAccountBinding(); XCTFail("Switching accounts must not upload the previous account's history") } catch {}
        XCTAssertEqual(try store.get("google-account-binding"), Data("account-a".utf8))
    }
    @MainActor func testDisconnectDuringRefreshDoesNotRestoreDeletedToken() async throws {
        let store = MemorySecretStore(), oauth = try auth(store, expires: .distantPast)
        OAuthTestHTTP.reply = { _ in Thread.sleep(forTimeInterval: 0.15); return (200, Data("{\"access_token\":\"new\",\"expires_in\":3600}".utf8)) }
        let request = Task { try await oauth.accessToken() }
        try await Task.sleep(nanoseconds: 30_000_000)
        try oauth.disconnect()
        do { _ = try await request.value; XCTFail("A disconnected refresh must fail") } catch {}
        XCTAssertFalse(oauth.connected); XCTAssertNil(try store.get("google-tokens"))
    }

    @MainActor func testDrive401RefreshesApparentlyUnexpiredTokenAndRetriesOnce() async throws {
        let store = MemorySecretStore(), oauth = try auth(store, expires: Date().addingTimeInterval(600))
        let provider = GoogleDriveProvider(auth: oauth, session: session())
        var refreshes = 0, headers: [String] = []
        OAuthTestHTTP.reply = { request in
            if request.url?.host == "oauth2.googleapis.com" {
                refreshes += 1
                return (200, Data(#"{"access_token":"fresh","expires_in":3600}"#.utf8))
            }
            let header = request.value(forHTTPHeaderField: "Authorization") ?? ""
            headers.append(header)
            return header == "Bearer fresh" ? (200, Data(#"{"files":[]}"#.utf8)) : (401, Data())
        }
        _ = try await provider.list()
        XCTAssertEqual(refreshes, 1); XCTAssertEqual(headers, ["Bearer test", "Bearer fresh"])
        XCTAssertNil(oauth.recoveryRequired)
        let saved = try JSONDecoder().decode(GoogleTokens.self, from: XCTUnwrap(store.get("google-tokens")))
        XCTAssertEqual(saved.accessToken, "fresh"); XCTAssertEqual(saved.refreshToken, "test-refresh")
    }

    @MainActor func testRepeatedDrive401PausesRequestsAcrossRestartsWithoutDisconnecting() async throws {
        let store = MemorySecretStore(), oauth = try auth(store, expires: Date().addingTimeInterval(600))
        try store.set(Data("account-a".utf8), account: "google-account-binding")
        let provider = GoogleDriveProvider(auth: oauth, session: session())
        var refreshes = 0, requests = 0
        OAuthTestHTTP.reply = { request in
            if request.url?.host == "oauth2.googleapis.com" {
                refreshes += 1
                return (200, Data(#"{"access_token":"fresh","expires_in":3600}"#.utf8))
            }
            requests += 1
            return (401, Data(#"{"error":{"errors":[{"reason":"authError"}]}}"#.utf8))
        }
        for _ in 0..<2 {
            do { _ = try await provider.list(); XCTFail("A rejected grant must pause remote requests") }
            catch let failure as GoogleDriveFailure { XCTAssertTrue(failure.requiresReauthorization) }
        }
        XCTAssertEqual(refreshes, 1); XCTAssertEqual(requests, 2)
        XCTAssertTrue(oauth.connected); XCTAssertEqual(oauth.recoveryRequired, .account)
        XCTAssertEqual(try store.get("google-account-binding"), Data("account-a".utf8))
        let reloaded = try auth(store)
        XCTAssertTrue(reloaded.connected); XCTAssertEqual(reloaded.recoveryRequired, .account)
        do { _ = try await reloaded.accessToken(); XCTFail("Paused credentials must stay paused after restart") }
        catch let failure as GoogleDriveFailure { XCTAssertTrue(failure.requiresReauthorization) }
        XCTAssertEqual(refreshes, 1); XCTAssertEqual(requests, 2)
    }

    @MainActor func testRevokedFolderGrantPausesOnlyFolderAndDoesNotEraseCredentials() async throws {
        let store = MemorySecretStore()
        let folder = GoogleTokens(accessToken: "folder", refreshToken: "folder-refresh", expiresAt: .distantPast)
        try store.set(JSONEncoder().encode(folder), account: "google-folder-tokens")
        let oauth = try auth(store, expires: Date().addingTimeInterval(600))
        let provider = GoogleDriveProvider(auth: oauth, location: DriveLocation(folderID: "folder-id", name: "Existing Folder"), session: session())
        var requests = 0
        OAuthTestHTTP.reply = { request in
            requests += 1
            XCTAssertEqual(request.url?.host, "oauth2.googleapis.com")
            return (400, Data(#"{"error":"invalid_grant","error_description":"private-identity"}"#.utf8))
        }
        do { _ = try await provider.list(); XCTFail("A revoked folder grant must pause sync") }
        catch let failure as GoogleDriveFailure { XCTAssertTrue(failure.requiresReauthorization); XCTAssertFalse(failure.localizedDescription.contains("private-identity")) }
        XCTAssertEqual(oauth.recoveryRequired, .folder); XCTAssertTrue(oauth.hasFolderAccess)
        XCTAssertFalse(oauth.accountRecoveryRequired); XCTAssertTrue(oauth.folderRecoveryRequired)
        let base = try await oauth.accessToken(); XCTAssertEqual(base, "test")
        let saved = try JSONDecoder().decode(GoogleTokens.self, from: XCTUnwrap(store.get("google-folder-tokens")))
        XCTAssertEqual(saved.accessToken, folder.accessToken); XCTAssertEqual(saved.refreshToken, folder.refreshToken)
        XCTAssertEqual(saved.requiresReauthorization, true)
        XCTAssertEqual(try auth(store).recoveryRequired, .folder); XCTAssertEqual(requests, 1)
    }

    @MainActor func testAccountBindingAlsoRecovers401AndDoesNotTreatTemporaryRefreshFailureAsRevocation() async throws {
        let store = MemorySecretStore(), oauth = try auth(store, expires: Date().addingTimeInterval(600))
        var refreshes = 0, abouts = 0
        OAuthTestHTTP.reply = { request in
            if request.url?.host == "oauth2.googleapis.com" {
                refreshes += 1
                if refreshes == 1 { return (503, Data(#"{"error":"temporarily_unavailable"}"#.utf8)) }
                return (200, Data(#"{"access_token":"fresh","expires_in":3600}"#.utf8))
            }
            abouts += 1
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer fresh" {
                return (200, Data(#"{"user":{"permissionId":"account-a"}}"#.utf8))
            }
            return (401, Data())
        }
        do { try await oauth.ensureAccountBinding(); XCTFail("Temporary failure must not appear successful") } catch {}
        XCTAssertNil(oauth.recoveryRequired)
        try await oauth.ensureAccountBinding()
        XCTAssertNil(oauth.recoveryRequired); XCTAssertEqual(try store.get("google-account-binding"), Data("account-a".utf8))
        XCTAssertEqual(refreshes, 2); XCTAssertEqual(abouts, 3)
        oauth.markRecoveryRequired(scope: .account, rejectedToken: "test")
        XCTAssertNil(oauth.recoveryRequired, "A stale 401 must not poison a newly acquired token")
    }

    @MainActor func testLegacyReconnectEstablishesOldBindingBeforeReplacingCredentials() async throws {
        let store = MemorySecretStore(), oauth = try auth(store, expires: Date().addingTimeInterval(600))
        OAuthTestHTTP.reply = { _ in (200, Data(#"{"user":{"permissionId":"legacy-account"}}"#.utf8)) }
        try await oauth.verifyOriginalAccountBeforeReconnect()
        XCTAssertEqual(try store.get("google-account-binding"), Data("legacy-account".utf8))
        let noBinding = MemorySecretStore(), revoked = try auth(noBinding, expires: .distantPast)
        OAuthTestHTTP.reply = { _ in (400, Data(#"{"error":"invalid_grant"}"#.utf8)) }
        // With a revoked, unbound grant, signIn fails before launching the browser.
        do { try await revoked.signIn(); XCTFail("Never replace an unverifiable old identity") }
        catch { XCTAssertTrue(error.localizedDescription.contains(L10n.tr("Не удалось подтвердить прежний Google-аккаунт. Повторное подключение остановлено, чтобы не отправить историю в другой аккаунт. Локальная история сохранена."))) }
        XCTAssertNil(try noBinding.get("google-account-binding"))
        XCTAssertEqual(revoked.recoveryRequired, .account); XCTAssertFalse(revoked.signingIn)
    }

    @MainActor func testReconnectRequiresExactExistingFolder() throws {
        XCTAssertNoThrow(try GoogleOAuth.validatePickedFolder(["current-folder"], expectedID: "current-folder"))
        XCTAssertThrowsError(try GoogleOAuth.validatePickedFolder(["different-folder"], expectedID: "current-folder"))
        XCTAssertThrowsError(try GoogleOAuth.validatePickedFolder([], expectedID: "current-folder"))
        XCTAssertThrowsError(try GoogleOAuth.validatePickedFolder(["current-folder", "different-folder"], expectedID: "current-folder"))
        XCTAssertNoThrow(try GoogleOAuth.validatePickedFolder(["other-folder"], expectedID: nil), "Normal migration allows selecting a new folder")
    }
}
