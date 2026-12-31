import AppKit
import Combine
import CryptoKit
import Network
import LentaCore

private extension Data {
    var base64url: String { base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}

struct GoogleClient: Codable {
    var client_id: String
    var client_secret: String?
    struct File: Decodable { var installed: GoogleClient }
}

struct GoogleTokens: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    // Optional for compatibility with credentials written by earlier releases.
    var requiresReauthorization: Bool? = nil
    var clientID: String? = nil
}

@MainActor final class GoogleOAuth: ObservableObject {
    enum RecoveryScope: Equatable { case account, folder }
    @Published var connected = false
    @Published var signingIn = false
    var configured: Bool { client != nil && signInBlock == nil }
    enum SignInBlock {
        case storage, unknownAccount
        var message: String {
            switch self {
            case .storage: return L10n.tr("Не удалось прочитать данные входа. Проверьте локальное хранилище и перезапустите Ленту.")
            case .unknownAccount: return L10n.tr("Не удалось подтвердить прежний Google-аккаунт. Повторное подключение остановлено, чтобы не отправить историю в другой аккаунт. Локальная история сохранена.")
            }
        }
    }
    @Published private(set) var signInBlock: SignInBlock?
    @Published private(set) var needsFreshSignIn = false
    // A voluntary sign-out keeps the account binding. It needs the same
    // guidance as an expired grant, without changing token cleanup policy.
    var showPreviousAccountHint: Bool { !connected && (needsFreshSignIn || originalBinding != nil) }
    @Published private(set) var accountRecoveryRequired = false
    @Published private(set) var folderRecoveryRequired = false
    var recoveryRequired: RecoveryScope? {
        if accountRecoveryRequired { return .account }
        if folderRecoveryRequired { return .folder }
        return nil
    }
    private var secrets: any SecretStore
    private let bundledClient: GoogleClient?
    private let loadsSavedCredentials: Bool
    private var client: GoogleClient?
    private var replaceClient = false
    private var originalBinding: Data?
    private let openBrowser: @MainActor (URL) -> Bool
    private var tokens: GoogleTokens?
    private var folderTokens: GoogleTokens?
    private var folderRefreshTask: Task<String, Error>?
    private var receiver: LoopbackReceiver?
    private var refreshTask: Task<String, Error>?
    private let http: BoundedHTTP
    private(set) var generation = UUID()
    private var accountChecked = false
    var revisionScope: String? {
        guard accountChecked, let binding = try? checkedBinding() else { return nil }
        return CloudVault.identity(binding)
    }
    func publicationGate() throws -> CloudPublicationGate {
        guard let account = revisionScope else { throw HistoryError.invalidOperation }
        return try CloudPublicationGate(store: secrets, account: account)
    }
    func simplePublicationGate() throws -> CloudPublicationGate {
        guard let account = revisionScope else { throw HistoryError.invalidOperation }
        // The V1 fence stays closed, including when a user explicitly
        // converts a V2 group into the distinct simple namespace.
        return try CloudPublicationGate(store: secrets, account: "lenta-simple/v1/" + account)
    }
    static let scope = "https://www.googleapis.com/auth/drive.appdata"
    private static let signOutMarker = "google-signed-out"
    private static let pendingSignOut = "google-sign-out-pending"
    private var pendingVerification = false

    init(loadSavedCredentials: Bool = true, bundledClientURL: URL? = nil, secrets: (any SecretStore)? = nil,
         session: URLSession = .shared, openBrowser: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        let store = secrets ?? MemorySecretStore()
        self.secrets = store
        self.http = BoundedHTTP(configuration: session.configuration)
        self.openBrowser = openBrowser
        let url = bundledClientURL ?? (loadSavedCredentials ? Bundle.main.url(forResource: "GoogleOAuth", withExtension: "json") : nil)
        loadsSavedCredentials = loadSavedCredentials
        bundledClient = url.flatMap { url in
            guard let data = try? BoundedFile.read(url, maximumBytes: 64000),
                  let candidate = try? JSONDecoder().decode(GoogleClient.File.self, from: data).installed,
                  Self.validClient(candidate) else { return nil }
            return candidate
        }
        client = bundledClient
        if loadSavedCredentials { restoreCredentials() }
    }

    func useSecretStore(_ store: any SecretStore) {
        cancelSignIn()
        secrets = store
        accountChecked = false
        // The real store can become available after startup in temporary storage.
        if loadsSavedCredentials { restoreCredentials() }
    }

    private static func validClient(_ client: GoogleClient) -> Bool {
        let suffix = ".apps.googleusercontent.com"
        return client.client_id.hasSuffix(suffix) && client.client_id.count > suffix.count
            && client.client_id.dropLast(suffix.count).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    private func restoreCredentials() {
        client = bundledClient
        replaceClient = false
        pendingVerification = false
        signInBlock = nil
        needsFreshSignIn = false
        tokens = nil; folderTokens = nil; connected = false
        accountRecoveryRequired = false; folderRecoveryRequired = false
        originalBinding = nil
        do {
            if let data = try secrets.get("google-client") {
                let saved = try JSONDecoder().decode(GoogleClient.self, from: data)
                if Self.validClient(saved) { client = saved } else { replaceClient = true }
            }
        } catch { replaceClient = true }

        do {
            originalBinding = try secrets.get("google-account-binding")
            if let binding = originalBinding, binding.isEmpty || binding.count > 256 || String(data: binding, encoding: .utf8) == nil {
                signInBlock = .storage
                return
            }
            if let pending = try secrets.get(Self.pendingSignOut) {
                if originalBinding == nil {
                    guard !replaceClient, let client, (try? decodeGrant(pending, client: client)) != nil else {
                        signInBlock = .unknownAccount
                        return
                    }
                    pendingVerification = true
                }
                needsFreshSignIn = true
                try? removeSavedGrants()
                return
            }
            if try secrets.get(Self.signOutMarker) != nil {
                guard originalBinding != nil else { signInBlock = .unknownAccount; return }
                try? removeSavedGrants()
                return
            }
        } catch { signInBlock = .storage; return }
        guard let client else { return }

        // A bundled fallback can start a new consent flow only. Never refresh
        // an old grant or expose its bearer token under a different client.
        do {
            let account = try secrets.get("google-tokens")
            if !replaceClient, let account {
                tokens = try decodeGrant(account, client: client)
                connected = true
                accountRecoveryRequired = tokens?.requiresReauthorization == true
                if let folder = try secrets.get("google-folder-tokens") {
                    folderTokens = try decodeGrant(folder, client: client)
                    folderRecoveryRequired = folderTokens?.requiresReauthorization == true
                }
                return
            }
            if account == nil, try secrets.get("google-folder-tokens") == nil {
                needsFreshSignIn = originalBinding != nil
                return
            }
        } catch {
            if connected { folderRecoveryRequired = true; return }
        }
        if originalBinding == nil { signInBlock = .unknownAccount }
        else { needsFreshSignIn = true }
    }

    private func decodeGrant(_ data: Data, client: GoogleClient) throws -> GoogleTokens {
        let grant = try JSONDecoder().decode(GoogleTokens.self, from: data)
        guard !grant.accessToken.isEmpty, !grant.refreshToken.isEmpty,
              grant.clientID == nil || grant.clientID == client.client_id else {
            throw LentaError.message(SignInBlock.storage.message)
        }
        return grant
    }

    @discardableResult private func authorize(folder: Bool, expectedFolder: String? = nil) async throws -> [String] {
        guard !signingIn else { throw LentaError.message(L10n.tr("Вход уже выполняется.")) }
        if let signInBlock { throw LentaError.message(signInBlock.message) }
        guard let client else { throw LentaError.message(L10n.tr("Для входа через Google установите официальную версию Ленты.")) }
        // Invalidate a prior refresh before beginning a new grant. A late
        // result must never overwrite credentials acquired in this sign-in.
        cancelSignIn()
        let epoch = generation
        signingIn = true
        defer { signingIn = false; receiver?.cancel(); receiver = nil }
        if !folder { try await verifyOriginalAccountBeforeReconnect() }
        try Task.checkCancellation(); guard generation == epoch else { throw CancellationError() }
        let verifier = try Vault.randomKey().base64url + Vault.randomKey().base64url
        let state = try Vault.randomKey().base64url
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64url
        let receiver = LoopbackReceiver(expectedState: state)
        self.receiver = receiver
        let redirect = try await receiver.start()
        try Task.checkCancellation(); guard generation == epoch else { throw CancellationError() }
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = ["client_id": client.client_id, "redirect_uri": redirect,
            "response_type": "code", "scope": folder ? "https://www.googleapis.com/auth/drive.file" : Self.scope, "state": state,
            "code_challenge": challenge, "code_challenge_method": "S256",
            "access_type": "offline", "prompt": "consent"].map { URLQueryItem(name: $0.key, value: $0.value) }
        if folder {
            components.queryItems? += [URLQueryItem(name: "trigger_onepick", value: "true"), URLQueryItem(name: "allow_folder_selection", value: "true"),
                URLQueryItem(name: "allow_multiple", value: "false"), URLQueryItem(name: "mimetypes", value: "application/vnd.google-apps.folder"),
                URLQueryItem(name: "include_granted_scopes", value: "false")]
        }
        if let expectedFolder, folder { components.queryItems?.append(URLQueryItem(name: "file_ids", value: expectedFolder)) }
        guard let url = components.url, openBrowser(url) else {
            throw LentaError.message(L10n.tr("Не удалось открыть браузер."))
        }
        let code = try await receiver.code()
        var parameters = ["client_id": client.client_id, "code": code, "code_verifier": verifier,
            "redirect_uri": redirect, "grant_type": "authorization_code"]
        if let secret = client.client_secret { parameters["client_secret"] = secret }
        let response = try await exchange(parameters)
        try Task.checkCancellation(); guard generation == epoch else { throw CancellationError() }
        let scope: RecoveryScope = folder ? .folder : .account
        let existing = savedTokens(for: scope)
        // A grant already rejected by Google is not a usable fallback. A
        // fresh, explicit account reconnect also requires a new refresh token.
        let fallback = folder && existing?.requiresReauthorization != true ? existing?.refreshToken : nil
        guard let refresh = response.refresh_token ?? fallback, !refresh.isEmpty else {
            throw LentaError.message(L10n.tr("Google не выдал фоновый доступ. Подключите аккаунт заново."))
        }
        let newTokens = GoogleTokens(accessToken: response.access_token, refreshToken: refresh,
            expiresAt: Date().addingTimeInterval(response.expires_in))
        if folder {
            try Self.validatePickedFolder(receiver.pickedIDs, expectedID: expectedFolder)
            let baseAccount = try await currentAccountIdentifier()
            let folderAccount = try await accountIdentifier(token: newTokens.accessToken)
            try Task.checkCancellation(); guard generation == epoch else { throw CancellationError() }
            guard baseAccount == folderAccount else { throw LentaError.message(L10n.tr("Выбрана папка другого Google-аккаунта. Выберите тот же аккаунт, что используется для синхронизации.")) }
            try bindAccount(baseAccount)
            try persist(newTokens, scope: .folder)
            accountChecked = true
            return receiver.pickedIDs
        }
        let id = try await accountIdentifier(token: newTokens.accessToken)
        try Task.checkCancellation(); guard generation == epoch else { throw CancellationError() }
        try completeAccountAuthorization(newTokens, accountID: id)
        return []
    }
    func signIn() async throws { _ = try await authorize(folder: false) }
    // Preflight older credentials that have never been bound to permissionId.
    // Never replace them with an arbitrary candidate identity merely because
    // the original grant can no longer prove which account it belonged to.
    func verifyOriginalAccountBeforeReconnect() async throws {
        if let signInBlock { throw LentaError.message(signInBlock.message) }
        guard try checkedBinding() == nil, connected || pendingVerification else { return }
        let epoch = generation
        do {
            let id: String
            if pendingVerification {
                // Only an explicit reconnect may use the isolated legacy grant.
                // Never install it as a live credential, even during verification.
                guard let client, let data = try secrets.get(Self.pendingSignOut) else {
                    throw LentaError.message(SignInBlock.unknownAccount.message)
                }
                let grant = try decodeGrant(data, client: client)
                guard grant.requiresReauthorization != true else { throw LentaError.message(SignInBlock.unknownAccount.message) }
                let refreshed = try await refreshGrant(grant, client: client)
                try Task.checkCancellation(); guard generation == epoch else { throw CancellationError() }
                id = try await accountIdentifier(token: refreshed.access_token)
            } else {
                id = try await currentAccountIdentifier()
            }
            try Task.checkCancellation(); guard generation == epoch else { throw CancellationError() }
            try bindAccount(id); accountChecked = connected
        } catch let failure as GoogleDriveFailure where failure.requiresReauthorization {
            throw LentaError.message(L10n.tr("Не удалось подтвердить прежний Google-аккаунт. Повторное подключение остановлено, чтобы не отправить историю в другой аккаунт. Локальная история сохранена."))
        }
    }
    static func validatePickedFolder(_ IDs: [String], expectedID: String?) throws {
        guard IDs.count == 1 else { throw LentaError.message(L10n.tr("Папка не выбрана. Попробуйте ещё раз.")) }
        if let expectedID, IDs[0] != expectedID {
            throw LentaError.message(L10n.tr("Выбрана другая папка Google Drive. Выберите прежнюю папку."))
        }
    }
    func chooseFolder(expectedID: String? = nil) async throws -> String {
        guard connected else { throw LentaError.message(L10n.tr("Сначала подключите Google Drive.")) }
        let ids = try await authorize(folder: true, expectedFolder: expectedID)
        guard let id = ids.first else { throw LentaError.message(L10n.tr("Папка не выбрана.")) }; return id
    }
    var hasFolderAccess: Bool { folderTokens != nil }
    private func accountIdentifier(token: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/about?fields=user(permissionId)")!)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization"); request.timeoutInterval = 30
        let (data, response) = try await http.data(for:request,maximumBytes:64000,sameOriginOnly:true)
        guard let response = response as? HTTPURLResponse else { throw LentaError.message(L10n.tr("Не удалось проверить Google-аккаунт выбранной папки.")) }
        guard response.statusCode == 200 else { throw GoogleDriveFailure(statusCode: response.statusCode, body: data) }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let user = object["user"] as? [String: Any],
              let id = user["permissionId"] as? String, !id.isEmpty, id.utf8.count <= 256 else { throw LentaError.message(L10n.tr("Не удалось проверить Google-аккаунт выбранной папки.")) }
        return id
    }
    private func currentAccountIdentifier() async throws -> String {
        let original = try await accessToken()
        do { return try await accountIdentifier(token: original) }
        catch let failure as GoogleDriveFailure where failure.requiresReauthorization {
            let refreshed = try await refreshAfterUnauthorized(original, scope: .account)
            do { return try await accountIdentifier(token: refreshed) }
            catch let second as GoogleDriveFailure where second.requiresReauthorization {
                markRecoveryRequired(scope: .account, rejectedToken: refreshed)
                throw second
            }
        }
    }
    private func checkedBinding() throws -> Data? {
        let stored = try secrets.get("google-account-binding")
        if let originalBinding, originalBinding != stored { throw LentaError.message(SignInBlock.storage.message) }
        return stored
    }
    private func bindAccount(_ id: String) throws {
        if let stored = try checkedBinding(), stored != Data(id.utf8) {
            throw LentaError.message(L10n.tr("Выбран другой Google-аккаунт. Эта история уже связана с прежним аккаунтом и не будет отправлена в другой. Подключите прежний аккаунт; раздельные профили будут добавлены отдельно."))
        }
        if originalBinding == nil {
            try secrets.set(Data(id.utf8), account: "google-account-binding")
            originalBinding = Data(id.utf8)
        }
    }
    func ensureAccountBinding() async throws {
        guard !accountRecoveryRequired else { throw GoogleDriveFailure(statusCode: 401, body: Data()) }
        guard !accountChecked else { return }
        let epoch = generation
        let id = try await currentAccountIdentifier()
        try Task.checkCancellation(); guard generation == epoch else { throw CancellationError() }
        try bindAccount(id); accountChecked = true
    }
    func folderAccessToken() async throws -> String {
        return try await accessToken(scope: .folder)
    }

    func accessToken() async throws -> String {
        return try await accessToken(scope: .account)
    }

    private func savedTokens(for scope: RecoveryScope) -> GoogleTokens? {
        scope == .account ? tokens : folderTokens
    }
    private func task(for scope: RecoveryScope) -> Task<String, Error>? {
        scope == .account ? refreshTask : folderRefreshTask
    }
    private func setTask(_ task: Task<String, Error>?, for scope: RecoveryScope) {
        if scope == .account { refreshTask = task } else { folderRefreshTask = task }
    }
    private func accessToken(scope: RecoveryScope, rejecting rejectedToken: String? = nil) async throws -> String {
        guard let client, let tokens = savedTokens(for: scope) else {
            throw LentaError.message(scope == .account ? L10n.tr("Подключите Google Drive.") : L10n.tr("Выберите папку Google Drive в настройках, чтобы разрешить доступ к ней."))
        }
        guard tokens.requiresReauthorization != true else { throw GoogleDriveFailure(statusCode: 401, body: Data()) }
        if let task = task(for: scope) { return try await task.value }
        if tokens.expiresAt.timeIntervalSinceNow > 90, rejectedToken == nil || tokens.accessToken != rejectedToken { return tokens.accessToken }
        let epoch = generation
        let task = Task<String, Error> { @MainActor in
            let result: TokenResponse
            do { result = try await refreshGrant(tokens, client: client) }
            catch let failure as TokenEndpointFailure where failure.requiresReauthorization {
                try Task.checkCancellation(); guard generation == epoch else { throw CancellationError() }
                markRecoveryRequired(scope: scope, rejectedToken: tokens.accessToken)
                throw GoogleDriveFailure(statusCode: 401, body: Data())
            }
            try Task.checkCancellation(); guard generation == epoch else { throw CancellationError() }
            try persist(GoogleTokens(accessToken: result.access_token,
                refreshToken: result.refresh_token ?? tokens.refreshToken,
                expiresAt: Date().addingTimeInterval(result.expires_in)), scope: scope)
            return result.access_token
        }
        setTask(task, for: scope)
        defer { if generation == epoch { setTask(nil, for: scope) } }
        return try await task.value
    }

    private func refreshGrant(_ tokens: GoogleTokens, client: GoogleClient) async throws -> TokenResponse {
        var parameters = ["client_id": client.client_id, "refresh_token": tokens.refreshToken,
                          "grant_type": "refresh_token"]
        if let secret = client.client_secret { parameters["client_secret"] = secret }
        return try await exchange(parameters)
    }

    // Google can invalidate an access token before its local expiry. Refresh
    // only the affected scope, and reuse a token another request just refreshed.
    func refreshAfterUnauthorized(_ rejectedToken: String, scope: RecoveryScope) async throws -> String {
        try await accessToken(scope: scope, rejecting: rejectedToken)
    }

    func markRecoveryRequired(scope: RecoveryScope, rejectedToken: String) {
        guard var tokens = savedTokens(for: scope), tokens.accessToken == rejectedToken,
              tokens.requiresReauthorization != true else { return }
        tokens.requiresReauthorization = true
        // Keep the existing account, refresh token, local history and location.
        // If writing the marker fails, still stop retrying during this process.
        do { try persist(tokens, scope: scope) }
        catch { setSavedTokens(tokens, scope: scope) }
    }

    func cancelSignIn() { generation = UUID(); receiver?.cancel(); refreshTask?.cancel(); refreshTask = nil; folderRefreshTask?.cancel(); folderRefreshTask = nil }

    func disconnect() throws {
        cancelSignIn()
        // Check the durable binding, since it may have disappeared since launch.
        let binding = try? checkedBinding()
        let previousGrant = tokens
        if previousGrant != nil && binding == nil { signInBlock = .unknownAccount }
        accountChecked = false; tokens = nil; folderTokens = nil; connected = false
        accountRecoveryRequired = false; folderRecoveryRequired = false
        // Record the user's intent before either file can be left behind.
        do { try secrets.set(Data([1]), account: Self.signOutMarker) }
        catch {
            // Move the only proof of an unbound identity out of the live
            // credential slots before deleting either grant.
            if binding == nil {
                do {
                    if let previousGrant {
                        try secrets.set(JSONEncoder().encode(previousGrant), account: Self.pendingSignOut)
                        restoreCredentials()
                    }
                } catch {
                    // Neither marker is durable. Preserve the only identity proof.
                    signInBlock = .storage
                }
            } else {
                do { try removeSavedGrants() }
                catch { try? secrets.set(Data([1]), account: Self.pendingSignOut) }
            }
            throw error
        }
        try removeSavedGrants()
        // Remote revocation is available from Google Account → Third-party connections.
    }

    private func removeSavedGrants() throws {
        var firstError: Error?
        for name in ["google-tokens", "google-folder-tokens"] {
            do { try secrets.remove(name) }
            catch { if firstError == nil { firstError = error } }
        }
        if let firstError { throw firstError }
    }

    /// Commit a freshly authorized and verified account. Only this path clears a sign-out.
    func completeAccountAuthorization(_ newTokens: GoogleTokens, accountID: String) throws {
        if let signInBlock { throw LentaError.message(signInBlock.message) }
        if connected || pendingVerification, try checkedBinding() == nil { throw LentaError.message(SignInBlock.unknownAccount.message) }
        try bindAccount(accountID)
        let pending = try secrets.get(Self.pendingSignOut) != nil
        var signedOut = try secrets.get(Self.signOutMarker) != nil
        if (replaceClient || needsFreshSignIn) && !signedOut && !pending {
            try secrets.set(Data([1]), account: Self.signOutMarker)
            signedOut = true
        }
        if signedOut || pending {
            try removeSavedGrants()
            if replaceClient { try secrets.remove("google-client") }
        }
        try writeSavedTokens(newTokens, scope: .account)
        if pending { try secrets.remove(Self.pendingSignOut) }
        if signedOut { try secrets.remove(Self.signOutMarker) }
        pendingVerification = false
        replaceClient = false; needsFreshSignIn = false
        setSavedTokens(newTokens, scope: .account)
        accountChecked = true; connected = true
    }

    private func setSavedTokens(_ tokens: GoogleTokens, scope: RecoveryScope) {
        if scope == .account {
            self.tokens = tokens; accountRecoveryRequired = tokens.requiresReauthorization == true
        } else {
            folderTokens = tokens; folderRecoveryRequired = tokens.requiresReauthorization == true
        }
    }
    private func persist(_ tokens: GoogleTokens, scope: RecoveryScope) throws {
        try writeSavedTokens(tokens, scope: scope)
        setSavedTokens(tokens, scope: scope)
    }

    private func writeSavedTokens(_ tokens: GoogleTokens, scope: RecoveryScope) throws {
        var tokens = tokens
        tokens.clientID = client?.client_id
        try secrets.set(JSONEncoder().encode(tokens), account: scope == .account ? "google-tokens" : "google-folder-tokens")
    }

    private struct TokenResponse: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Double
    }
    private struct TokenEndpointFailure: LocalizedError {
        let requiresReauthorization: Bool
        let temporary: Bool
        let clientRejected: Bool
        private struct Response: Decodable { let error: String }
        init(statusCode: Int, body: Data) {
            let code = (try? JSONDecoder().decode(Response.self, from: body))?.error
            // Invalid/revoked refresh grants require user consent; a temporary
            // outage or OAuth client-configuration failure is not a revoked grant.
            clientRejected = code == "invalid_client" || code == "unauthorized_client"
            requiresReauthorization = code == "invalid_grant" || code == "invalid_token" || (statusCode == 401 && !clientRejected)
            temporary = statusCode == 429 || (500...599).contains(statusCode) || code == "temporarily_unavailable"
        }
        var errorDescription: String? {
            if temporary { return L10n.tr("Google временно не принимает запросы. Повторите синхронизацию позже.") }
            if clientRejected { return L10n.tr("OAuth-клиент Google отклонён. Нужна проверка конфигурации приложения разработчиком.") }
            return L10n.tr("Google не подтвердил доступ. Подключите аккаунт заново.")
        }
    }
    private func exchange(_ parameters: [String: String]) async throws -> TokenResponse {
        var form = URLComponents()
        form.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        request.timeoutInterval = 30
        let (data, response) = try await http.data(for:request,maximumBytes:64000,sameOriginOnly:true)
        guard let http = response as? HTTPURLResponse else {
            throw LentaError.message(L10n.tr("Google не подтвердил доступ. Подключите аккаунт заново."))
        }
        guard http.statusCode == 200 else { throw TokenEndpointFailure(statusCode: http.statusCode, body: data) }
        guard data.count <= 64000 else { throw HistoryError.oversizedRecord }
        let result = try JSONDecoder().decode(TokenResponse.self, from: data)
        guard !result.access_token.isEmpty, result.access_token.utf8.count <= 16384,
              result.refresh_token.map({ !$0.isEmpty && $0.utf8.count <= 16384 }) ?? true,
              result.expires_in.isFinite, result.expires_in > 0, result.expires_in <= 31536000 else { throw HistoryError.corruptRecord }
        return result
    }
}

@MainActor final class LoopbackReceiver {
    private struct Request {
        let connection: NWConnection
        let timeout: Task<Void, Never>
    }

    private let expectedState: String
    private(set) var pickedIDs: [String] = []
    private var listener: NWListener?
    private var requests: [UUID: Request] = [:]
    private var ready: CheckedContinuation<String, Error>?
    private var waiting: CheckedContinuation<String, Error>?
    private var result: Result<String, Error>?
    private var timeout: Task<Void, Never>?
    private var port: UInt16 = 0
    init(expectedState: String) { self.expectedState = expectedState }

    func start() async throws -> String {
        try Task.checkCancellation()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor in
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    guard let port = listener.port?.rawValue else { return }
                    self.port = port
                    self.ready?.resume(returning: "http://127.0.0.1:\(port)/callback"); self.ready = nil
                case .failed, .cancelled:
                    self.ready?.resume(throwing: LentaError.message(L10n.tr("Не удалось открыть локальный вход Google."))); self.ready = nil
                    self.finish(.failure(LentaError.message(L10n.tr("Локальный вход Google прерван."))))
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                self.accept(connection)
            }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                ready = continuation
                listener.start(queue: .main)
                timeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(180)) } catch { return }
                    self?.cancel()
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.cancel() }
        }
    }

    func code() async throws -> String {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if let result { return try result.get() }
            return try await withCheckedThrowingContinuation { waiting = $0 }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.cancel() }
        }
    }
    func cancel() {
        let error = LentaError.message(L10n.tr("Вход отменён или истекло время ожидания."))
        ready?.resume(throwing: error); ready = nil
        finish(.failure(error))
    }
    private func finish(_ result: Result<String, Error>, respondingTo id: UUID? = nil) {
        guard self.result == nil else { return }
        self.result = result
        timeout?.cancel(); timeout = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel(); listener = nil
        for request in Array(requests.keys) where request != id { close(request) }
        waiting?.resume(with: result); waiting = nil
    }

    private func accept(_ connection: NWConnection) {
        guard listener != nil, result == nil, requests.count < 8 else { connection.cancel(); return }
        let id = UUID()
        let deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.close(id)
        }
        requests[id] = Request(connection: connection, timeout: deadline)
        connection.start(queue: .main)
        read(id, buffer: Data())
    }

    private func close(_ id: UUID) {
        guard let request = requests.removeValue(forKey: id) else { return }
        request.timeout.cancel()
        request.connection.cancel()
    }

    private func read(_ id: UUID, buffer: Data) {
        guard let connection = requests[id]?.connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                guard self.requests[id] != nil, self.result == nil else { return }
                let bytes = buffer + (data ?? Data())
                guard bytes.count <= 16384 else { self.close(id); return }
                let text = String(decoding: bytes, as: UTF8.self)
                guard text.contains("\r\n\r\n") else {
                    if !done && error == nil { self.read(id, buffer: bytes) } else { self.close(id) }
                    return
                }
                do {
                    switch try OAuthCallback.parse(text, port: self.port, expectedState: self.expectedState) {
                    case .code(let code):
                        if let ids = try? OAuthCallback.pickedFileIDs(text, port: self.port, expectedState: self.expectedState) { self.pickedIDs = ids }
                        self.finish(.success(code), respondingTo: id); self.reply(id, ok: true)
                    case .denied:
                        self.finish(.failure(LentaError.message(L10n.tr("Google-вход отменён."))), respondingTo: id)
                        self.reply(id, ok: false)
                    }
                } catch { self.reply(id, ok: false) }
            }
        }
    }
    private func reply(_ id: UUID, ok: Bool) {
        guard let connection = requests[id]?.connection else { return }
        let body = ok ? L10n.tr("Lenta: вход завершён. Можно закрыть эту вкладку.") : L10n.tr("Lenta: вход отменён или запрос недействителен.")
        let response = "HTTP/1.1 \(ok ? "200 OK" : "400 Bad Request")\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                self.close(id)
            }
        })
    }
}
