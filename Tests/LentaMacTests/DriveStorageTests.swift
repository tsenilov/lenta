import CryptoKit
import XCTest
import Foundation
import LentaCore
@testable import Lenta

@MainActor private final class MigrationMemory: MigrationTransport {
    var files: [String: Data] = [:]
    var beforeRead: ((StorageObject) -> Void)?
    var corruptWrites = false
    var writes = 0
    var finalInventory: [StorageObject]?
    private var listings = 0
    func migrationObjects() async throws -> [StorageObject] {
        listings += 1
        if listings > 1, let finalInventory { return finalInventory }
        return files.map { name, bytes in StorageObject(id: name, name: name, version: bytes.base64EncodedString()) }.sorted { $0.name < $1.name }
    }
    func migrationRead(_ object: StorageObject) async throws -> Data {
        beforeRead?(object)
        return try XCTUnwrap(files[object.name])
    }
    func migrationWrite(name: String, bytes: Data) async throws { writes += 1; files[name] = corruptWrites ? Data([0]) : bytes }
}
@MainActor private final class PollJournal: OperationJournal {
    var operations: [HistoryOperation] = []
    func load() throws -> [HistoryOperation] { operations }
    func append(_ operation: HistoryOperation) throws { operations.append(operation) }
}

private struct PollCipher: EnvelopeCipher {
    var reject = false
    func seal(_ bytes: Data) throws -> Data { bytes }
    func open(_ bytes: Data) throws -> Data {
        if reject { throw HistoryError.corruptRecord }
        return bytes
    }
}

final class DriveStorageTests: XCTestCase {
    @MainActor func testFileRequestsRejectInvalidFileIDsBeforeAuthorization() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveHTTP.self]
        DriveHTTP.handler = { _ in
            XCTFail("An invalid file ID must not reach Drive")
            return (400, Data())
        }
        defer { DriveHTTP.handler = nil }
        let provider = GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false),
            session: URLSession(configuration: config), tokenOverride: {
                XCTFail("An invalid file ID must not ask for a token")
                return "test-token"
            })
        let object = RemoteObject(id: "invalid ID", name: OperationCodec.filename(UUID()))
        do {
            _ = try await provider.download(object)
            XCTFail("Expected invalid file ID")
        } catch {
            XCTAssertEqual(error as? HistoryError, .invalidOperation)
        }
    }

    @MainActor func testJournalDuplicateVersionsKeepComparisonsAcrossPollingAndTransportChanges() async throws {
        let journal = PollJournal(), cipher = PollCipher()
        let history = try HistorySession(device: "local", journal: journal, cipher: cipher)
        var source = Replica(device: "peer")
        let op = source.make(.title("original"), clipID: UUID())
        let name = OperationCodec.filename(op.id)
        let bytes = try OperationCodec.encode(op, cipher: cipher)
        var media = ["a": bytes, "b": bytes]
        var versions = ["a": "9007199254740992", "b": "1"]
        var order = ["a", "b"], reads: [String] = []
        let auth = GoogleOAuth(loadSavedCredentials: false)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveHTTP.self]
        let session = URLSession(configuration: config)
        let provider = GoogleDriveProvider(auth: auth, session: session, tokenOverride: { "fixture" })
        DriveHTTP.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            let url = try XCTUnwrap(request.url)
            if url.lastPathComponent == "files" {
                let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                XCTAssertEqual(query.first { $0.name == "fields" }?.value, "incompleteSearch,nextPageToken,files(id,name,version,sha256Checksum)")
                let files = order.map { ["id": $0, "name": name, "version": versions[$0]!,
                                          "sha256Checksum": CloudVault.identity(media[$0]!)] }
                return (200, try JSONSerialization.data(withJSONObject: ["files": files]))
            }
            reads.append(url.lastPathComponent)
            return (200, try XCTUnwrap(media[url.lastPathComponent]))
        }
        defer { DriveHTTP.handler = nil }
        _ = try await history.synchronize(with: provider)
        order.reverse()
        _ = try await history.synchronize(with: provider)
        XCTAssertEqual(reads, ["a", "b"])
        versions["a"] = "9007199254740993"
        _ = try await history.synchronize(with: provider)
        XCTAssertEqual(reads, ["a", "b", "a"])
        do {
            _ = try await history.synchronize(with: provider, transportCipher: PollCipher(reject: true))
            XCTFail("Cached bytes must still pass through the current transport")
        } catch HistoryError.corruptRecord {}
        XCTAssertEqual(reads.count, 3)
        auth.cancelSignIn()
        _ = try await history.synchronize(with: provider)
        XCTAssertEqual(reads.count, 5)
        let folder = GoogleDriveProvider(auth: auth, location: DriveLocation(folderID: "test-folder", name: "Test"),
                                         session: session, tokenOverride: { "fixture" })
        _ = try await history.synchronize(with: folder)
        XCTAssertEqual(reads.count, 7)
        var conflict = op
        conflict.change = .title("different")
        media["b"] = try OperationCodec.encode(conflict, cipher: cipher)
        do {
            _ = try await history.synchronize(with: folder)
            XCTFail("Changed content must be compared even if version is unchanged")
        } catch HistoryError.identityCollision {}
        XCTAssertEqual(reads.count, 8)
        XCTAssertEqual(journal.operations, [op])
    }

    @MainActor func testJournalMissingOrUntrustedMetadataAndLargeResponsesDoNotStick() async throws {
        let provider = settingsProvider()
        let name = OperationCodec.filename(UUID())
        var body = Data([1]), metadata = [String: String](), reads = 0
        var ids = ["a", "b"]
        DriveHTTP.handler = { request in
            if request.url?.lastPathComponent == "files" {
                let rows = ids.map { ["id": $0, "name": name].merging(metadata) { $1 } }
                return (200, try JSONSerialization.data(withJSONObject: ["files": rows]))
            }
            reads += 1
            return (200, body)
        }
        defer { DriveHTTP.handler = nil }
        func checkTwoPolls(_ expectedReads: Int) async throws {
            reads = 0
            for _ in 0..<2 {
                for object in try await provider.list() {
                    let result = try await provider.download(object)
                    XCTAssertEqual(result, body)
                }
            }
            XCTAssertEqual(reads, expectedReads)
        }
        metadata = ["sha256Checksum": CloudVault.identity(body)]
        try await checkTwoPolls(4)
        metadata["version"] = "-1"
        try await checkTwoPolls(4)
        metadata = ["version": "1"]
        try await checkTwoPolls(4)
        func rejectReplacedMedia() async throws {
            metadata["sha256Checksum"] = CloudVault.identity(Data([2]))
            for object in try await provider.list() {
                do {
                    _ = try await provider.download(object)
                    XCTFail("Accepted different bytes for the same revision")
                } catch HistoryError.corruptRecord {}
            }
        }
        try await rejectReplacedMedia()
        metadata["sha256Checksum"] = CloudVault.identity(body)
        try await checkTwoPolls(2)
        ids = ["a"]
        try await checkTwoPolls(2)
        ids = (0..<9).map(String.init)
        try await checkTwoPolls(18)
        ids = ["a", "b"]
        body = Data(repeating: 3, count: 4_000_001)
        try await rejectReplacedMedia()
        metadata["sha256Checksum"] = CloudVault.identity(body)
        try await checkTwoPolls(4)
    }

    @MainActor func testJournalPollingKeepsRevisionsAndFindsDuplicatesAcrossPages() async throws {
        let provider = settingsProvider()
        let name = OperationCodec.filename(UUID())
        let bytes = Data([1]), checksum = CloudVault.identity(bytes)
        var duplicate = false, reads = 0, fields: [String] = []
        DriveHTTP.handler = { request in
            let url = try XCTUnwrap(request.url)
            guard url.lastPathComponent == "files" else {
                reads += 1
                return (200, bytes)
            }
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let selection = try XCTUnwrap(query.first { $0.name == "fields" }?.value)
            fields.append(selection)
            let second = query.contains { $0.name == "pageToken" && $0.value == "second" }
            var file = ["id": second ? "b" : "a", "name": name]
            if selection.contains("version") { file["version"] = "1"; file["sha256Checksum"] = checksum }
            var page: [String: Any] = ["files": [file]]
            if duplicate && !second { page["nextPageToken"] = "second" }
            return (200, try JSONSerialization.data(withJSONObject: page))
        }
        defer { DriveHTTP.handler = nil }
        let full = "incompleteSearch,nextPageToken,files(id,name,version,sha256Checksum)"
        for present in [false, true, true, true, false, false] {
            duplicate = present
            for object in try await provider.list() { _ = try await provider.download(object) }
        }
        XCTAssertEqual(fields, Array(repeating: full, count: 9))
        XCTAssertEqual(reads, 5)
    }

    @MainActor func testCursorReplaysReplacementsValidatesPagesAndRecoversAfterExpiry() async throws {
        let provider = settingsProvider(), cipher = PollCipher()
        let journal = PollJournal()
        let history = try HistorySession(device: "local", journal: journal, cipher: cipher)
        var source = Replica(device: "peer")
        let operation = source.make(.title("original"), clipID: UUID())
        var conflicting = operation
        conflicting.change = .title("different")
        let name = OperationCodec.filename(operation.id)
        let bytes = try OperationCodec.encode(operation, cipher: cipher)
        let conflict = try OperationCodec.encode(conflicting, cipher: cipher)
        var media = bytes, starts = 0, lists = 0, reads = 0, cursors: [String] = []
        DriveHTTP.handler = { request in
            let url = try XCTUnwrap(request.url)
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let file = ["id": "same", "name": name, "version": "7", "sha256Checksum": CloudVault.identity(media)]
            switch url.lastPathComponent {
            case "startPageToken":
                starts += 1
                return (200, Data(#"{"startPageToken":"a"}"#.utf8))
            case "files":
                lists += 1
                return (200, try JSONSerialization.data(withJSONObject: ["files": [file]]))
            case "changes":
                XCTAssertEqual(query.first { $0.name == "spaces" }?.value, "appDataFolder")
                let cursor = try XCTUnwrap(query.first { $0.name == "pageToken" }?.value)
                cursors.append(cursor)
                switch cursor {
                case "a": return (200, Data(#"{"changes":[],"newStartPageToken":"b"}"#.utf8))
                case "b": return (200, Data(#"{"changes":[],"nextPageToken":"c"}"#.utf8))
                case "c":
                    return (200, try JSONSerialization.data(withJSONObject: [
                        "changes": [["fileId": "same", "file": file]], "newStartPageToken": "d"
                    ]))
                default: return (410, Data())
                }
            default:
                XCTAssertEqual(url.lastPathComponent, "same")
                reads += 1
                return (200, media)
            }
        }
        defer { DriveHTTP.handler = nil }
        _ = try await provider.list()
        lists = 0
        try provider.didPrepareKeys(peers: [])
        _ = try await history.synchronize(with: provider)
        _ = try await history.synchronize(with: provider)
        XCTAssertEqual([starts, lists, reads], [1, 1, 1])
        media = conflict
        do { _ = try await history.synchronize(with: provider); XCTFail("Replacement was trusted") }
        catch HistoryError.identityCollision {}
        XCTAssertEqual(journal.operations, [operation])
        XCTAssertEqual([starts, lists, reads], [1, 1, 2])
        media = bytes
        _ = try await history.synchronize(with: provider)
        XCTAssertEqual(cursors, ["a", "b", "c", "d"])
        XCTAssertEqual([starts, lists], [2, 2])
    }

    @MainActor func testDriveJournalPageAfterTwentyThousandRemainsReadable() async throws {
        let provider = settingsProvider()
        var pages = 0
        DriveHTTP.handler = { request in
            XCTAssertEqual(request.url?.lastPathComponent, "files")
            pages += 1
            let files = (0..<(pages == 21 ? 1 : 1000)).map { index in
                ["id": "\(pages)-\(index)", "name": OperationCodec.filename(UUID())]
            }
            var page: [String: Any] = ["files": files]
            if pages < 21 { page["nextPageToken"] = String(pages) }
            return (200, try JSONSerialization.data(withJSONObject: page))
        }
        defer { DriveHTTP.handler = nil }
        let objects = try await provider.list()
        XCTAssertEqual(objects.count, 20_001)
        XCTAssertEqual(pages, 21)
    }

    @MainActor func testSharedFolderStateIsRefreshedBeforePairing() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveHTTP.self]
        let folder = DriveLocation(folderID: "test-folder", name: "Test")
        let provider = GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false), location: folder,
                                           session: URLSession(configuration: config), tokenOverride: { "test" })
        var shared = false
        DriveHTTP.handler = { request in
            let url = try XCTUnwrap(request.url)
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "fields" }
            XCTAssertTrue(fields?.value?.contains("shared") == true)
            let response: [String: Any] = ["id": "test-folder", "name": "Test", "shared": shared,
                                           "mimeType": "application/vnd.google-apps.folder",
                                           "capabilities": ["canAddChildren": true]]
            return (200, try JSONSerialization.data(withJSONObject: response))
        }
        defer { DriveHTTP.handler = nil }
        for state in [false, true, false] {
            shared = state
            _ = try await provider.describeSelectedFolder()
            XCTAssertEqual(provider.sharedFolder, state)
        }
    }

    @MainActor func testRetiredPairingIsRemovedFromPublishedEnvelopes() async throws {
        let a = P256.KeyAgreement.PrivateKey(), b = P256.KeyAgreement.PrivateKey()
        let cloud = AccountCloud(), local = try Vault.randomKey()
        let recipient = CloudVault.identity(b.publicKey.rawRepresentation)
        func publishedRecipients() throws -> Set<String> {
            let bytes = try XCTUnwrap(cloud.keys[CloudVault.name(a.publicKey.rawRepresentation)])
            let record = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            return Set(try XCTUnwrap(record["envelopes"] as? [String: String]).keys)
        }
        _ = try await CloudVault.prepare(localKey: local, pairingKey: a, provider: cloud)
        _ = try await CloudVault.prepare(localKey: Vault.randomKey(), pairingKey: b, provider: cloud)
        _ = try await CloudVault.prepare(localKey: local, pairingKey: a, provider: cloud)
        XCTAssertTrue(try publishedRecipients().contains(recipient))
        cloud.keys.removeValue(forKey: CloudVault.name(b.publicKey.rawRepresentation))
        _ = try await CloudVault.prepare(localKey: local, pairingKey: a, provider: cloud)
        XCTAssertFalse(try publishedRecipients().contains(recipient))
    }

    @MainActor func testKeyVersionCacheAndAccountGeneration() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveHTTP.self]
        let auth = GoogleOAuth(loadSavedCredentials: false)
        let provider = GoogleDriveProvider(auth: auth, session: URLSession(configuration: config), tokenOverride: { "test" })
        let name = CloudVault.name(Data([1]))
        var version = "1", reads = 0
        DriveHTTP.handler = { request in
            if request.url?.lastPathComponent == "files" {
                let file = ["id": "key", "name": name, "version": version]
                return (200, try JSONSerialization.data(withJSONObject: ["files": [file]]))
            }
            reads += 1
            return (200, Data(version.utf8))
        }
        defer { DriveHTTP.handler = nil }
        func readKey() async throws {
            let objects = try await provider.listKeys()
            let bytes = try await provider.downloadKey(XCTUnwrap(objects.first))
            XCTAssertEqual(bytes, Data(version.utf8))
        }
        try await readKey()
        try await readKey()
        XCTAssertEqual(reads, 1)
        version = "2"
        try await readKey()
        XCTAssertEqual(reads, 2)
        auth.cancelSignIn()
        try await readKey()
        XCTAssertEqual(reads, 3)
    }

    @MainActor func testJournalAttachmentMediaUsesEncodedByteLimit() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveHTTP.self]
        let session = URLSession(configuration: config)
        let auth = GoogleOAuth(loadSavedCredentials: false)
        let provider = GoogleDriveProvider(auth: auth, session: session, tokenOverride: { "fixture" })
        let object = RemoteObject(id: "attachment", name: OperationCodec.filename(UUID()))
        let limit = OperationCodec.maximumBytes
        XCTAssertEqual(limit, 140_000_000)
        let body = Data([1])
        DriveHTTP.handler = { _ in (200, body) }
        defer { DriveHTTP.handler = nil; DriveHTTP.advertisedLength = nil }
        for size in [limit - 1, limit, limit + 1] {
            DriveHTTP.advertisedLength = size
            if size <= limit {
                let result = try await provider.download(object)
                XCTAssertEqual(result, body)
            } else {
                do {
                    _ = try await provider.download(object)
                    XCTFail("Drive accepted an oversized advertised journal item")
                } catch { XCTAssertEqual(error as? HistoryError, .oversizedRecord) }
            }
        }
    }

    @MainActor func testOnlyOversizedSuccessfulManifestMediaCanBeSkipped() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveHTTP.self]
        let session = URLSession(configuration: config)
        let auth = GoogleOAuth(loadSavedCredentials: false)
        let provider = GoogleDriveProvider(auth: auth, session: session, tokenOverride: { "fixture" })
        let name = ArchiveCloud.devicePrefix("home") + "1730000000000-" + UUID().uuidString + ".json"
        let manifest = RemoteObject(id: "manifest", name: name)
        var status = 200, calls = 0
        DriveHTTP.advertisedLength = CloudArchiveIndex.maximumManifestBytes + 1
        DriveHTTP.handler = { _ in calls += 1; return (status, Data()) }
        defer { DriveHTTP.handler = nil; DriveHTTP.advertisedLength = nil }
        do {
            _ = try await provider.archiveRead(manifest)
            XCTFail("An oversized successful manifest response must be classified")
        } catch ArchiveCloudReadError.oversizedManifest {}
        status = 403
        do {
            _ = try await provider.archiveRead(manifest)
            XCTFail("An oversized error response must halt the listing")
        } catch HistoryError.oversizedRecord {}
        let failingAuth = GoogleDriveProvider(auth: auth, session: session, tokenOverride: { throw HistoryError.oversizedRecord })
        do {
            _ = try await failingAuth.archiveRead(manifest)
            XCTFail("An authorization failure must halt the listing")
        } catch HistoryError.oversizedRecord {}
        XCTAssertEqual(calls, 2)
    }

    @MainActor private func settingsProvider() -> GoogleDriveProvider {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveHTTP.self]
        return GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false), session: URLSession(configuration: config),
                                   tokenOverride: { "test" })
    }

    @MainActor func testSettingsRetentionWaitsForCompletePagesAndRanksExactDeviceTimestamps() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); DriveHTTP.handler = nil }
        let data = try SettingsSnapshot(model: AppModel(testDirectory: root, pasteboard: isolatedPasteboard())).data()
        let prefix = "lenta-settings-v1-" + String(repeating: "a", count: 64) + "-"
        let provider = settingsProvider()
        for incomplete in [false, true] {
            var trace: [String] = []
            DriveHTTP.handler = { request in
                let url = try XCTUnwrap(request.url)
                switch request.httpMethod {
                case "POST":
                    trace.append("POST")
                    return (200, Data("{}".utf8))
                case "GET":
                    let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                    XCTAssertEqual(query.first { $0.name == "q" }?.value, "trashed = false and name contains '\(prefix)'")
                    XCTAssertEqual(query.first { $0.name == "fields" }?.value, "incompleteSearch,nextPageToken,files(id,name)")
                    XCTAssertEqual(query.first { $0.name == "spaces" }?.value, "appDataFolder")
                    if let token = query.first(where: { $0.name == "pageToken" })?.value {
                        trace.append("GET " + token)
                        XCTAssertEqual(token, "next")
                        if incomplete { return (200, Data("invalid".utf8)) }
                        let last = [["id": "seconds", "name": prefix + "12000000000.json"]]
                        return (200, try JSONSerialization.data(withJSONObject: ["files": last]))
                    }
                    trace.append("GET")
                    var rows = (0..<7).map { ["id": "copy\($0)", "name": prefix + String(1_700_000_000_000 + $0) + ".json"] }
                    rows += (0..<992).map { ["id": "foreign\($0)", "name": "other-" + prefix + "2000000000.json"] }
                    rows.append(["id": "malformed", "name": prefix + "999999999999x.json"])
                    return (200, try JSONSerialization.data(withJSONObject: ["files": rows, "nextPageToken": "next"]))
                case "DELETE":
                    trace.append("DELETE " + url.lastPathComponent)
                    return (204, Data())
                default:
                    XCTFail("Unexpected request"); return (400, Data())
                }
            }
            _ = try await provider.saveSettingsBackup(name: prefix + "12000000000.json", bytes: data, devicePrefix: prefix, deviceName: "Mac")
            XCTAssertEqual(trace, incomplete ? ["POST", "GET", "GET next"] : ["POST", "GET", "GET next", "DELETE copy0"])
        }
    }

    @MainActor func testRetentionKeepsTheJustUploadedSettingsAfterClockRollback() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root); DriveHTTP.handler = nil }
        let data = try SettingsSnapshot(model: AppModel(testDirectory: root, pasteboard: isolatedPasteboard())).data()
        let prefix = "lenta-settings-v1-" + String(repeating: "a", count: 64) + "-"
        let provider = settingsProvider()
        let uploaded = prefix + "1700000000000.json"
        var deletions: [String] = []
        var ambiguous = false
        DriveHTTP.handler = { request in
            switch request.httpMethod {
            case "POST":
                return (200, Data(#"{"id":"current"}"#.utf8))
            case "GET":
                var rows = (1...7).map { ["id": "future\($0)", "name": prefix + "180000000000\($0).json"] }
                rows.append(["id": "current", "name": uploaded])
                if ambiguous { rows.append(["id": "other", "name": uploaded]) }
                return (200, try JSONSerialization.data(withJSONObject: ["files": rows]))
            case "DELETE":
                deletions.append(try XCTUnwrap(request.url).lastPathComponent)
                return (204, Data())
            default:
                XCTFail("Unexpected request")
                return (400, Data())
            }
        }
        let outcome = try await provider.saveSettingsBackup(name: uploaded, bytes: data,
                                                            devicePrefix: prefix, deviceName: "Mac")
        XCTAssertEqual(outcome, .saved)
        XCTAssertEqual(deletions, ["future1"])
        ambiguous = true
        deletions.removeAll()
        let warning = try await provider.saveSettingsBackup(name: uploaded, bytes: data,
                                                            devicePrefix: prefix, deviceName: "Mac")
        XCTAssertEqual(warning, .savedWithCleanupWarning)
        XCTAssertTrue(deletions.isEmpty)
    }

    @MainActor func testSettingsBackupCommitControlsStatusAndAutomaticRetry() async throws {
        let defaults = UserDefaults.standard
        let oldLast = defaults.object(forKey: "settings.backup.last")
        let oldEnabled = defaults.object(forKey: "settings.backup.enabled")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            defaults.set(oldLast, forKey: "settings.backup.last")
            defaults.set(oldEnabled, forKey: "settings.backup.enabled")
            try? FileManager.default.removeItem(at: root)
            DriveHTTP.handler = nil
        }
        defaults.removeObject(forKey: "settings.backup.last")
        let model = AppModel(testDirectory: root, pasteboard: isolatedPasteboard())
        model.automaticSettingsBackups = true
        let provider = settingsProvider()
        var trace: [String] = []
        var rejectUpload = true
        DriveHTTP.handler = { request in
            let url = try XCTUnwrap(request.url)
            switch request.httpMethod {
            case "POST":
                trace.append("POST"); return (rejectUpload ? 503 : 200, Data("{}".utf8))
            case "GET":
                trace.append("GET")
                let fields = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                let filter = try XCTUnwrap(fields.first { $0.name == "q" }?.value)
                let prefix = try XCTUnwrap(filter.split(separator: "'").dropFirst().first)
                let files = (0..<10).map { ["id": "s\($0)", "name": prefix + String(1_700_000_000_000 + $0) + ".json"] }
                return (200, try JSONSerialization.data(withJSONObject: ["files": files]))
            case "DELETE":
                trace.append("DELETE " + url.lastPathComponent)
                return (url.lastPathComponent == "s1" ? 503 : 204, Data())
            default:
                XCTFail("Unexpected request"); return (400, Data())
            }
        }
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let committed = first.addingTimeInterval(3600)
        await model.saveSettingsBackupIfNeeded(to: provider, force: false, clock: { first })
        XCTAssertNil(model.lastSettingsBackup)
        XCTAssertNil(defaults.object(forKey: "settings.backup.last"))
        XCTAssertTrue(model.backupStatus.hasPrefix(L10n.tr("Не удалось сохранить копию настроек: ")))
        await model.saveSettingsBackupIfNeeded(to: provider, force: false, clock: { first.addingTimeInterval(3599) })
        XCTAssertEqual(trace, ["POST"])
        rejectUpload = false
        await model.saveSettingsBackupIfNeeded(to: provider, force: false, clock: { committed })
        let firstCommit = ["POST", "POST", "GET", "DELETE s2", "DELETE s1"]
        XCTAssertEqual(trace, firstCommit)
        XCTAssertEqual(model.lastSettingsBackup, committed)
        XCTAssertEqual(defaults.object(forKey: "settings.backup.last") as? Date, committed)
        XCTAssertEqual(model.backupStatus, L10n.tr("Резервная копия настроек сохранена на Google Drive.") + " " + L10n.tr("Не удалось завершить очистку старых копий."))
        await model.saveSettingsBackupIfNeeded(to: provider, force: false, clock: { committed.addingTimeInterval(86399) })
        XCTAssertEqual(trace, firstCommit)
        await model.saveSettingsBackupIfNeeded(to: provider, force: false, clock: { committed.addingTimeInterval(86400) })
        XCTAssertEqual(trace, firstCommit + ["POST", "GET", "DELETE s2", "DELETE s1"])
    }

    @MainActor func testThemeOnlyChangeUpdatesEncryptedCatalogAndCanBeReadOnNextSync() async throws {
        let device = "fixture"
        let name = "lenta-collections-v1-" + CloudVault.identity(Data(device.utf8)) + ".bin"
        let vault = try Vault(rawKey: Data(repeating: 3, count: 32))
        var bytes = try vault.seal(JSONEncoder().encode(CollectionCatalog()))
        var writes = 0
        DriveHTTP.handler = { request in
            let url = try XCTUnwrap(request.url)
            switch (request.httpMethod, url.path) {
            case ("GET", "/drive/v3/files"):
                let files = [["id": "catalog", "name": name, "version": String(writes + 1)],
                             ["id": "notes", "name": "lenta-collections-v1-notes.txt"]]
                return (200, try JSONSerialization.data(withJSONObject: ["files": files]))
            case ("GET", "/drive/v3/files/catalog"):
                return (200, bytes)
            case ("PATCH", "/upload/drive/v3/files/catalog"):
                if let data = request.httpBody {
                    bytes = data
                } else {
                    let stream = try XCTUnwrap(request.httpBodyStream)
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    bytes = Data()
                    while stream.hasBytesAvailable {
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        if count <= 0 { break }
                        bytes.append(contentsOf: buffer.prefix(count))
                    }
                }
                writes += 1
                return (200, Data("{}".utf8))
            default:
                XCTFail("Unexpected request to \(url.path)")
                return (404, Data())
            }
        }
        defer { DriveHTTP.handler = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveHTTP.self]
        let provider = GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false),
            session: URLSession(configuration: config), tokenOverride: { "test-token" })
        var changed = CollectionCatalog()
        try changed.setTheme(.cinnamonBun, device: device)
        _ = try await provider.synchronizeCollections(changed, device: device, cipher: vault)
        XCTAssertEqual(writes, 1)
        XCTAssertNil(bytes.range(of: Data("cinnamon-bun".utf8)))
        XCTAssertEqual(try JSONDecoder().decode(CollectionCatalog.self, from: vault.open(bytes)), changed)
        let restored = try await provider.synchronizeCollections(CollectionCatalog(), device: device, cipher: vault)
        XCTAssertEqual(restored.theme, .cinnamonBun)
        XCTAssertEqual(writes, 1)
    }

    @MainActor func testCollectionPollingReusesCiphertextUntilDriveVersionChanges() async throws {
        let device = "fixture"
        let name = "lenta-collections-v1-" + CloudVault.identity(Data(device.utf8)) + ".bin"
        let vault = try Vault(rawKey: Data(repeating: 1, count: 32))
        let otherVault = try Vault(rawKey: Data(repeating: 2, count: 32))
        var initial = CollectionCatalog()
        try initial.create("Work", device: device)
        var updated = initial
        try updated.remove("Work", device: device)
        try updated.create("Home", device: device)
        let initialBytes = try vault.seal(JSONEncoder().encode(initial))
        let updatedBytes = try vault.seal(JSONEncoder().encode(updated))
        var version = "9007199254740992"
        var ciphertext = initialBytes
        var listBodies: [Int] = [], mediaBodies: [Int] = []
        DriveHTTP.handler = { request in
            let url = try XCTUnwrap(request.url)
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(request.httpMethod, "GET")
            switch url.path {
            case "/drive/v3/files":
                XCTAssertEqual(query.first(where: { $0.name == "fields" })?.value, "nextPageToken,files(id,name,version)")
                let body = Data("{\"files\":[{\"id\":\"catalog\",\"name\":\"\(name)\",\"version\":\"\(version)\"}]}".utf8)
                listBodies.append(body.count)
                return (200, body)
            case "/drive/v3/files/catalog":
                XCTAssertEqual(query.first(where: { $0.name == "alt" })?.value, "media")
                mediaBodies.append(ciphertext.count)
                return (200, ciphertext)
            default:
                XCTFail("Unexpected Drive request: \(request)")
                return (404, Data())
            }
        }
        defer { DriveHTTP.handler = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveHTTP.self]
        let provider = GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false),
            session: URLSession(configuration: config), tokenOverride: { "test-token" })

        for _ in 0..<2 {
            let catalog = try await provider.synchronizeCollections(CollectionCatalog(), device: device, cipher: vault)
            XCTAssertEqual(catalog, initial)
        }
        XCTAssertEqual(listBodies.count, 2)
        XCTAssertEqual(mediaBodies, [initialBytes.count])

        version = "9007199254740993"
        ciphertext = updatedBytes
        let catalog = try await provider.synchronizeCollections(initial, device: device, cipher: vault)
        XCTAssertEqual(catalog, updated)
        XCTAssertEqual(listBodies.count, 3)
        XCTAssertEqual(mediaBodies, [initialBytes.count, updatedBytes.count])

        do {
            _ = try await provider.synchronizeCollections(CollectionCatalog(), device: device, cipher: otherVault)
            XCTFail("Cached ciphertext must be opened with the current key")
        } catch CryptoKitError.authenticationFailure {}
        XCTAssertEqual(listBodies.count, 4)
        XCTAssertEqual(mediaBodies, [initialBytes.count, updatedBytes.count])
        print("Drive collection fixture response bytes: list=\(listBodies), media=\(mediaBodies)")
    }

    @MainActor func testCollectionPollingDoesNotCacheWhenDriveVersionIsAbsent() async throws {
        let device = "fixture"
        let name = "lenta-collections-v1-" + CloudVault.identity(Data(device.utf8)) + ".bin"
        let vault = try Vault(rawKey: Data(repeating: 1, count: 32))
        var work = CollectionCatalog()
        try work.create("Work", device: device)
        var home = work
        try home.remove("Work", device: device)
        try home.create("Home", device: device)
        let workBytes = try vault.seal(JSONEncoder().encode(work))
        let homeBytes = try vault.seal(JSONEncoder().encode(home))
        var ciphertext = workBytes
        var mediaGETs = 0
        let previousHandler = DriveHTTP.handler
        defer { DriveHTTP.handler = previousHandler }
        DriveHTTP.handler = { request in
            let url = try XCTUnwrap(request.url)
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(request.httpMethod, "GET")
            switch url.path {
            case "/drive/v3/files":
                XCTAssertEqual(query.first(where: { $0.name == "fields" })?.value, "nextPageToken,files(id,name,version)")
                return (200, Data("{\"files\":[{\"id\":\"catalog\",\"name\":\"\(name)\"}]}".utf8))
            case "/drive/v3/files/catalog":
                XCTAssertEqual(query.first(where: { $0.name == "alt" })?.value, "media")
                mediaGETs += 1
                return (200, ciphertext)
            default:
                XCTFail("Unexpected Drive request: \(request)")
                return (404, Data())
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveHTTP.self]
        let provider = GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false),
            session: URLSession(configuration: config), tokenOverride: { "test-token" })

        let first = try await provider.synchronizeCollections(CollectionCatalog(), device: device, cipher: vault)
        XCTAssertEqual(first, work)
        ciphertext = homeBytes
        let second = try await provider.synchronizeCollections(first, device: device, cipher: vault)
        XCTAssertEqual(second, home)
        XCTAssertEqual(mediaGETs, 2)
    }

    @MainActor func test403ExplainsFolderPermissionWithoutSuggesting401OrLeakingServerText() async throws {
        var calls = 0
        DriveHTTP.handler = { _ in
            calls += 1
            return (403, Data(#"{"error":{"errors":[{"reason":"insufficientFilePermissions"}],"message":"private-file-id"}}"#.utf8))
        }
        defer { DriveHTTP.handler = nil }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [DriveHTTP.self]
        let provider = GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false), session: URLSession(configuration: config), tokenOverride: { "fixture" })
        do { _ = try await provider.list(); XCTFail("Access denial must surface") }
        catch let failure as GoogleDriveFailure {
            XCTAssertEqual(failure.reason, "insufficientFilePermissions")
            XCTAssertTrue(failure.localizedDescription.contains(L10n.tr("Нет доступа к файлу или выбранной папке. Проверьте права и повторно выберите эту папку в настройках синхронизации.")))
            XCTAssertFalse(failure.localizedDescription.contains("401"))
            XCTAssertFalse(failure.localizedDescription.contains("private-file-id"))
        } catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(calls, 1, "Permission failures must not be retried as rate limits")
    }
    @MainActor func testRepeatedDrivePageStopsEvenWhenPagesContainNoFiles() async throws {
        var calls = 0
        DriveHTTP.handler = { _ in
            calls += 1
            if calls > 2 { return (200, Data(#"{"files":[]}"#.utf8)) }
            return (200, Data(#"{"files":[],"nextPageToken":"again"}"#.utf8))
        }
        defer { DriveHTTP.handler = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveHTTP.self]
        let provider = GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false),
            session: URLSession(configuration: config), tokenOverride: { "test-token" })
        do {
            _ = try await provider.list()
            XCTFail("An incomplete inventory must not look like an empty history")
        } catch HistoryError.invalidOperation {}
        XCTAssertEqual(calls, 2)
    }

    @MainActor func testIncompleteDriveSearchNeverDefaultsToHiddenStorage() async throws {
        let provider = settingsProvider()
        DriveHTTP.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            let url = try XCTUnwrap(request.url)
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertTrue(query.contains { $0.name == "fields" && ($0.value ?? "").contains("incompleteSearch") })
            return (200, Data(#"{"files":[],"incompleteSearch":true}"#.utf8))
        }
        defer { DriveHTTP.handler = nil }
        do {
            _ = try await provider.routing()
            XCTFail("An incomplete listing cannot prove the account has no configured folder")
        } catch HistoryError.corruptRecord {}
    }

    @MainActor func testRoutingCreateReconcilesCommitted503AcrossPagesWithoutReplayingPost() async throws {
        let provider = settingsProvider()
        let target = DriveLocation(folderID: "chosen-folder", name: "Chosen")
        let name = "lenta-storage-v1.json"
        var committed = false, trace: [String] = []
        DriveHTTP.handler = { request in
            let url = try XCTUnwrap(request.url)
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            switch (request.httpMethod, url.path) {
            case ("POST", "/upload/drive/v3/files"):
                trace.append("POST")
                XCTAssertFalse(committed)
                XCTAssertEqual(query.first { $0.name == "uploadType" }?.value, "multipart")
                committed = true
                return (503, Data())
            case ("GET", "/drive/v3/files"):
                XCTAssertEqual(query.first { $0.name == "spaces" }?.value, "appDataFolder")
                XCTAssertEqual(query.first { $0.name == "q" }?.value, "trashed = false and name contains '\(name)'")
                if query.contains(where: { $0.name == "pageToken" && $0.value == "next" }) {
                    trace.append("next")
                    let rows = [["id": "pointer", "name": name]]
                    return (200, try JSONSerialization.data(withJSONObject: ["files": rows]))
                }
                trace.append("list")
                var page: [String: Any] = ["files": [["id": "other", "name": name + ".bak"]]]
                if committed { page["nextPageToken"] = "next" }
                return (200, try JSONSerialization.data(withJSONObject: page))
            case ("GET", "/drive/v3/files/pointer"):
                trace.append("media")
                XCTAssertEqual(query.first { $0.name == "alt" }?.value, "media")
                return (200, try JSONEncoder().encode(target))
            default:
                XCTFail("Unexpected routing request: \(request)")
                return (400, Data())
            }
        }
        defer { DriveHTTP.handler = nil }
        try await provider.saveRouting(target)
        XCTAssertEqual(trace, ["list", "POST", "list", "next", "media"])
    }

    @MainActor func testRoutingAmbiguousCreateRejectsMissingConflictingDuplicateAndInvalidPointers() async throws {
        let provider = settingsProvider()
        let target = DriveLocation(folderID: "chosen-folder", name: "Chosen")
        let different = DriveLocation(folderID: "other-folder", name: "Chosen")
        let renamed = DriveLocation(folderID: target.folderID, name: "Other")
        let invalid = DriveLocation(folderID: "bad/id", name: "Invalid")
        let cases: [(DriveLocation, [Data])] = [
            (.hidden, []),
            (target, [try JSONEncoder().encode(different)]),
            (target, [try JSONEncoder().encode(renamed)]),
            (target, [try JSONEncoder().encode(target), try JSONEncoder().encode(target)]),
            (target, [try JSONEncoder().encode(invalid)]),
            (target, [Data("invalid".utf8)]),
            (target, [Data(repeating: 32, count: 4097)])
        ]
        defer { DriveHTTP.handler = nil }
        for (requested, media) in cases {
            var trace: [String] = []
            DriveHTTP.handler = { request in
                let url = try XCTUnwrap(request.url)
                switch (request.httpMethod, url.path) {
                case ("POST", "/upload/drive/v3/files"):
                    trace.append("POST")
                    return (503, Data())
                case ("GET", "/drive/v3/files"):
                    let visible = !trace.isEmpty
                    trace.append("list")
                    let rows = media.indices.map { ["id": "pointer\($0)", "name": "lenta-storage-v1.json"] }
                    return (200, try JSONSerialization.data(withJSONObject: ["files": visible ? rows : []]))
                case ("GET", "/drive/v3/files/pointer0"):
                    trace.append("media")
                    return (200, try XCTUnwrap(media.first))
                default:
                    XCTFail("Reconciliation must not mutate another pointer: \(request)")
                    return (400, Data())
                }
            }
            do {
                try await provider.saveRouting(requested)
                XCTFail("A missing or conflicting pointer cannot confirm the write")
            } catch {}
            XCTAssertEqual(trace, ["list", "POST", "list"] + (media.count == 1 ? ["media"] : []))
        }
    }

    @MainActor func testRoutingKeepsExistingPointerUpdateAndDoesNotMaskPermissionFailure() async throws {
        let provider = settingsProvider()
        var existing = true, trace: [String] = []
        DriveHTTP.handler = { request in
            let url = try XCTUnwrap(request.url)
            trace.append(try XCTUnwrap(request.httpMethod))
            switch (request.httpMethod, url.path) {
            case ("GET", "/drive/v3/files"):
                let rows = existing ? [["id": "pointer", "name": "lenta-storage-v1.json"]] : []
                return (200, try JSONSerialization.data(withJSONObject: ["files": rows]))
            case ("PATCH", "/upload/drive/v3/files/pointer"):
                return (200, Data())
            case ("POST", "/upload/drive/v3/files"):
                return (403, Data())
            default:
                XCTFail("Unexpected routing request: \(request)")
                return (400, Data())
            }
        }
        defer { DriveHTTP.handler = nil }
        try await provider.saveRouting(.hidden)
        XCTAssertEqual(trace, ["GET", "PATCH"])
        existing = false
        trace.removeAll()
        do {
            try await provider.saveRouting(.hidden)
            XCTFail("Permission failure must surface")
        } catch is GoogleDriveFailure {}
        XCTAssertEqual(trace, ["GET", "POST"])
    }

    @MainActor func testMigrationListsDriveRevisionsAndRejectsAnUnversionedRecord() async throws {
        let name = OperationCodec.filename(UUID())
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveHTTP.self]
        let provider = GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false),
            session: URLSession(configuration: config), tokenOverride: { "fixture" })
        var version: String? = "9007199254740993"
        DriveHTTP.handler = { request in
            let url = try XCTUnwrap(request.url)
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(url.path, "/drive/v3/files")
            XCTAssertEqual(query.first { $0.name == "fields" }?.value, "incompleteSearch,nextPageToken,files(id,name,version)")
            var record = ["id": "fixture", "name": name]
            record["version"] = version
            return (200, try JSONSerialization.data(withJSONObject: ["files": [record]]))
        }
        defer { DriveHTTP.handler = nil }
        let records = try await provider.migrationObjects()
        XCTAssertEqual(records, [StorageObject(id: "fixture", name: name, version: "9007199254740993")])
        version = nil
        do {
            _ = try await provider.migrationObjects()
            XCTFail("A missing revision must stop switching storage")
        } catch HistoryError.invalidOperation {}
    }

    @MainActor func testMigrationDetectsAnAlreadyVerifiedVersionChangingDuringTheLastRead() async throws {
        for changeSource in [true, false] {
            let source = MigrationMemory(), target = MigrationMemory()
            source.files = ["a": Data([1]), "b": Data([2])]
            var changed = false
            target.beforeRead = { [weak source, weak target] object in
                guard object.name == "b", !changed else { return }
                changed = true
                (changeSource ? source : target)?.files["a"] = Data([3])
            }
            do {
                try await VerifiedStorageMigration.copy(from: source, to: target) { _, _ in }
                XCTFail("The earlier verified file changed before the copy returned")
            } catch is LentaError {}
            XCTAssertTrue(changed)
            XCTAssertEqual(source.files, ["a": Data([changeSource ? 3 : 1]), "b": Data([2])])
            XCTAssertEqual(target.files, ["a": Data([changeSource ? 1 : 3]), "b": Data([2])])
        }
    }

    @MainActor func testMigrationCopiesVerifiesAndPreservesSourceOnFailure() async throws {
        let source = MigrationMemory(), target = MigrationMemory()
        source.files = ["a": Data([1,2,3]), "b": Data([4,5])]
        var progress = 0
        try await VerifiedStorageMigration.copy(from: source, to: target) { completed, _ in progress = completed }
        XCTAssertEqual(progress, 2); XCTAssertEqual(source.files, target.files)
        try await VerifiedStorageMigration.copy(from: source, to: target) { _, _ in }
        XCTAssertEqual(target.writes, 2, "Retry skips verified files")
        let bad = MigrationMemory(); bad.corruptWrites = true
        do { try await VerifiedStorageMigration.copy(from: source, to: bad) { _, _ in }; XCTFail("Corruption must fail") } catch {}
        XCTAssertEqual(source.files["a"], Data([1,2,3]))
        let conflict = MigrationMemory(); conflict.files["a"] = Data([99])
        do { try await VerifiedStorageMigration.copy(from: source, to: conflict) { _, _ in }; XCTFail("Conflict must fail") } catch {}
        XCTAssertEqual(conflict.writes, 0); XCTAssertEqual(conflict.files["a"], Data([99]))
        let cancelled = MigrationMemory()
        do { try await VerifiedStorageMigration.copy(from: source, to: cancelled) { completed, _ in if completed == 1 { throw CancellationError() } }; XCTFail("Cancel must stop") } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(cancelled.writes, 1); XCTAssertEqual(source.files.count, 2)
    }
    @MainActor func testMigrationRejectsConcurrentReplacementAndDuplicateDestination() async throws {
        for replacedSource in [true, false] {
            let source = MigrationMemory(), target = MigrationMemory()
            source.files["journal"] = Data([1, 2, 3])
            let replacement = StorageObject(id: "other-drive-id", name: "journal", version: "1")
            if replacedSource {
                source.finalInventory = [replacement]
            } else {
                target.finalInventory = [StorageObject(id: "journal", name: "journal", version: "1"), replacement]
            }
            do {
                try await VerifiedStorageMigration.copy(from: source, to: target) { _, _ in }
                XCTFail("Concurrent inventory changes must prevent switching storage")
            } catch is LentaError {}
            XCTAssertEqual(source.files["journal"], Data([1, 2, 3]))
        }
    }

    @MainActor func testFolderRequestsAreScopedAndBackupRetentionDoesNotTouchOtherFiles() async throws {
        var queries: [URLRequest] = [], postedBodies: [Data] = []
        let prefix = "lenta-settings-v1-" + String(repeating: "a", count: 64) + "-"
        DriveHTTP.handler = { request in
            queries.append(request)
            if request.httpMethod == "DELETE" { return (204, Data()) }
            if request.httpMethod == "POST" {
                if let data = request.httpBody { postedBodies.append(data) }
                else if let stream = request.httpBodyStream {
                    stream.open(); defer { stream.close() }
                    var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(contentsOf: buffer.prefix(count)) }
                    postedBodies.append(data)
                }
                return (200, Data("{\"id\":\"new\"}".utf8))
            }
            let url = try XCTUnwrap(request.url)
            _ = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            if url.path.hasSuffix("/files") {
                let files = (0..<10).map { ["id": "backup\($0)", "name": prefix + "170000000000\($0).json"] } + [["id": "foreign", "name": "User-notes.json"]]
                return (200, try JSONSerialization.data(withJSONObject: ["files": files]))
            }
            return (404, Data())
        }
        defer { DriveHTTP.handler = nil }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [DriveHTTP.self]
        let provider = GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false), location: DriveLocation(folderID: "chosen-folder", name: "Chosen"), session: URLSession(configuration: config), tokenOverride: { "test" })
        _ = try await provider.list()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = try SettingsSnapshot(model: AppModel(testDirectory: root, pasteboard: isolatedPasteboard())).data()
        let outcome = try await provider.saveSettingsBackup(name: prefix + "1700000000009.json", bytes: snapshot, devicePrefix: prefix, deviceName: "Work Mac")
        XCTAssertEqual(outcome, .saved)
        let lists = queries.filter { $0.httpMethod == "GET" && $0.url?.path.hasSuffix("/files") == true }
        XCTAssertFalse(lists.isEmpty)
        for request in lists {
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            XCTAssertEqual(items.first(where: { $0.name == "spaces" })?.value, "drive")
            XCTAssertTrue(items.first(where: { $0.name == "q" })!.value!.contains("'chosen-folder' in parents"))
        }
        let deleted = queries.filter { $0.httpMethod == "DELETE" }
        XCTAssertEqual(deleted.count, 3); XCTAssertFalse(deleted.contains { $0.url!.path.contains("foreign") })
        XCTAssertTrue(String(decoding: try XCTUnwrap(postedBodies.first), as: UTF8.self).contains("chosen-folder"))
    }
}
private final class DriveHTTP: URLProtocol {
    static var advertisedLength: Int?
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.handler!(request)
            let headers = Self.advertisedLength.map { ["Content-Length": String($0)] }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

extension DriveStorageTests {
    @MainActor func testJournalDeltaKeepsOnlyFinalChangesAndInvalidatesAmbiguousGroups() async throws {
        let provider = settingsProvider()
        let original = ["id": "a", "name": OperationCodec.filename(UUID()), "version": "1"]
        let added = ["id": "b", "name": OperationCodec.filename(UUID()), "version": "2"]
        var duplicate = original
        duplicate["id"] = "copy"
        var responses: [[[String: Any]]] = [
            [["fileId": "b", "file": added], ["fileId": "b", "removed": true], ["fileId": "b", "file": added]],
            [],
            [["fileId": "copy", "file": duplicate]],
            [],
            [["fileId": "copy", "removed": true]],
            [],
            [["fileId": "a", "removed": true]]
        ]
        DriveHTTP.handler = { request in
            let url = try XCTUnwrap(request.url)
            switch url.lastPathComponent {
            case "startPageToken": return (200, Data(#"{"startPageToken":"start"}"#.utf8))
            case "files": return (200, try JSONSerialization.data(withJSONObject: ["files": [original]]))
            default:
                XCTAssertEqual(url.lastPathComponent, "changes")
                let changes = try XCTUnwrap(responses.first)
                responses.removeFirst()
                return (200, try JSONSerialization.data(withJSONObject: [
                    "changes": changes, "newStartPageToken": "token-\(responses.count)"
                ]))
            }
        }
        defer { DriveHTTP.handler = nil }
        _ = try await provider.list()
        try provider.didPrepareKeys(peers: [])
        let initial = try await provider.listJournal()
        let delta = try await provider.listJournal()
        XCTAssertNotNil(initial.snapshot)
        XCTAssertEqual(delta.base, initial.snapshot)
        XCTAssertEqual(delta.changes.map(\.id), ["b"])
        XCTAssertEqual(initial.objects.count, 1)
        XCTAssertEqual(delta.objects.count, 2)
        let idle = try await provider.listJournal()
        XCTAssertEqual(idle.base, delta.snapshot)
        XCTAssertTrue(idle.changes.isEmpty)
        let copies = try await provider.listJournal()
        XCTAssertNil(copies.base)
        XCTAssertEqual(copies.objects.count, 3)
        let repeated = try await provider.listJournal()
        XCTAssertNil(repeated.base)
        let resolved = try await provider.listJournal()
        XCTAssertNil(resolved.base)
        let stable = try await provider.listJournal()
        XCTAssertEqual(stable.base, resolved.snapshot)
        let removed = try await provider.listJournal()
        XCTAssertNil(removed.base)
        XCTAssertEqual(removed.objects.map(\.id), ["b"])
        XCTAssertTrue(responses.isEmpty)
    }
}
