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
        var reservationCounts: [Int] = []
        var session: Item?
        var partRequests = 0
        var failPart = false
        var fullRangeWithoutCommit = false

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
                if fullRangeWithoutCommit { return (308, Data()) }
                files[item.id] = item
                return try success(["id": item.id])
            case ("GET", "/drive/v3/files/generateIds"):
                let count = try XCTUnwrap(field("count").flatMap(Int.init))
                guard (1...20).contains(count) else { return (400, Data()) }
                reservationCounts.append(count)
                let ids = (1...count).map { "item-\(generated + $0)" }
                generated += count
                return try success(["space": try XCTUnwrap(field("space")), "ids": ids])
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

        init(group: UUID?, device: String, location: DriveLocation = .hidden) throws {
            store = try LocalSecretStore(directory: root)
            _ = try store.historyKeys()
            auth = GoogleOAuth(loadSavedCredentials: false, secrets: store)
            try auth.completeAccountAuthorization(GoogleTokens(accessToken: "fixture", refreshToken: "fixture",
                expiresAt: Date().addingTimeInterval(3600)), accountID: "synthetic-group")
            let account = try XCTUnwrap(auth.revisionScope)
            trust = try CloudTrustV2(account: account, folder: location.folderID, store: store)
            gate = try auth.publicationGate()
            if let group {
                _ = try trust.switchGroup(to: group, replacing: nil, historyDeviceID: device)
                try gate.acknowledge(gate.blockLegacyWrites())
            }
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

    @MainActor func testDiscoveryCountsOnlyVisibleScopesAndReadsOnlyAdvertisements() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let reader = try Client(group: nil, device: "reader")
        let first = try Client(group: UUID(), device: "a")
        let second = try Client(group: UUID(), device: "b")
        try await first.transport().advertise()
        let ad = try XCTUnwrap(server.files.values.first)
        try await second.transport().advertise()
        let other = try XCTUnwrap(server.files.values.first(where: { $0.id != ad.id }))
        let prefix = try first.trust.status().prefix
        let history = Server.Item(id: "history", name: ad.name.replacingOccurrences(of: prefix + "pairing-",
            with: prefix + "history-"), bytes: Data(repeating: 1, count: 410_000), folder: ad.folder)
        let addressed = Server.Item(id: "proof", name: String(ad.name.dropLast(40)) + UUID().uuidString + ".bin",
                                    bytes: Data([1]), folder: ad.folder)
        let newer = Server.Item(id: "newer", name: String(ad.name.dropLast(43)) + "-2-" + ad.name.suffix(40),
                                bytes: ad.bytes, folder: ad.folder)
        var reads = Set<String>()
        ProtectedDriveHTTP.reply = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if let id = request.url?.lastPathComponent, id != "files" { reads.insert(id) }
            return try server.handle(request)
        }
        server.files = [:]
        let empty = try await ProtectedDriveTransport.discover(drive: reader.drive) { true }
        XCTAssertEqual(empty, .init(advertisedScopes: 0, otherScopes: 0))
        server.files = [history.id: history, addressed.id: addressed]
        let traces = try await ProtectedDriveTransport.discover(drive: reader.drive) { true }
        XCTAssertEqual(traces, .init(advertisedScopes: 0, otherScopes: 1))
        XCTAssertTrue(reads.isEmpty)
        server.files[ad.id] = ad
        server.files[newer.id] = newer
        let one = try await ProtectedDriveTransport.discover(drive: reader.drive) { true }
        XCTAssertEqual(one, .init(advertisedScopes: 1, otherScopes: 0))
        server.files[other.id] = other
        let many = try await ProtectedDriveTransport.discover(drive: reader.drive) { true }
        XCTAssertEqual(many, .init(advertisedScopes: 2, otherScopes: 0))
        XCTAssertEqual(reads, [ad.id, newer.id, other.id])
        XCTAssertNil(try reader.trust.currentStatus())
        XCTAssertFalse(try ProtectedCloudSync.activationPending(trust: reader.trust, store: reader.store))
        try reader.gate.finish(reader.gate.beginLegacyWrite(), statusCode: 201)
    }

    @MainActor func testDiscoveryRejectsForeignParentBadPresenceAndCandidateOverflow() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let folder = DriveLocation(folderID: "test-folder", name: "test")
        let reader = try Client(group: nil, device: "reader", location: folder)
        let source = try Client(group: UUID(), device: "a", location: folder)
        try await source.transport().advertise()
        let ad = try XCTUnwrap(server.files.values.first)
        server.files[ad.id]?.folder = "another-folder"
        do {
            _ = try await ProtectedDriveTransport.discover(drive: reader.drive) { true }
            XCTFail("Accepted an object from a different parent")
        } catch HistoryError.corruptRecord {}
        server.files[ad.id] = ad
        server.files[ad.id]?.bytes = Data("{}".utf8)
        do {
            _ = try await ProtectedDriveTransport.discover(drive: reader.drive) { true }
            XCTFail("Accepted a malformed offer")
        } catch is DecodingError {}
        server.files = [:]
        for n in 1...129 {
            let item = Server.Item(id: "ad-\(n)", name: String(ad.name.dropLast(43)) + "-\(n)-" + ad.name.suffix(40),
                                   bytes: ad.bytes, folder: ad.folder)
            server.files[item.id] = item
        }
        ProtectedDriveHTTP.reply = { request in
            XCTAssertEqual(request.url?.lastPathComponent, "files")
            return try server.handle(request)
        }
        do {
            _ = try await ProtectedDriveTransport.discover(drive: reader.drive) { true }
            XCTFail("Exceeded the advertisement download budget")
        } catch HistoryError.oversizedRecord {}
    }

    @MainActor func testDiscoveryFailsClosedOnIncompleteSearchAndPageBudget() async throws {
        let reader = try Client(group: nil, device: "reader")
        defer { ProtectedDriveHTTP.reply = nil }
        for page in [#"{"files":[]}"#, #"{"files":[],"incompleteSearch":true}"#] {
            ProtectedDriveHTTP.reply = { _ in (200, Data(page.utf8)) }
            do {
                _ = try await ProtectedDriveTransport.discover(drive: reader.drive) { true }
                XCTFail("Reported an empty result without a complete listing")
            } catch HistoryError.oversizedRecord {}
        }
        var requests = 0
        ProtectedDriveHTTP.reply = { _ in
            requests += 1
            return (200, try JSONSerialization.data(withJSONObject: [
                "files": [], "incompleteSearch": false, "nextPageToken": String(requests)
            ]))
        }
        do {
            _ = try await ProtectedDriveTransport.discover(drive: reader.drive) { true }
            XCTFail("Unbounded pagination")
        } catch HistoryError.oversizedRecord {}
        XCTAssertEqual(requests, 64)
        do {
            _ = try await ProtectedDriveTransport.discover(drive: reader.drive) { false }
            XCTFail("Inactive authorization")
        } catch is CancellationError {}
        XCTAssertEqual(requests, 64)
    }

    @MainActor private func pairing(_ client: Client, now: @escaping () -> Date = Date.init) throws -> ProtectedPairing {
        try ProtectedPairing(drive: client.drive, trust: client.trust, store: client.store, now: now,
                             isEnabled: { client.active })
    }

    @MainActor func testEnrollmentNeedsTwoExplicitApprovalsAndPreservesExistingPeers() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let group = UUID()
        let a = try Client(group: group, device: "a")
        let b = try Client(group: nil, device: "b")
        let c = try Client(group: group, device: "c")
        try pair(a, c)
        let before = try a.trust.status()
        let host = try pairing(a), guest = try pairing(b)
        let invitation = try await host.open()
        let reopened = try await pairing(a).open()
        XCTAssertEqual(invitation, reopened)
        let visible = try await guest.invitations()
        XCTAssertEqual(visible, [invitation])
        let requested = try await guest.request(invitation, device: "b")
        let resumed = try await pairing(b).request(invitation, device: "b")
        XCTAssertEqual(requested, resumed)
        XCTAssertEqual(server.posts, 2)
        let requests = try await host.requests(invitation)
        let incoming = try XCTUnwrap(requests.first)
        XCTAssertEqual(incoming.id, requested.id)
        XCTAssertEqual(incoming.fingerprint, requested.fingerprint)
        XCTAssertEqual(try a.trust.status().trusted, before.trusted)
        let early = try await guest.accept(requested, device: "b", clock: 10, preferences: baseline())
        XCTAssertFalse(early)
        XCTAssertNil(try b.trust.currentStatus())
        try b.gate.finish(b.gate.beginLegacyWrite(), statusCode: 201)
        try await host.approve(incoming)
        try await pairing(a).approve(incoming)
        XCTAssertEqual(server.posts, 3)
        let ready = try await guest.isApproved(requested)
        XCTAssertTrue(ready)
        XCTAssertNil(try b.trust.currentStatus())
        let done = try await pairing(b).accept(requested, device: "b", clock: 12, preferences: baseline())
        XCTAssertTrue(done)
        XCTAssertThrowsError(try b.gate.beginLegacyWrite())
        let joined = try b.trust.status()
        XCTAssertEqual(joined.group, group)
        XCTAssertEqual(joined.own, incoming.device)
        XCTAssertEqual(joined.trusted, [before.own])
        XCTAssertEqual(try c.trust.status().trusted, [before.own])
        XCTAssertEqual(try a.trust.status().own, before.own)
        XCTAssertEqual(try a.trust.status().trusted, before.trusted + [joined.own])
        XCTAssertEqual(try a.trust.status().generation, before.generation + 1)
        let cutoff = try XCTUnwrap(b.store.get("protected-history-start-" + joined.scope))
        XCTAssertEqual(try JSONDecoder().decode(UInt64.self, from: cutoff), 12)
        try await b.transport().advertise()
        do {
            _ = try await guest.accept(requested, device: "b", clock: 24, preferences: baseline())
            XCTFail("Replayed accepted enrollment")
        } catch CloudTrustV2.Failure.stale {}
    }

    @MainActor func testEnrollmentRenewsExpiredApprovalOnlyForExactStagedKeys() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        var time = Date(timeIntervalSince1970: 1_800_000_000)
        let group = UUID()
        let a = try Client(group: group, device: "a")
        let b = try Client(group: nil, device: "b")
        let host = try pairing(a) { time }, guest = try pairing(b) { time }
        let first = try await host.open()
        let expired = try await guest.request(first, device: "b")
        let firstRequests = try await host.requests(first)
        let approved = try XCTUnwrap(firstRequests.first)
        try await host.approve(approved)
        let issuerProfile = try XCTUnwrap(a.store.get(a.trust.name))
        time.addTimeInterval(601)
        do {
            _ = try await guest.accept(expired, device: "b", clock: 10, preferences: baseline())
            XCTFail("Accepted the expired grant")
        } catch CloudTrustV2.Failure.stale {}
        XCTAssertNil(try b.trust.currentStatus())

        let retry = try pairing(b) { time }
        let next = try await host.open()
        let fresh = try await retry.request(next, device: "b")
        let pending = try await retry.isApproved(fresh)
        XCTAssertFalse(pending)
        let secondRequests = try await host.requests(next)
        let incoming = try XCTUnwrap(secondRequests.first)
        XCTAssertEqual(incoming.device, approved.device)
        XCTAssertNotEqual(fresh.id, expired.id)
        XCTAssertNotEqual(fresh.fingerprint, expired.fingerprint)
        XCTAssertEqual(fresh.fingerprint, incoming.fingerprint)
        XCTAssertThrowsError(try a.trust.enrollmentPairing(with: incoming.device, request: Data()))
        let different = try Client(group: group, device: "b")
        let otherKeys = try different.trust.status().own
        let otherProof = try different.trust.pairing(with: a.trust.status().own)
        XCTAssertThrowsError(try a.trust.enrollmentPairing(with: otherKeys, request: otherProof.request))
        try await host.approve(incoming)
        try await host.approve(incoming)
        XCTAssertEqual(server.posts, 6)
        XCTAssertEqual(try a.store.get(a.trust.name), issuerProfile)
        let complete = try await retry.accept(fresh, device: "b", clock: 22, preferences: baseline())
        XCTAssertTrue(complete)
        XCTAssertEqual(try b.trust.status().own, approved.device)
        XCTAssertEqual(try b.trust.status().trusted, [try a.trust.status().own])
        XCTAssertThrowsError(try b.gate.beginLegacyWrite())
        try await a.transport().advertise()
        _ = try a.trust.removeHere(approved.device, writersQuiesced: { try !a.gate.hasPendingWrite() })
        XCTAssertThrowsError(try a.trust.enrollmentPairing(with: approved.device, request: Data())) {
            XCTAssertEqual($0 as? CloudTrustV2.Failure, .duplicate)
        }
    }

    @MainActor func testEnrollmentSingleRecipientExpiryAndGenerationBarriers() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        var time = Date(timeIntervalSince1970: 1_800_000_000)
        let a = try Client(group: UUID(), device: "a")
        let b = try Client(group: nil, device: "b")
        let c = try Client(group: nil, device: "c")
        let host = try pairing(a) { time }, guest = try pairing(b) { time }, other = try pairing(c) { time }
        let invitation = try await host.open()
        let bReview = try await guest.request(invitation, device: "b")
        let cReview = try await other.request(invitation, device: "c")
        let reviews = try await host.requests(invitation)
        let bApproval = try XCTUnwrap(reviews.first { $0.id == bReview.id })
        let cApproval = try XCTUnwrap(reviews.first { $0.id == cReview.id })
        try await host.approve(bApproval)
        do {
            try await host.approve(cApproval)
            XCTFail("Reused invitation with another recipient")
        } catch CloudTrustV2.Failure.stale {}
        let wrong = try await other.isApproved(cReview)
        XCTAssertFalse(wrong)
        let next = try await host.open()
        _ = try a.trust.rotate()
        try a.advance()
        try await a.transport().advertise()
        do {
            _ = try await guest.isApproved(bReview)
            XCTFail("Accepted an approval superseded by a newer generation")
        } catch CloudTrustV2.Failure.stale {}
        do {
            _ = try await host.requests(next)
            XCTFail("Accepted an old issuer generation")
        } catch CloudTrustV2.Failure.stale {}
        time.addTimeInterval(600)
        let expired = try await guest.invitations()
        XCTAssertTrue(expired.isEmpty)
        do {
            _ = try await guest.accept(bReview, device: "b", clock: 1, preferences: baseline())
            XCTFail("Activated after expiry")
        } catch CloudTrustV2.Failure.stale {}
        XCTAssertNil(try b.trust.currentStatus())
        XCTAssertNil(try c.trust.currentStatus())
    }

    @MainActor func testEnrollmentRejectsForeignScopeOrInvalidSignatureAndReconcilesUncertainRequest() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let a = try Client(group: UUID(), device: "a")
        let b = try Client(group: nil, device: "b")
        let folder = try Client(group: nil, device: "folder", location: DriveLocation(folderID: "test-folder", name: "test"))
        XCTAssertThrowsError(try pairing(folder))
        let different = try CloudTrustV2(account: "other", folder: nil, store: b.store)
        XCTAssertThrowsError(try ProtectedPairing(drive: b.drive, trust: different, store: b.store, isEnabled: { true }))
        let host = try pairing(a), guest = try pairing(b)
        let invitation = try await host.open()
        let original = try XCTUnwrap(server.files.values.first)
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: original.bytes) as? [String: Any])
        record["signature"] = Data(repeating: 0, count: 64).base64EncodedString()
        server.files[original.id]?.bytes = try JSONSerialization.data(withJSONObject: record)
        do {
            _ = try await guest.invitations()
            XCTFail("Accepted an invalid invitation signature")
        } catch CloudTrustV2.Failure.invalid {}
        server.files[original.id] = original
        server.uploadStatus = 503
        do {
            _ = try await guest.request(invitation, device: "b")
            XCTFail("Assumed a successful request")
        } catch ProtectedDriveTransport.Failure.unconfirmed {}
        XCTAssertTrue(try b.gate.hasPendingWrite())
        server.uploadStatus = 200
        let request = try await pairing(b).request(invitation, device: "b")
        XCTAssertFalse(try b.gate.hasPendingWrite())
        XCTAssertEqual(server.posts, 2)
        let requests = try await host.requests(invitation)
        try await host.approve(XCTUnwrap(requests.first))
        let grant = try XCTUnwrap(server.files.values.first { $0.name.hasPrefix("lenta-v2-enroll-grant-") })
        record = try XCTUnwrap(JSONSerialization.jsonObject(with: grant.bytes) as? [String: Any])
        record["signature"] = Data(repeating: 0, count: 64).base64EncodedString()
        server.files[grant.id]?.bytes = try JSONSerialization.data(withJSONObject: record)
        do {
            _ = try await guest.accept(request, device: "b", clock: 1, preferences: baseline())
            XCTFail("Accepted an invalid approval signature")
        } catch CloudTrustV2.Failure.invalid {}
        b.active = false
        do {
            _ = try await guest.isApproved(request)
            XCTFail("Used a stale authorization")
        } catch is CancellationError {}
        XCTAssertNil(try b.trust.currentStatus())
        try b.gate.finish(b.gate.beginLegacyWrite(), statusCode: 201)
    }

    @MainActor func testJoinPreviewRequiresMatchingAdvertisementWithoutActivating() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let group = UUID()
        let creator = try Client(group: group, device: "creator")
        let reader = try Client(group: nil, device: "reader")
        let other = try Client(group: nil, device: "other", location: DriveLocation(folderID: "test-folder", name: "test"))
        let empty = try await ProtectedDriveTransport.hasAdvertisement(group: group, drive: reader.drive) { true }
        XCTAssertFalse(empty)
        try await creator.transport().advertise()
        let posts = server.posts
        let wrong = try await ProtectedDriveTransport.hasAdvertisement(group: UUID(), drive: reader.drive) { true }
        let elsewhere = try await ProtectedDriveTransport.hasAdvertisement(group: group, drive: other.drive) { true }
        let found = try await ProtectedDriveTransport.hasAdvertisement(group: group, drive: reader.drive) { true }
        XCTAssertFalse(wrong)
        XCTAssertFalse(elsewhere)
        XCTAssertTrue(found)
        let id = try XCTUnwrap(server.files.keys.first)
        server.files[id]?.bytes = Data("{}".utf8)
        do {
            _ = try await ProtectedDriveTransport.hasAdvertisement(group: group, drive: reader.drive) { true }
            XCTFail("Accepted invalid presence")
        } catch is DecodingError {}
        XCTAssertEqual(server.posts, posts)
        XCTAssertNil(try reader.trust.currentStatus())
        XCTAssertFalse(try ProtectedCloudSync.activationPending(trust: reader.trust, store: reader.store))
        try reader.gate.finish(reader.gate.beginLegacyWrite(), statusCode: 201)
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

    private func baseline() throws -> SharedPreferences {
        let json = """
        {"theme":"system","interfaceLanguage":"system","panelPercent":35,"sidebarWidth":200,
        "sidebarCollapsed":false,"hotCorner":"off","cornerDelay":200,"cornerOption":false,
        "mouseReverse":false,"mouseSmooth":true,"mouseResponse":0.1,"mouseSpeed":1,
        "mouseMinimumStep":0,"mouseExcluded":"legacy.mouse","excludedApps":"legacy.app",
        "shortcuts":{},"keepDuplicates":false,"collectionsByName":false,"automaticUpdates":true}
        """
        return try JSONDecoder().decode(SharedPreferences.self, from: Data(json.utf8))
    }

    @MainActor private final class ActivationStore: SecretStore {
        enum Stop: Error { case intent, profile, history, settings, cleanup }
        let storage: LocalSecretStore
        let stop: Stop
        init(_ storage: LocalSecretStore, stop: Stop) {
            self.storage = storage
            self.stop = stop
        }
        func get(_ account: String) throws -> Data? { try storage.get(account) }
        func set(_ bytes: Data, account: String) throws {
            try storage.set(bytes, account: account)
            if (stop == .intent && account.hasPrefix("activating-")) ||
                (stop == .profile && account.hasPrefix("cloud-trust-v2-")) ||
                (stop == .history && account.hasPrefix("protected-history-start-")) ||
                (stop == .settings && account.hasPrefix("protected-preferences-")) { throw stop }
        }
        func remove(_ account: String) throws {
            if stop == .cleanup && account.hasPrefix("activating-") { throw stop }
            try storage.remove(account)
        }
    }

    @MainActor func testActivationRestartsWithOriginalHistoryAndPreferencesAtEveryBoundary() async throws {
        for stop in [ActivationStore.Stop.intent, .profile, .history, .settings, .cleanup] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let local = try LocalSecretStore(directory: root)
            let interrupted = ActivationStore(local, stop: stop)
            let group = UUID()
            let trust = try CloudTrustV2(account: "test", folder: nil, store: interrupted)
            let gate = try CloudPublicationGate(store: local, account: "test")
            let initial = try baseline()
            XCTAssertThrowsError(try ProtectedCloudSync.activate(trust: trust, gate: gate, store: interrupted,
                group: group, device: "mac", clock: 10, preferences: initial)) {
                XCTAssertEqual($0 as? ActivationStore.Stop, stop)
            }
            let disk = try LocalSecretStore(directory: root)
            let next = try CloudTrustV2(account: "test", folder: nil, store: disk)
            let previous = try next.currentStatus()
            let recovered = try CloudPublicationGate(store: disk, account: "test")
            var edited = initial
            edited.sidebarWidth += 10
            XCTAssertTrue(try ProtectedCloudSync.activationPending(trust: next, store: disk))
            XCTAssertThrowsError(try ProtectedCloudSync.activate(trust: next, gate: recovered, store: disk,
                group: UUID(), device: "mac", clock: 17, preferences: edited))
            XCTAssertThrowsError(try ProtectedCloudSync.activate(trust: next, gate: recovered, store: disk,
                group: nil, device: "other", clock: 17, preferences: edited))
            try ProtectedCloudSync.activate(trust: next, gate: recovered, store: disk,
                group: nil, device: "mac", clock: 17, preferences: edited)
            XCTAssertFalse(try ProtectedCloudSync.activationPending(trust: next, store: disk))
            XCTAssertThrowsError(try gate.beginLegacyWrite())
            let status = try next.status()
            XCTAssertEqual(status.group, group)
            if let previous { XCTAssertEqual(previous.own, status.own) }
            let clock = try XCTUnwrap(disk.get("protected-history-start-" + status.scope))
            XCTAssertEqual(try JSONDecoder().decode(UInt64.self, from: clock), 10)
            let settings = try XCTUnwrap(disk.get("protected-preferences-" + status.scope))
            var state = try JSONDecoder().decode(ProtectedPreferenceState.self, from: settings)
            XCTAssertNil(state.payload)
            try state.capture(from: edited)
            XCTAssertNotNil(state.payload)
        }
    }

    @MainActor func testActivationRefusesUnconfirmedLegacyWithoutCreatingIntent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = try LocalSecretStore(directory: root)
        let trust = try CloudTrustV2(account: "test", folder: nil, store: disk)
        let gate = try CloudPublicationGate(store: disk, account: "test")
        try gate.markUnknown(gate.beginLegacyWrite())
        XCTAssertThrowsError(try ProtectedCloudSync.activate(trust: trust, gate: gate, store: disk,
            group: UUID(), device: "mac", clock: 10, preferences: baseline()))
        XCTAssertNil(try trust.currentStatus())
        XCTAssertFalse(try ProtectedCloudSync.activationPending(trust: trust, store: disk))
        try gate.finish(gate.beginLegacyWrite(), statusCode: 201)
        XCTAssertTrue(try gate.hasPendingWrite())
    }

    @MainActor func testReadOnlyBackupsStayAvailableDuringPendingWrite() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let client = try Client(group: UUID(), device: "sender")
        let coordinator = try connection(client)
        let source = try client.trust.status().own
        let initial = try baseline()
        var edited = initial
        edited.sidebarWidth += 10
        var state = try ProtectedPreferenceState(author: ProtectedCloudSync.author(for: source), initial: initial)
        try state.capture(from: edited)
        let copy = ProtectedCloudBackups.SettingsCopy(payload: try XCTUnwrap(state.payload), date: Date())
        try await coordinator.backups().saveSettings(copy)
        let file = client.root.appendingPathComponent("source")
        let bytes = Data("synthetic archive".utf8)
        try bytes.write(to: file)
        try await coordinator.backups().uploadArchive(file: file, deviceID: "sender", deviceName: "sender") { _ in }
        server.uploadStatus = 503
        do {
            try await client.transport().write(Data("fixture".utf8), id: UUID(), kind: .settings)
            XCTFail("Accepted an ambiguous response")
        } catch ProtectedDriveTransport.Failure.unconfirmed {}
        XCTAssertThrowsError(try coordinator.backups())
        ProtectedDriveHTTP.reply = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return try server.handle(request)
        }
        let copies = try await coordinator.listSettingsBackups()
        let settings = try await coordinator.readSettingsBackup(XCTUnwrap(copies.first))
        XCTAssertEqual(settings.payload, copy.payload)
        let archives = try await coordinator.listArchives()
        let output = client.root.appendingPathComponent("restored")
        try await coordinator.downloadArchive(XCTUnwrap(archives.first), to: output)
        XCTAssertEqual(try Data(contentsOf: output), bytes)
        XCTAssertTrue(try client.gate.hasPendingWrite())
    }

    @MainActor func testPartialResultsShowWarningButNeverCrossAccountsOrSuppressCancellation() async throws {
        var warnings: [String] = []
        let partial = try await ProtectedCloudSync.availableCopies(["legacy"], stillActive: { true },
            warning: { warnings.append($0) }) { throw HistoryError.corruptRecord }
        XCTAssertEqual(partial, ["legacy"])
        XCTAssertEqual(warnings.count, 1)
        XCTAssertFalse(warnings[0].isEmpty)
        var active = true
        do {
            _ = try await ProtectedCloudSync.availableCopies(["legacy"], stillActive: { active },
                warning: { warnings.append($0) }) { active = false; throw HistoryError.corruptRecord }
            XCTFail("Mixed accounts")
        } catch is CancellationError {}
        do {
            _ = try await ProtectedCloudSync.availableCopies(["legacy"], stillActive: { true },
                warning: { warnings.append($0) }) { throw CancellationError() }
            XCTFail("Ignored cancellation")
        } catch is CancellationError {}
        do {
            _ = try await ProtectedCloudSync.availableCopies([String](), stillActive: { true },
                warning: { warnings.append($0) }) { throw HistoryError.corruptRecord }
            XCTFail("Reported empty results on failure")
        } catch HistoryError.corruptRecord {}
        XCTAssertEqual(warnings.count, 1)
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

    @MainActor func testHistorySelectionSharesArchiveEligibilityAndOrdersEqualStamps() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let group = UUID()
        let client = try Client(group: group, device: "a")
        let coordinator = try connection(client), session = try history(client)
        let clip = UUID()
        try session.change(.title("before activation"), clipID: clip)
        try coordinator.seedHistory(at: session.replica.clock)
        let restored = try session.change(.title("restored"), clipID: clip)
        try client.store.set(JSONEncoder().encode([restored.id]), account: ProtectedCloudSync.restoredHistoryKey)
        try session.change(.collection("private"), clipID: clip)
        let shared = try session.change(.collection("shared"), clipID: clip)
        let cleared = try session.change(.collection(""), clipID: clip)
        let peer = HistoryOperation(clipID: clip, stamp: Stamp(counter: 8, device: "other"), change: .title("peer"))
        let ties = (0..<21).map { _ in
            HistoryOperation(clipID: UUID(), stamp: Stamp(counter: 9, device: "a"), change: .favorite(true))
        }.sorted { $0.id < $1.id }
        try session.importOperations([peer] + ties.reversed())
        let visible: Set<String> = ["shared"]
        let expected = [shared, cleared] + ties
        XCTAssertEqual(Set(try coordinator.ownedHistory(session, sharedCollections: visible).map(\.id)),
                       Set(expected.map(\.id)))
        let localOnly = try await coordinator.synchronizeHistory(session)
        XCTAssertEqual(localOnly.pending, expected.count - 1)
        let waiting = try await coordinator.synchronizeHistory(session, sharedCollections: visible)
        XCTAssertEqual(waiting.pending, expected.count)
        XCTAssertEqual(server.posts, 0)
        let peerClient = try Client(group: group, device: "b")
        try pair(client, peerClient)
        let sent = try await coordinator.synchronizeHistory(session, sharedCollections: visible)
        XCTAssertEqual(sent.uploaded, 20)
        XCTAssertEqual(sent.pending, expected.count - 20)
        let objects = try await client.transport().list(.history)
        XCTAssertEqual(Set(objects.map(\.id)), Set(expected.prefix(20).map(\.id)))
        try client.store.remove(ProtectedCloudSync.restoredHistoryKey)
        XCTAssertEqual(try coordinator.ownedHistory(session, sharedCollections: visible).count, expected.count + 1)
        _ = try client.trust.switchGroup(to: UUID(), replacing: group, historyDeviceID: "a")
        XCTAssertThrowsError(try coordinator.ownedHistory(session, sharedCollections: visible))
        try coordinator.seedHistory(at: session.replica.clock)
        XCTAssertTrue(try coordinator.ownedHistory(session, sharedCollections: visible).isEmpty)
    }

    @MainActor func testProtectedHistoryAndArchiveRespectOtherAuthorsDeletion() async throws {
        let server = Server(), group = UUID()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let client = try Client(group: group, device: "a")
        let coordinator = try connection(client), session = try history(client)
        try coordinator.seedHistory(at: 0)
        let id = UUID()
        let insert = try session.change(.insert(ClipContent(kind: .text, text: "removed", source: "fixture",
            deviceName: "a", fingerprint: "removed")), clipID: id)
        let title = try session.change(.title("offline edit"), clipID: id)
        // A peer's deletion can arrive before its purge, and its purge
        // cannot name an edit that has not yet been uploaded.
        var peer = Replica(device: "b")
        try session.importOperations([peer.make(.delete, clipID: id)])
        let live = try session.change(.title("live"), clipID: UUID())
        let localDelete = try session.change(.delete, clipID: UUID())
        let expected = Set([live.id, localDelete.id])
        XCTAssertEqual(Set(try coordinator.ownedHistory(session, sharedCollections: []).map(\.id)), expected)
        let waiting = try await coordinator.synchronizeHistory(session)
        XCTAssertEqual(waiting.pending, expected.count)
        try session.importOperations([peer.make(.purge([insert.id]), clipID: id)])
        XCTAssertNotNil(session.replica.operations[title.id])
        XCTAssertEqual(Set(try coordinator.ownedHistory(session, sharedCollections: []).map(\.id)), expected)
        let other = try Client(group: group, device: "b")
        try pair(client, other)
        let report = try await coordinator.synchronizeHistory(session)
        XCTAssertEqual(report.uploaded, expected.count)
        XCTAssertEqual(report.pending, 0)
        let objects = try await client.transport().list(.history)
        XCTAssertEqual(Set(objects.map(\.id)), expected)
    }

    @MainActor func testProtectedHistoryRecountsLateEditsAndSkipsPurgedBatchMember() async throws {
        let server = Server(), group = UUID()
        let a = try Client(group: group, device: "a"), b = try Client(group: group, device: "b")
        try pair(a, b)
        let coordinator = try connection(a), session = try history(a)
        try coordinator.seedHistory(at: 0)
        let first = try session.change(.title("first"), clipID: UUID())
        let removed = try session.change(.title("removed"), clipID: UUID())
        let deleted = try session.change(.title("deleted before purge"), clipID: UUID())
        ProtectedDriveHTTP.reply = { request in
            let response = try server.handle(request)
            if request.httpMethod == "POST", server.posts == 1 {
                // Commit while the first upload is awaiting its response.
                let edit: @MainActor () throws -> Void = {
                    try session.purge(removed.clipID)
                    try session.change(.delete, clipID: deleted.clipID)
                    try session.change(.title("late"), clipID: first.clipID)
                }
                if Thread.isMainThread { try MainActor.assumeIsolated { try edit() } }
                else { try DispatchQueue.main.sync { try edit() } }
            }
            return response
        }
        defer { ProtectedDriveHTTP.reply = nil }
        let report = try await coordinator.synchronizeHistory(session)
        XCTAssertNil(session.replica.operations[removed.id])
        XCTAssertNotNil(session.replica.operations[deleted.id])
        XCTAssertEqual(report.uploaded, 1)
        XCTAssertEqual(server.posts, 1)
        XCTAssertEqual(report.pending, 4) // two deletes, purge and the late edit
        let drained = try await coordinator.synchronizeHistory(session)
        XCTAssertEqual(drained.uploaded, 4)
        XCTAssertEqual(drained.pending, 0)
    }

    @MainActor func testHistoryRejectsPartialDuplicateInvalidAndWrongSpaceReservations() async throws {
        defer { ProtectedDriveHTTP.reply = nil }
        let a = try Client(group: UUID(), device: "a")
        let writer = try a.transport(), generation = try a.trust.status().generation
        for (space, ids) in [("drive", ["one", "two"]), ("appDataFolder", ["one"]),
                             ("appDataFolder", ["one", "one"]), ("appDataFolder", ["one", "bad/id"])] {
            ProtectedDriveHTTP.reply = { request in
                XCTAssertEqual(request.url?.lastPathComponent, "generateIds")
                return (200, try JSONSerialization.data(withJSONObject: ["space": space, "ids": ids]))
            }
            do {
                _ = try await writer.reserveHistory([UUID(), UUID()], generation: generation)
                XCTFail("Accepted invalid Drive IDs")
            } catch HistoryError.corruptRecord {}
            XCTAssertTrue(writer.writersQuiesced)
        }
    }

    @MainActor func testHistoryReservationCannotMoveBetweenWritersOrTrustGenerations() async throws {
        let server = Server(), group = UUID()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let a = try Client(group: group, device: "a"), b = try Client(group: group, device: "b")
        let writer = try a.transport()
        let op = HistoryOperation(clipID: UUID(), stamp: Stamp(counter: 1, device: "a"), change: .delete)
        let bytes = try JSONEncoder().encode(op)
        let reservation = try await writer.reserveHistory([op.id], generation: a.trust.status().generation)
        do {
            try await a.transport().write(bytes, id: op.id, kind: .history, reservation: reservation)
            XCTFail("Accepted another writer's reservation")
        } catch HistoryError.invalidOperation {}
        try pair(a, b)
        do {
            try await writer.write(bytes, id: op.id, kind: .history, reservation: reservation)
            XCTFail("Accepted an earlier generation's reservation")
        } catch HistoryError.invalidOperation {}
        XCTAssertEqual(server.posts, 0)
        XCTAssertEqual(server.reservationCounts, [1])
    }

    @MainActor func testHistoryStopsOnLostResponseAndReconcilesBeforeReservingAgain() async throws {
        let server = Server(), group = UUID()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let a = try Client(group: group, device: "a"), b = try Client(group: group, device: "b")
        try pair(a, b)
        let coordinator = try connection(a), session = try history(a)
        try coordinator.seedHistory(at: 0)
        for i in 1...3 { try session.change(.title(String(i)), clipID: UUID()) }
        server.uploadStatus = 503
        do {
            _ = try await coordinator.synchronizeHistory(session)
            XCTFail("Ambiguous POST")
        } catch ProtectedDriveTransport.Failure.unconfirmed {}
        XCTAssertEqual(server.posts, 1)
        XCTAssertEqual(server.reservationCounts, [3])
        let restarted = try a.transport()
        do {
            _ = try await restarted.reserveHistory([UUID()], generation: a.trust.status().generation)
            XCTFail("Reserved before reconciling")
        } catch ProtectedDriveTransport.Failure.unconfirmed {}
        try await restarted.reconcile()
        server.uploadStatus = 200
        let report = try await coordinator.synchronizeHistory(session)
        XCTAssertEqual(report.uploaded, 2)
        XCTAssertEqual(report.pending, 0)
        XCTAssertEqual(server.reservationCounts, [3, 2])
        XCTAssertEqual(server.posts, 3)
        XCTAssertEqual(Set(server.files.keys), ["item-1", "item-4", "item-5"])
    }

    @MainActor func testProtectedHistoryReportsOnlyEligibleChangesAcrossPairingAndBatches() async throws {
        let server = Server()
        ProtectedDriveHTTP.reply = server.handle
        defer { ProtectedDriveHTTP.reply = nil }
        let group = UUID()
        let a = try Client(group: group, device: "a"), b = try Client(group: group, device: "b")
        let coordinator = try connection(a), outgoing = try history(a)
        func insert(_ text: String) throws {
            try outgoing.change(.insert(ClipContent(kind: .text, text: text, source: "Fixture",
                deviceName: "Synthetic Mac", fingerprint: text)), clipID: UUID())
        }
        try insert("Before activation")
        try coordinator.seedHistory(at: outgoing.replica.clock)
        for i in 1...41 { try insert(String(i)) }
        let waiting = try await coordinator.synchronizeHistory(outgoing)
        XCTAssertEqual(waiting.uploaded, 0)
        XCTAssertEqual(waiting.pending, 41)
        XCTAssertEqual(server.posts, 0)
        try pair(a, b)
        for (uploaded, remaining) in [(20, 21), (20, 1), (1, 0), (0, 0)] {
            let report = try await coordinator.synchronizeHistory(outgoing)
            XCTAssertEqual(report.uploaded, uploaded)
            XCTAssertEqual(report.pending, remaining)
        }
        XCTAssertEqual(server.reservationCounts, [20, 20, 1])
        XCTAssertEqual(server.posts, 41)
        XCTAssertEqual(server.files.count, 41)
        let receiver = try connection(b)
        try receiver.seedHistory(at: 0)
        let received = try await receiver.synchronizeHistory(history(b))
        XCTAssertEqual(received.downloaded, 41)
        XCTAssertEqual(received.uploaded, 0)
        XCTAssertEqual(received.pending, 0)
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

        // The signed receipt remains evidence after its sender is removed
        // from the active roster and drops out of subsequent Drive listings.
        try await one.remove(b.trust.status().own)
        let bothRemoved = try await connection(a).synchronizeControls()
        XCTAssertEqual(bothRemoved.pending, 0)
        XCTAssertEqual(bothRemoved.confirmed, 3)
    }

    @MainActor func testInterruptedResumableSessionClearsOnlyAfterScopedMetadata404() async throws {
        for stopBefore in [3, 4] {
            let server = Server()
            ProtectedDriveHTTP.reply = server.handle
            defer { ProtectedDriveHTTP.reply = nil }
            let client = try Client(group: UUID(), device: "a")
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [ProtectedDriveHTTP.self]
            var authorizations = 0
            let drive = GoogleDriveProvider(auth: client.auth, session: URLSession(configuration: config)) {
                authorizations += 1
                // GET id, POST session, then PUT one and PUT two.
                if authorizations == stopBefore { throw CancellationError() }
                return "fixture"
            }
            let transport = try ProtectedDriveTransport(drive: drive, trust: client.trust, store: client.store, isEnabled: { true })
            do {
                try await transport.write(Data(repeating: 3, count: 5_000_001), id: UUID(), kind: .archivePart)
                XCTFail("Did not interrupt between resumable requests")
            } catch is CancellationError {}
            let intent = try XCTUnwrap(client.gate.pendingIntent())
            XCTAssertEqual(server.posts, 1)
            XCTAssertEqual(server.partRequests, stopBefore - 3)
            let reopened = try client.transport()
            ProtectedDriveHTTP.reply = { _ in (403, Data()) }
            do { try await reopened.reconcile(); XCTFail("Ignored access failure") } catch is GoogleDriveFailure {}
            XCTAssertEqual(try client.gate.pendingIntent(), intent)
            ProtectedDriveHTTP.reply = { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.lastPathComponent, intent.id)
                return (404, Data())
            }
            try await reopened.reconcile()
            XCTAssertTrue(reopened.writersQuiesced)
            XCTAssertFalse(try client.gate.hasPendingWrite())
            XCTAssertEqual(server.posts, 1)
        }
    }

    @MainActor func testFullRange308AndFailedPutRemainUnconfirmedOn404() async throws {
        for fullRange in [true, false] {
            let server = Server()
            server.fullRangeWithoutCommit = fullRange
            server.failPart = !fullRange
            ProtectedDriveHTTP.reply = server.handle
            defer { ProtectedDriveHTTP.reply = nil }
            let client = try Client(group: UUID(), device: "a")
            do {
                try await client.transport().write(Data(repeating: 7, count: 5_000_001), id: UUID(), kind: .archivePart)
                XCTFail("Mistook an unconfirmed response for a committed upload")
            } catch ProtectedDriveTransport.Failure.unconfirmed {}
            let intent = try XCTUnwrap(client.gate.pendingIntent())
            let reopened = try client.transport()
            do { try await reopened.reconcile(); XCTFail("Forgot an unknown outcome") }
            catch let failure as GoogleDriveFailure { XCTAssertEqual(failure.statusCode, 404) }
            XCTAssertFalse(reopened.writersQuiesced)
            XCTAssertEqual(try client.gate.pendingIntent(), intent)
            XCTAssertEqual(server.posts, 1)
            XCTAssertEqual(server.partRequests, fullRange ? 2 : 1)
        }
    }
}
