import Foundation
import XCTest
import LentaCore
@testable import Lenta

private final class ProtectedDriveHTTP: URLProtocol {
    static var reply: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let handler = try XCTUnwrap(Self.reply)
            let (code, data) = try handler(request)
            var headers = [String:String]()
            if request.value(forHTTPHeaderField: "X-Upload-Content-Length") != nil {
                headers["Location"] = "https://www.googleapis.com/upload/drive/v3/files?upload_id=test"
            }
            if code == 308, let range = request.value(forHTTPHeaderField: "Content-Range"),
               let sent = range.split(separator: "/").first {
                headers["Range"] = "bytes=0-" + sent.split(separator: "-").last!
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: code,
                                                         httpVersion: nil, headerFields: headers))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class ProtectedDriveTransportTests: XCTestCase {
    private final class Server {
        struct Item {
            let id: String
            var name: String
            var bytes: Data
            var folder: String

            var metadata: [String: Any] {
                ["id": id, "name": name, "version": "1", "trashed": false, "size": String(bytes.count),
                 "parents": [folder], "spaces": [folder == "appDataFolder" ? "appDataFolder" : "drive"],
                 "sha256Checksum": CloudVault.identity(bytes)]
            }
        }

        var files: [String: Item] = [:]
        var posts = 0
        var uploadStatus = 200
        var incomplete = false
        var generated = 0
        var session: Item?
        var partRequests = 0
        var failPart = false

        func handle(_ request: URLRequest) throws -> (Int, Data) {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "www.googleapis.com")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func field(_ name: String) -> String? { query.first(where: { $0.name == name })?.value }
            func success(_ value: Any) throws -> (Int, Data) { (200, try JSONSerialization.data(withJSONObject: value)) }
            func requestData() throws -> Data {
                var body = request.httpBody ?? Data()
                if body.isEmpty {
                    let stream = try XCTUnwrap(request.httpBodyStream)
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    while true {
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        guard count > 0 else { break }
                        body.append(buffer, count: count)
                    }
                }
                return body
            }
            switch (request.httpMethod, url.path) {
            case ("PUT", "/upload/drive/v3/files"):
                partRequests += 1
                guard !failPart else { return (503, Data()) }
                let range = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Range"))
                let total = try XCTUnwrap(Int(try XCTUnwrap(range.split(separator: "/").last)))
                var item = try XCTUnwrap(session)
                item.bytes.append(try requestData())
                session = item
                if item.bytes.count < total { return (308, Data()) }
                XCTAssertEqual(item.bytes.count, total)
                files[item.id] = item
                return try success(["id": item.id])
            case ("GET", "/drive/v3/files/generateIds"):
                generated += 1
                return try success(["space": try XCTUnwrap(field("space")), "ids": ["item-\(generated)"]])
            case ("GET", "/drive/v3/files"):
                let filter = try XCTUnwrap(field("q"))
                let prefix = try XCTUnwrap(filter.split(separator: "'").dropFirst().first)
                let items = files.values.filter { $0.name.hasPrefix(prefix) }
                return try success(["files": items.map(\.metadata), "incompleteSearch": incomplete])
            case ("POST", "/upload/drive/v3/files"):
                posts += 1
                let body = try requestData()
                if field("uploadType") == "resumable" {
                    let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String:Any])
                    session = Item(id: try XCTUnwrap(metadata["id"] as? String),
                                   name: try XCTUnwrap(metadata["name"] as? String), bytes: Data(),
                                   folder: try XCTUnwrap((metadata["parents"] as? [String])?.first))
                    return (200, Data())
                }
                let type = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
                let boundary = try XCTUnwrap(type.components(separatedBy: "boundary=").last)
                let start = try XCTUnwrap(body.range(of: Data("\r\n\r\n".utf8))).upperBound
                let split = try XCTUnwrap(body.range(of: Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)))
                let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: body.subdata(in: start..<split.lowerBound)) as? [String: Any])
                let id = try XCTUnwrap(metadata["id"] as? String)
                let name = try XCTUnwrap(metadata["name"] as? String)
                let parent = try XCTUnwrap((metadata["parents"] as? [String])?.first)
                let trailer = Data("\r\n--\(boundary)--\r\n".utf8)
                let bytes = body.subdata(in: split.upperBound..<(body.count - trailer.count))
                files[id] = Item(id: id, name: name, bytes: bytes, folder: parent)
                return (uploadStatus, try JSONSerialization.data(withJSONObject: ["id": id]))
            default:
                guard request.httpMethod == "GET", let item = files[url.lastPathComponent] else { return (404, Data()) }
                if field("alt") == "media" { return (200, item.bytes) }
                return try success(item.metadata)
            }
        }
    }

    @MainActor private final class Client {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store: LocalSecretStore
        let auth: GoogleOAuth
        let drive: GoogleDriveProvider
        let trust: CloudTrustV2
        let gate: CloudPublicationGate
        var active = true

        init(group: UUID, device: String, location: DriveLocation = .hidden) throws {
            store = try LocalSecretStore(directory: root)
            _ = try store.historyKeys()
            auth = GoogleOAuth(loadSavedCredentials: false, secrets: store)
            try auth.completeAccountAuthorization(GoogleTokens(accessToken: "fixture", refreshToken: "fixture",
                expiresAt: Date().addingTimeInterval(3600)), accountID: "synthetic-group")
            let account = try XCTUnwrap(auth.revisionScope)
            trust = try CloudTrustV2(account: account, folder: location.folderID, store: store)
            _ = try trust.switchGroup(to: group, replacing: nil, historyDeviceID: device)
            gate = try auth.publicationGate()
            try gate.acknowledge(gate.blockLegacyWrites())
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [ProtectedDriveHTTP.self]
            drive = GoogleDriveProvider(auth: auth, location: location, session: URLSession(configuration: config), tokenOverride: { "fixture" })
        }

        func transport() throws -> ProtectedDriveTransport {
            try ProtectedDriveTransport(drive: drive, trust: trust, store: store, isEnabled: { self.active })
        }

        func advance() throws {
            let status = try trust.status()
            try gate.acknowledge(gate.blockWrites(through: status.generation - 1, scope: status.scope))
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    @MainActor private func pair(_ first: Client, _ second: Client) throws {
        let a = try first.trust.status().own, b = try second.trust.status().own
        let one = try first.trust.pairing(with: b), two = try second.trust.pairing(with: a)
        try first.trust.approve(b, request: two.request, confirmedFingerprint: one.fingerprint)
        try second.trust.approve(a, request: one.request, confirmedFingerprint: two.fingerprint)
        try first.advance()
        try second.advance()
    }

    @MainActor func testUnknownOutcomePersistsUntilExactRemoteReadAndDoesNotRetry() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let client = try Client(group: UUID(), device: "sender")
        let first = try client.transport()
        server.uploadStatus = 503
        let id = UUID(), payload = Data("synthetic".utf8)
        do {
            try await first.write(payload, id: id, kind: .settings)
            XCTFail("Accepted an ambiguous upload")
        } catch ProtectedDriveTransport.Failure.unconfirmed {}
        XCTAssertFalse(first.writersQuiesced)
        let restarted = try client.transport()
        do {
            try await restarted.write(payload, id: id, kind: .settings)
            XCTFail("Retried an ambiguous upload")
        } catch ProtectedDriveTransport.Failure.unconfirmed {}
        let stored = try XCTUnwrap(server.files.values.first)
        server.files[stored.id] = nil
        do { try await restarted.reconcile(); XCTFail("Missing record") } catch is GoogleDriveFailure {}
        server.files[stored.id] = stored
        server.files[stored.id]?.bytes.append(0)
        do { try await restarted.reconcile(); XCTFail("Wrong digest") } catch HistoryError.identityCollision {}
        server.files[stored.id] = stored
        try await restarted.reconcile()
        XCTAssertTrue(restarted.writersQuiesced)
        try await restarted.write(payload, id: id, kind: .settings)
        XCTAssertEqual(server.posts, 1)
    }

    @MainActor func testAuthenticatedSourceAndAppliedHistoryAcrossGenerations() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let group = UUID()
        let first = try Client(group: group, device: "a"), second = try Client(group: group, device: "b")
        let writer = try first.transport(), reader = try second.transport()
        let operation = HistoryOperation(clipID: UUID(), stamp: Stamp(counter: 1, device: "a"), change: .delete)
        let payload = try JSONEncoder().encode(operation)
        try await writer.write(payload, id: operation.id, kind: .history)
        try pair(first, second)
        let earlier = try await reader.list(.history)
        let unreadable = try await reader.readIfAddressed(XCTUnwrap(earlier.first))
        XCTAssertNil(unreadable)
        try await writer.write(payload, id: operation.id, kind: .history)
        let rows = try await reader.list(.history)
        let newer = try XCTUnwrap(rows.first { $0.generation == 2 })
        let received = try await reader.read(newer)
        XCTAssertEqual(payload, received)
        try reader.markApplied(newer)
        let restarted = try second.transport()
        let listed = try await restarted.list(.history)
        XCTAssertEqual(listed.count, 2)
        XCTAssertTrue(listed.allSatisfy(\.applied))
        let duplicate = try await reader.readIfAddressed(newer)
        XCTAssertNil(duplicate)
        var wrong = operation
        wrong.stamp = Stamp(counter: 2, device: "b")
        do {
            try await writer.write(JSONEncoder().encode(wrong), id: operation.id, kind: .history)
            XCTFail("Accepted the wrong history device")
        } catch HistoryError.identityCollision {}
        XCTAssertEqual(server.posts, 2)
    }

    @MainActor func testPublicDiscoveryRequiresAddressedProofAndPreservesAccountScope() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let group = UUID()
        let first = try Client(group: group, device: "a"), second = try Client(group: group, device: "b")
        let one = try first.transport(), two = try second.transport()
        try await one.advertise()
        let list = try await two.offers()
        let offer = try XCTUnwrap(list.first)
        XCTAssertNil(offer.request)
        let fingerprint = try await two.prove(to: offer.sender)
        let requests = try await one.offers()
        let proof = try XCTUnwrap(requests.first)
        XCTAssertEqual(proof.recipient, try first.trust.status().own.id)
        try first.trust.approve(proof.sender, request: XCTUnwrap(proof.request), confirmedFingerprint: fingerprint)
        XCTAssertEqual(try first.trust.status().trusted, [proof.sender])
        let scope = try XCTUnwrap(first.auth.revisionScope)
        let wrong = try CloudTrustV2(account: scope, folder: "different-folder", store: first.store)
        _ = try wrong.switchGroup(to: group, replacing: nil)
        XCTAssertThrowsError(try ProtectedDriveTransport(drive: first.drive, trust: wrong, store: first.store, isEnabled: { true }))
        try first.auth.disconnect()
        do { _ = try await one.offers(); XCTFail("Reused a signed-out account") } catch is CancellationError {}
    }

    @MainActor func testWrongNamespaceMissingPageAndDisabledTransportAreRejected() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let client = try Client(group: UUID(), device: "source")
        let transport = try client.transport()
        try await transport.write(Data("fixture".utf8), id: UUID(), kind: .settings)
        let item = try XCTUnwrap(server.files.values.first)
        XCTAssertFalse(GoogleDriveProvider.migrationName(item.name))
        server.files[item.id]?.bytes.append(0)
        do { _ = try await transport.list(.settings); XCTFail("Unverified own file") } catch HistoryError.identityCollision {}
        server.files[item.id] = item
        server.files[item.id]?.folder = "another"
        do { _ = try await transport.list(.settings); XCTFail("Changed namespace") } catch HistoryError.corruptRecord {}
        server.files[item.id] = item
        server.incomplete = true
        do { _ = try await transport.list(.settings); XCTFail("Partial list") } catch HistoryError.oversizedRecord {}
        client.active = false
        do { try await transport.advertise(); XCTFail("Disabled") } catch is CancellationError {}
        XCTAssertEqual(server.posts, 1)
    }

    @MainActor func testRevocationRequiresIndependentReceiptAndCutsAccessToNewArchive() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let group = UUID()
        let a = try Client(group: group, device: "a"), b = try Client(group: group, device: "b")
        let c = try Client(group: group, device: "c")
        try pair(a, b)
        try pair(a, c)
        try pair(b, c)
        let one = try a.transport(), two = try b.transport(), retired = try c.transport()
        let target = try c.trust.status().own
        let removal = try a.trust.removeHere(target) { one.writersQuiesced }
        try a.advance()
        try await one.write(removal.encoded, id: removal.operation, kind: .removal)
        XCTAssertEqual(try a.trust.coverage(of: removal, receipts: []).pending, [try b.trust.status().own])
        let rows = try await two.list(.removal)
        let data = try await two.read(XCTUnwrap(rows.first))
        let verified = try JSONDecoder().decode(CloudTrustV2.Removal.self, from: data)
        let receipt = try b.trust.acknowledge(verified, confirmedTarget: target) { two.writersQuiesced }
        try b.advance()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try await two.write(encoder.encode(receipt), id: verified.operation, kind: .receipt)
        let replies = try await one.list(.receipt)
        let answer = try await one.read(XCTUnwrap(replies.first))
        let confirmation = try JSONDecoder().decode(CloudTrustV2.Receipt.self, from: answer)
        XCTAssertTrue(try a.trust.coverage(of: removal, receipts: [confirmation]).pending.isEmpty)
        let id = UUID()
        try await two.write(Data("index".utf8), id: id, kind: .archiveIndex)
        try await two.write(Data("part".utf8), id: id, kind: .archivePart)
        let indexes = try await one.list(.archiveIndex)
        XCTAssertEqual(indexes.count, 1)
        let index = try await one.read(XCTUnwrap(indexes.first))
        XCTAssertEqual(index, Data("index".utf8))
        let parts = try await retired.list(.archivePart)
        let denied = try await retired.readIfAddressed(XCTUnwrap(parts.first))
        XCTAssertNil(denied)
    }

    @MainActor func testRelabelledGenerationFailsBeforeSkippingUnaddressedObject() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let group = UUID()
        let a = try Client(group: group, device: "a"), b = try Client(group: group, device: "b")
        let writer = try a.transport(), reader = try b.transport()
        let id = UUID()
        try await writer.write(Data("old".utf8), id: id, kind: .settings)
        try pair(a, b)
        let item = try XCTUnwrap(server.files.values.first)
        server.files[item.id]?.name = item.name.replacingOccurrences(of: "-1-" + id.uuidString, with: "-2-" + id.uuidString)
        let rows = try await reader.list(.settings)
        do {
            _ = try await reader.readIfAddressed(XCTUnwrap(rows.first))
            XCTFail("Suppressed a generation mismatch")
        } catch CloudTrustV2.Failure.unauthorized {}
    }

    @MainActor func testResumableArchiveHasContinuousFenceAndStopsOnUnknownChunk() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let client = try Client(group: UUID(), device: "a", location: DriveLocation(folderID: "test-folder", name: "test"))
        let transport = try client.transport()
        let bytes = Data(repeating: 17, count: 5_000_001)
        try await transport.write(bytes, id: UUID(), kind: .archivePart)
        let rows = try await transport.list(.archivePart)
        let restored = try await transport.read(XCTUnwrap(rows.first))
        XCTAssertEqual(restored, bytes)
        XCTAssertEqual(server.partRequests, 2)
        XCTAssertTrue(transport.writersQuiesced)
        server.failPart = true
        do {
            try await transport.write(bytes, id: UUID(), kind: .archivePart)
            XCTFail("Accepted an unconfirmed chunk")
        } catch ProtectedDriveTransport.Failure.unconfirmed {}
        XCTAssertEqual(server.posts, 2)
        XCTAssertEqual(server.partRequests, 3)
        XCTAssertFalse(transport.writersQuiesced)
        XCTAssertTrue(try client.gate.hasPendingWrite())
    }

    @MainActor func testRealGatePreservesOrdinaryLegacyRetriesButNeverForgetsUnknownWrite() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try LocalSecretStore(directory: root)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try store.historyKeys()
        let url = root.appendingPathComponent("fixture.json")
        try Data(#"{"installed":{"client_id":"test.apps.googleusercontent.com"}}"#.utf8).write(to: url)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProtectedDriveHTTP.self]
        let session = URLSession(configuration: config)
        let auth = GoogleOAuth(loadSavedCredentials: false, bundledClientURL: url, secrets: store, session: session)
        try auth.completeAccountAuthorization(GoogleTokens(accessToken: "fixture", refreshToken: "fixture",
            expiresAt: Date().addingTimeInterval(3600)), accountID: "original")
        let provider = GoogleDriveProvider(auth: auth, session: session)
        var posts = 0
        ProtectedDriveHTTP.reply = { request in
            if request.httpMethod == "POST" {
                posts += 1
                return (posts == 1 ? 503 : 200, Data())
            }
            return (200, Data(#"{"files":[]}"#.utf8))
        }
        defer { ProtectedDriveHTTP.reply = nil }
        let payload = SettingsSyncKey.marker + Data(repeating: 0, count: 32)
        func name(_ revision: UInt64) -> String {
            SettingsSyncKey(device: String(repeating: "a", count: 64), revision: revision).name
        }
        do {
            try await provider.writeSettingsSync(name: name(1), ciphertext: payload, isEnabled: { true })
            XCTFail("Unknown status was accepted")
        } catch is GoogleDriveFailure {}
        XCTAssertEqual(posts, 1)
        XCTAssertTrue(try auth.publicationGate().hasPendingWrite())
        try await provider.writeSettingsSync(name: name(2), ciphertext: payload, isEnabled: { true })
        XCTAssertEqual(posts, 2)
        let gate = try auth.publicationGate()
        XCTAssertTrue(try gate.hasPendingWrite())
        let fence = try gate.blockLegacyWrites()
        XCTAssertThrowsError(try gate.acknowledge(fence))
        do {
            try await provider.writeSettingsSync(name: name(3), ciphertext: payload, isEnabled: { true })
            XCTFail("The gate was closed")
        } catch CloudPublicationGate.Failure.blocked {}
        XCTAssertEqual(posts, 2)
    }

    @MainActor private final class InterruptedStore: SecretStore {
        enum Stop: Error { case beforeKeyCommit, afterKeyCommit, beforeDispatch }
        private let storage: LocalSecretStore
        private let stop: Stop
        init(_ storage: LocalSecretStore, stop: Stop) {
            self.storage = storage
            self.stop = stop
        }
        func get(_ account: String) throws -> Data? { try storage.get(account) }
        func set(_ bytes: Data, account: String) throws {
            if account.hasPrefix("cloud-trust-v2-"), stop == .beforeKeyCommit { throw stop }
            try storage.set(bytes, account: account)
            if account.hasPrefix("protected-pending-"), stop == .beforeDispatch { throw stop }
        }
        func remove(_ account: String) throws {
            if account.hasPrefix("protected-transition-"), stop == .afterKeyCommit { throw stop }
            try storage.remove(account)
        }
    }

    @MainActor private func connection(_ client: Client, interrupt: InterruptedStore.Stop? = nil) throws -> ProtectedCloudSync {
        let local = try LocalSecretStore(directory: client.root)
        let store: any SecretStore
        if let interrupt { store = InterruptedStore(local, stop: interrupt) }
        else { store = local }
        let account = try XCTUnwrap(client.auth.revisionScope)
        let trust = try CloudTrustV2(account: account, folder: nil, store: store)
        return try ProtectedCloudSync(drive: client.drive, trust: trust,
            gate: CloudPublicationGate(store: local, account: account), store: store, active: { client.active })
    }

    @MainActor func testCoordinatorPairsByDiscoveryAndResumesRevocationAcrossBothCommitBoundaries() async throws {
        for stop in [InterruptedStore.Stop.beforeKeyCommit, .afterKeyCommit] {
            let server = Server()
            ProtectedDriveHTTP.reply = server.handle
            defer { ProtectedDriveHTTP.reply = nil }
            let group = UUID()
            let a = try Client(group: group, device: "a"), b = try Client(group: group, device: "b")
            let c = try Client(group: group, device: "c")
            let one = try connection(a), two = try connection(b)
            _ = try await one.synchronizeControls()
            let offers = try await two.synchronizeControls()
            let advertisement = try XCTUnwrap(offers.candidates.first)
            XCTAssertNil(advertisement.request)
            try await two.prove(to: advertisement)
            let firstReview = try await one.synchronizeControls()
            let first = try XCTUnwrap(firstReview.candidates.first)
            XCTAssertNotNil(first.request)
            XCTAssertEqual(first.fingerprint, advertisement.fingerprint)
            try await one.approve(first)
            _ = try await one.synchronizeControls()
            let secondReview = try await two.synchronizeControls()
            let second = try XCTUnwrap(secondReview.candidates.first)
            XCTAssertNotNil(second.request)
            XCTAssertEqual(second.fingerprint, first.fingerprint)
            try await two.approve(second)
            try pair(a, c)
            try pair(b, c)
            let target = try c.trust.status().own
            let previous = try a.trust.status().generation
            do {
                try await connection(a, interrupt: stop).remove(target)
                XCTFail("Did not hit the requested persistence boundary")
            } catch let interruption as InterruptedStore.Stop { XCTAssertEqual(interruption, stop) }
            XCTAssertEqual(try a.trust.status().generation, previous + (stop == .beforeKeyCommit ? 0 : 1))
            let restarted = try connection(a)
            let pending = try await restarted.synchronizeControls()
            XCTAssertEqual(pending.pending, 1)
            XCTAssertEqual(pending.trusted, [try b.trust.status().own])
            XCTAssertEqual(try a.trust.status().generation, previous + 1)
            let operation = try XCTUnwrap(a.trust.issuedRemovals().first)
            try await restarted.remove(target)
            XCTAssertEqual(try a.trust.issuedRemovals(), [operation])
            _ = try await two.synchronizeControls()
            let confirmed = try await restarted.synchronizeControls()
            XCTAssertEqual(confirmed.pending, 0)
            XCTAssertEqual(confirmed.confirmed, 2)
            XCTAssertEqual(try b.trust.status().trusted, [try a.trust.status().own])
            let count = server.posts
            let replayed = try await connection(a).synchronizeControls()
            XCTAssertEqual(replayed.pending, 0)
            XCTAssertEqual(server.posts, count)
        }
    }

    @MainActor func testUnsubmittedReservationRecoversOnlyOnMetadata404AndEmptyGate() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let client = try Client(group: UUID(), device: "a")
        let coordinator = try connection(client, interrupt: .beforeDispatch)
        do {
            _ = try await coordinator.synchronizeControls()
            XCTFail("Did not reach the simulated crash before HTTP dispatch")
        } catch InterruptedStore.Stop.beforeDispatch {}
        XCTAssertEqual(server.posts, 0)
        XCTAssertFalse(try client.gate.hasPendingWrite())
        let transport = try client.transport()
        XCTAssertFalse(transport.writersQuiesced)
        ProtectedDriveHTTP.reply = { _ in (403, Data()) }
        do { try await transport.reconcile(); XCTFail("Ignored access failure") } catch is GoogleDriveFailure {}
        XCTAssertFalse(transport.writersQuiesced)
        ProtectedDriveHTTP.reply = server.handle
        try await transport.reconcile()
        XCTAssertTrue(transport.writersQuiesced)
        XCTAssertEqual(server.posts, 0)
        try await transport.advertise()
        XCTAssertEqual(server.posts, 1)
    }

    @MainActor private func history(_ client: Client) throws -> HistorySession {
        let cipher = try Vault(rawKey: client.store.historyKeys().journalKey)
        let journal = try EncryptedFileJournal(directory: client.root.appendingPathComponent("SyntheticJournal"), cipher: cipher)
        return try HistorySession(device: XCTUnwrap(client.trust.status().own.historyDeviceID), journal: journal, cipher: cipher)
    }

    @MainActor func testCoordinatorPreservesHistoryWithoutRelayingNewDataToRevokedPeer() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let group = UUID()
        let a = try Client(group: group, device: "a"), b = try Client(group: group, device: "b")
        let c = try Client(group: group, device: "c")
        try pair(a, b)
        try pair(a, c)
        try pair(b, c)
        let one = try connection(a), two = try connection(b), three = try connection(c)
        let outgoing = try history(a)
        let legacy = UUID(), imported = UUID(), old = UUID(), fresh = UUID(), reply = UUID()
        func content(_ text: String) -> ClipContent {
            ClipContent(kind: .text, text: text, source: "Fixture", deviceName: "Synthetic Mac", fingerprint: text)
        }
        try outgoing.change(.insert(content("before protected sync")), clipID: legacy)
        try one.seedHistory(at: outgoing.replica.clock)
        try two.seedHistory(at: 0)
        try three.seedHistory(at: 0)
        let archived = HistoryOperation(clipID: imported, stamp: Stamp(counter: 42, device: "a"),
                                        change: .insert(content("restored archive")))
        try a.store.set(try ProtectedCloudSync.encode(Set([archived.id])), account: ProtectedCloudSync.restoredHistoryKey)
        try outgoing.importOperations([archived])
        try outgoing.change(.insert(content("before revoke")), clipID: old)
        _ = try await one.synchronizeHistory(outgoing)
        let incoming = try await two.synchronizeHistory(history(b))
        XCTAssertEqual(incoming.downloaded, 1)
        XCTAssertEqual(incoming.uploaded, 0)
        _ = try await three.synchronizeHistory(history(c))
        try await one.remove(c.trust.status().own)
        _ = try await one.synchronizeControls()
        _ = try await two.synchronizeControls()
        let result = try await one.synchronizeControls()
        XCTAssertEqual(result.pending, 0)
        try outgoing.change(.insert(content("after")), clipID: fresh)
        _ = try await one.synchronizeHistory(outgoing)
        let local = try history(b)
        XCTAssertNotNil(local.replica.clips[old])
        try local.change(.insert(content("reply")), clipID: reply)
        let updated = try await connection(b).synchronizeHistory(local)
        XCTAssertEqual(updated.downloaded, 1)
        XCTAssertEqual(updated.uploaded, 1)
        XCTAssertNotNil(local.replica.clips[fresh])
        let repeated = try await connection(b).synchronizeHistory(history(b))
        XCTAssertEqual(repeated.downloaded, 0)
        XCTAssertEqual(repeated.uploaded, 0)
        let revoked = try history(c)
        let denied = try await three.synchronizeHistory(revoked)
        XCTAssertEqual(denied.downloaded, 0)
        XCTAssertNotNil(revoked.replica.clips[old])
        XCTAssertNil(revoked.replica.clips[fresh])
        XCTAssertNil(revoked.replica.clips[reply])
        XCTAssertNil(revoked.replica.clips[legacy])
        XCTAssertNil(revoked.replica.clips[imported])
    }
}
