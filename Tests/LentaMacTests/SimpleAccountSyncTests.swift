import AppKit
import Foundation
import LentaCore
import XCTest
@testable import Lenta

final class SimpleAccountHTTP: URLProtocol {
    static var reply: ((URLRequest) throws -> Data)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                httpVersion: nil, headerFields: nil))
            let bytes = try XCTUnwrap(Self.reply)(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class SimpleAccountSyncTests: XCTestCase {
    final class DriveFixture {
        private struct File {
            var metadata: [String: Any]
            var data: Data
        }
        private var files: [String: File] = [:]
        private var generation = 0
        var names: [String] { files.values.compactMap { $0.metadata["name"] as? String } }

        func writePolicy(revision: UInt64, group: UUID, protected: Bool) throws {
            let policy = SimpleAccountSync.Policy(revision: revision, group: group, protected: protected)
            _ = try write(["name": policy.name, "parents": ["appDataFolder"]], data: JSONEncoder().encode(policy),
                          id: UUID().uuidString)
        }

        private func response(_ dictionary: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: dictionary)
        }

        func handle(_ request: URLRequest) throws -> Data {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "www.googleapis.com")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let path = url.path
            let verb = request.httpMethod ?? "GET"
            if verb == "GET" {
                switch path {
                case "/drive/v3/files":
                    let filter = try XCTUnwrap(query.first { $0.name == "q" }?.value)
                    let prefix = try XCTUnwrap(filter.split(separator: "'").dropFirst().first)
                    let rows = files.values.filter { file in
                        let name = file.metadata["name"] as? String ?? ""
                        return name.hasPrefix(prefix) && (!filter.contains("not name contains") || !name.hasPrefix("lenta-v2-enroll-"))
                    }.map(\.metadata)
                    let limit = query.first(where: { $0.name == "pageSize" })?.value.flatMap(Int.init) ?? 1000
                    return try response(["files": Array(rows.prefix(limit)), "incompleteSearch": false])
                case "/drive/v3/files/generateIds":
                    return try response(["ids": [UUID().uuidString], "space": "appDataFolder"])
                case "/drive/v3/changes/startPageToken":
                    return try response(["startPageToken": String(generation)])
                case "/drive/v3/changes":
                    let changes = files.map { (id, file) in ["fileId": id, "removed": false, "file": file.metadata] }
                    return try response(["newStartPageToken": String(generation), "changes": changes])
                default:
                    let file = try XCTUnwrap(files[url.lastPathComponent])
                    if query.contains(where: { $0.name == "alt" && $0.value == "media" }) { return file.data }
                    return try response(file.metadata)
                }
            }
            if verb == "DELETE" {
                files.removeValue(forKey: url.lastPathComponent)
                generation += 1
                return Data()
            }
            let bytes = try body(request)
            if verb == "PATCH" {
                let id = url.lastPathComponent
                var previous = try XCTUnwrap(files[id])
                if query.contains(where: { $0.name == "uploadType" && $0.value == "media" }) { previous.data = bytes }
                else {
                    let patch = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                    previous.metadata.merge(patch, uniquingKeysWith: { _, latest in latest })
                }
                return try write(previous.metadata, data: previous.data, id: id)
            }
            XCTAssertEqual(verb, "POST")
            let type = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
            let boundary = try XCTUnwrap(type.components(separatedBy: "boundary=").last)
            let separator = Data("\r\n\r\n".utf8)
            let headers = try XCTUnwrap(bytes.range(of: separator))
            let boundaryStart = try XCTUnwrap(bytes.range(of: Data("\r\n--\(boundary)\r\n".utf8), in: headers.upperBound..<bytes.endIndex))
            let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes[headers.upperBound..<boundaryStart.lowerBound]) as? [String: Any])
            XCTAssertEqual(metadata["parents"] as? [String], ["appDataFolder"])
            let mediaStart = try XCTUnwrap(bytes.range(of: separator, in: boundaryStart.upperBound..<bytes.endIndex))
            let mediaEnd = try XCTUnwrap(bytes.range(of: Data("\r\n--\(boundary)--\r\n".utf8), in: mediaStart.upperBound..<bytes.endIndex))
            return try write(metadata, data: Data(bytes[mediaStart.upperBound..<mediaEnd.lowerBound]),
                             id: (metadata["id"] as? String) ?? UUID().uuidString)
        }

        private func body(_ request: URLRequest) throws -> Data {
            if let bytes = request.httpBody { return bytes }
            let stream = try XCTUnwrap(request.httpBodyStream)
            stream.open()
            defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let size = stream.read(&buffer, maxLength: buffer.count)
                guard size >= 0 else { throw URLError(.cannotDecodeRawData) }
                if size == 0 { return data }
                data.append(buffer, count: size)
            }
        }

        private func write(_ metadata: [String: Any], data: Data, id: String) throws -> Data {
            generation += 1
            var row = metadata
            row["id"] = id
            row["size"] = String(data.count)
            row["spaces"] = ["appDataFolder"]
            row["sha256Checksum"] = CloudVault.identity(data)
            row["trashed"] = false
            row["version"] = String(generation)
            files[id] = File(metadata: row, data: data)
            return try response(["id": id])
        }
    }

    @MainActor private func model(at root: URL, name: String) throws -> AppModel {
        let model = AppModel(testDirectory: root.appendingPathComponent(name), pasteboard: .withUniqueName(),
                             deviceID: "fixture-" + name, updateChannelEnabled: false)
        model.deviceName = name
        model.setSharesSettings(false)
        try model.auth.completeAccountAuthorization(GoogleTokens(accessToken: "fixture", refreshToken: "fixture",
            expiresAt: Date().addingTimeInterval(3600)), accountID: "simple-account-fixture")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SimpleAccountHTTP.self]
        model.provider = GoogleDriveProvider(auth: model.auth, session: URLSession(configuration: config), tokenOverride: { "fixture" })
        return model
    }

    @MainActor private func insert(_ text: String, on model: AppModel) throws -> HistoryOperation {
        let id = UUID()
        let content = ClipContent(kind: .text, text: text, source: "Fixture", deviceName: model.deviceName,
                                  fingerprint: id.uuidString)
        XCTAssertTrue(model.change(.insert(content), clip: id))
        return try XCTUnwrap(model.replica.operations.values.first { $0.clipID == id })
    }

    @MainActor func testProtectedRetentionRunsOnlyAfterCompleteReadEvenWithoutPeers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "retentionDays")
        let fixture = DriveFixture()
        SimpleAccountHTTP.reply = fixture.handle
        defaults.set(30, forKey: "retentionDays")
        defer {
            defaults.set(previous, forKey: "retentionDays")
            SimpleAccountHTTP.reply = nil
            try? FileManager.default.removeItem(at: root)
        }
        let home = try model(at: root, name: "Home")
        defer { home.pasteboard.releaseGlobally() }
        await home.createOptionalProtection()
        XCTAssertEqual(home.syncEnrollment, .protectedGroup)
        let old = UUID(), saved = UUID(), fresh = UUID()
        for id in [old, saved, fresh] {
            let item = ClipContent(kind: .text, text: id.uuidString, source: "Fixture", deviceName: home.deviceName,
                                   copiedAt: Date().addingTimeInterval(id == fresh ? 0 : -864000), fingerprint: id.uuidString)
            XCTAssertTrue(home.change(.insert(item), clip: id))
        }
        XCTAssertTrue(home.change(.favorite(true), clip: saved))
        await home.synchronize()
        home.retentionDays = 1
        await home.waitForPendingEdits()
        await home.pruneHistoryAsync()
        XCTAssertEqual(home.replica.visible.count, 3)
        SimpleAccountHTTP.reply = { _ in throw URLError(.notConnectedToInternet) }
        await home.synchronize()
        XCTAssertEqual(home.replica.visible.count, 3)
        SimpleAccountHTTP.reply = fixture.handle
        await home.synchronize()
        XCTAssertFalse(home.syncFailed)
        XCTAssertEqual(Set(home.replica.visible.map(\.id)), [saved, fresh])
        await home.prepareForTermination()
    }

    @MainActor func testGoogleOnlyConnectsAndStopsAnOfflineMacBeforeTransferringHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fixture = DriveFixture()
        SimpleAccountHTTP.reply = fixture.handle
        let home = try model(at: root, name: "Home"), work = try model(at: root, name: "Work")
        defer {
            home.pasteboard.releaseGlobally(); work.pasteboard.releaseGlobally()
            SimpleAccountHTTP.reply = nil
            try? FileManager.default.removeItem(at: root)
        }
        home.setSharesSettings(true)
        work.setSharesSettings(true)
        home.keepDuplicates = true
        let record = try insert("Home card", on: home)
        await home.synchronize()
        XCTAssertEqual(home.syncEnrollment, .simple, home.error ?? "")
        XCTAssertTrue(fixture.names.contains("lenta-simple-data-" + OperationCodec.filename(record.id)))
        XCTAssertFalse(fixture.names.contains(OperationCodec.filename(record.id)))
        await work.synchronize()
        XCTAssertEqual(work.syncEnrollment, .simple, work.error ?? "")
        XCTAssertEqual(work.replica.clips[record.clipID]?.content?.value.text, "Home card")
        XCTAssertTrue(work.keepDuplicates, "Ordinary sync also applies the shared settings profile")
        await home.synchronize()
        let member = try XCTUnwrap(home.simpleConnectedDevices.first { $0.device.name == "Work" })
        let queued = try insert("Work card before disconnect", on: work)
        try await home.disconnectSyncDevice(member)
        let currentNames = fixture.names.sorted()
        await work.synchronize()
        XCTAssertTrue(work.simpleDeviceDisconnected)
        XCTAssertEqual(SidebarSyncBadge(model: work), .disconnected)
        var settingsOpened = false
        let panel = ClipboardView(model: work, paste: { _, _ in }, settings: {},
                                  connectMac: { settingsOpened = true }, synchronize: { XCTFail("Disconnected Mac") })
        XCTAssertEqual(panel.driveActionTitle, SidebarSyncBadge.disconnected.help)
        panel.performDriveAction()
        XCTAssertTrue(settingsOpened)
        XCTAssertFalse(work.auth.signingIn)
        XCTAssertEqual(work.replica.clips[queued.clipID]?.content?.value.text, "Work card before disconnect")
        XCTAssertEqual(fixture.names.sorted(), currentNames)
    }

    @MainActor func testMissingProtectedProfileDoesNotSendLocalHistoryToOrdinaryStorage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fixture = DriveFixture()
        SimpleAccountHTTP.reply = fixture.handle
        let mac = try model(at: root, name: "Recovered")
        defer {
            mac.pasteboard.releaseGlobally()
            SimpleAccountHTTP.reply = nil
            try? FileManager.default.removeItem(at: root)
        }
        let store = try LocalSecretStore(directory: root.appendingPathComponent("Recovered/Local"))
        try store.set(Data([1]), account: ProtectedCloudSync.activatedHistoryKey)
        let record = try insert("A locally recoverable card", on: mac)
        try fixture.writePolicy(revision: 1, group: UUID(), protected: false)
        await mac.synchronize()
        XCTAssertEqual(mac.syncEnrollment, .waitingForProtected)
        XCTAssertNotNil(mac.replica.clips[record.clipID]?.content)
        XCTAssertFalse(fixture.names.contains(where: { $0.hasPrefix("lenta-simple-data-") }))
        do {
            _ = try await mac.loadCloudSettingsBackups()
            XCTFail("Opening backups must not initialize ordinary sync")
        } catch CloudTrustV2.Failure.pending {}
    }

    @MainActor func testProtectedGroupConversionKeepsPriorHistoryOutsideOrdinaryExchange() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fixture = DriveFixture()
        SimpleAccountHTTP.reply = fixture.handle
        let home = try model(at: root, name: "Home"), work = try model(at: root, name: "Work")
        defer {
            home.pasteboard.releaseGlobally(); work.pasteboard.releaseGlobally()
            SimpleAccountHTTP.reply = nil
            try? FileManager.default.removeItem(at: root)
        }
        await home.createOptionalProtection()
        XCTAssertEqual(home.syncEnrollment, .protectedGroup, home.error ?? "")
        let group = try XCTUnwrap(home.protectedSyncState?.group)
        let privateRecord = try insert("Only in the protected history", on: home)
        await home.synchronize()
        await work.synchronize()
        XCTAssertEqual(work.syncEnrollment, .waitingForProtected, work.error ?? "")
        XCTAssertTrue(work.simpleConnectedDevices.isEmpty)
        await home.convertProtectedSyncToSimple()
        XCTAssertEqual(home.syncEnrollment, .simple, home.error ?? "")
        XCTAssertNotNil(home.replica.clips[privateRecord.clipID]?.content)
        let ordinary = try insert("New ordinary card", on: home)
        await home.synchronize()
        await work.synchronize()
        XCTAssertEqual(work.syncEnrollment, .simple, work.error ?? "")
        XCTAssertNil(work.replica.clips[privateRecord.clipID])
        XCTAssertEqual(work.replica.clips[ordinary.clipID]?.content?.value.text, "New ordinary card")
        XCTAssertFalse(fixture.names.contains("lenta-simple-data-" + OperationCodec.filename(privateRecord.id)))

        let peer = try insert("Work ordinary card", on: work)
        await work.synchronize()
        await home.synchronize()
        XCTAssertEqual(home.replica.clips[peer.clipID]?.content?.value.text, "Work ordinary card")
        XCTAssertTrue(home.change(.favorite(true), clip: peer.clipID))
        XCTAssertTrue(home.change(.favorite(true), clip: privateRecord.clipID))
        await home.synchronize()
        await work.synchronize()
        XCTAssertEqual(work.replica.clips[peer.clipID]?.isFavorite, true)
        XCTAssertNil(work.replica.clips[privateRecord.clipID], "Private metadata must stay outside ordinary sync")

        XCTAssertTrue(home.change(.delete, clip: ordinary.clipID))
        XCTAssertTrue(home.change(.purge([ordinary.id]), clip: ordinary.clipID))
        await home.synchronize()
        XCTAssertFalse(fixture.names.contains("lenta-simple-data-" + OperationCodec.filename(ordinary.id)))
        await work.synchronize()
        XCTAssertNil(work.replica.clips[ordinary.clipID]?.content)

        try fixture.writePolicy(revision: 3, group: group, protected: true)
        await home.synchronize()
        XCTAssertEqual(home.syncEnrollment, .protectedGroup, home.error ?? "")
        let newlyProtected = try insert("Created after protection was enabled again", on: home)
        try fixture.writePolicy(revision: 4, group: group, protected: false)
        await home.synchronize()
        XCTAssertEqual(home.syncEnrollment, .protectedGroup, "A newer ordinary policy requires new local consent")
        XCTAssertFalse(fixture.names.contains("lenta-simple-data-" + OperationCodec.filename(newlyProtected.id)))
        await home.createOptionalProtection()
        XCTAssertEqual(home.syncEnrollment, .protectedGroup, home.error ?? "")
        XCTAssertEqual(home.protectedSyncState?.group, group)
    }
}
