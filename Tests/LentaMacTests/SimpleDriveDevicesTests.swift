import Foundation
import XCTest
import LentaCore
@testable import Lenta

private final class SimpleDeviceHTTP: URLProtocol {
    static var reply: ((URLRequest) throws -> Data)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let handler = try XCTUnwrap(Self.reply)
            let data = try handler(request)
            let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                                                         httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class SimpleDriveDevicesTests: XCTestCase {
    private final class Server {
        var rows: [[String: Any]] = []
        var incomplete = false
        var loseNextReply = false
        var lists = 0, patches = 0
        func handle(_ request: URLRequest) throws -> Data {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "www.googleapis.com")
            if request.httpMethod == "GET" {
                XCTAssertEqual(url.path, "/drive/v3/files")
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first { $0.name == "spaces" }?.value, "appDataFolder")
                lists += 1
                return try JSONSerialization.data(withJSONObject: ["files": rows, "incompleteSearch": incomplete])
            }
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
            if request.httpMethod == "PATCH" {
                patches += 1
                let index = try XCTUnwrap(rows.firstIndex { $0["id"] as? String == url.lastPathComponent })
                let patch = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String:String])
                rows[index]["description"] = try XCTUnwrap(patch["description"])
            } else {
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(url.path, "/upload/drive/v3/files")
                let parts = String(decoding: body, as: UTF8.self).components(separatedBy: "\r\n\r\n")
                XCTAssertEqual(parts.count, 3)
                let json = try XCTUnwrap(parts.dropFirst().first?.components(separatedBy: "\r\n").first)
                var row = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
                let data = Data(try XCTUnwrap(parts.last?.components(separatedBy: "\r\n").first).utf8)
                XCTAssertEqual(row["parents"] as? [String], ["appDataFolder"])
                XCTAssertEqual(String(decoding: data, as: UTF8.self), row["name"] as? String)
                row["id"] = UUID().uuidString
                row["size"] = String(data.count)
                row["spaces"] = ["appDataFolder"]
                row["sha256Checksum"] = CloudVault.identity(data)
                row["trashed"] = false
                row["version"] = "1"
                rows.append(row)
                if loseNextReply { loseNextReply = false; throw URLError(.timedOut) }
            }
            return Data(#"{"id":"ok"}"#.utf8)
        }
    }

    @MainActor private final class Client {
        let auth: GoogleOAuth
        let store = MemorySecretStore()
        let drive: GoogleDriveProvider
        let id = UUID().uuidString

        init(location: DriveLocation = .hidden) throws {
            auth = GoogleOAuth(loadSavedCredentials: false, secrets: store)
            try auth.completeAccountAuthorization(GoogleTokens(accessToken: "fixture", refreshToken: "fixture",
                expiresAt: Date().addingTimeInterval(3600)), accountID: "synthetic-group")
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [SimpleDeviceHTTP.self]
            drive = GoogleDriveProvider(auth: auth, location: location, session: URLSession(configuration: config),
                                        tokenOverride: { "fixture" })
        }

        func devices(_ alias: String) throws -> SimpleDriveDevices {
            try SimpleDriveDevices(drive: drive, store: store, current: SyncDevice(id: id, name: alias), enabled: { true })
        }
    }

    @MainActor func testOfflineMacStopsAndReenrollsOnlyExplicitly() async throws {
        let server = Server()
        SimpleDeviceHTTP.reply = server.handle
        defer { SimpleDeviceHTTP.reply = nil }
        let home = try Client(), work = try Client(), laptop = try Client()
        let a = try home.devices("Home"), b = try work.devices("Work")
        let first = try await a.check()
        XCTAssertEqual(first.map(\.isCurrent), [true])
        let both = try await b.check()
        let workID = try XCTUnwrap(both.first?.id)
        XCTAssertEqual(both.map(\.device.name), ["Work", "Home"])
        _ = try await laptop.devices("Laptop").check()
        let lists = server.lists
        _ = try await a.check()
        XCTAssertEqual(server.lists, lists + 1)
        XCTAssertEqual(server.patches, 0)
        _ = try await home.devices("Home 2").check()
        XCTAssertEqual(server.patches, 1)
        let stale = server.rows[1]
        try await a.disconnect(workID)
        var duplicate = stale
        duplicate["id"] = "late"
        server.rows.append(duplicate)
        server.rows.reverse()
        let survivors = try await home.devices("Home 2").check()
        XCTAssertEqual(Set(survivors.map(\.device.name)), ["Home 2", "Laptop"])
        let count = server.rows.count
        for _ in 0..<2 {
            do {
                _ = try await work.devices("Work").check()
                XCTFail("revoked client resumed")
            } catch SimpleDriveDevices.Failure.disconnected {}
        }
        XCTAssertEqual(server.rows.count, count)
        XCTAssertTrue(work.auth.connected)
        let rejoined = try await b.check(reconnect: true)
        XCTAssertEqual(rejoined.first?.device.id, work.id)
        XCTAssertNotEqual(rejoined.first?.id, workID)
        XCTAssertEqual(rejoined.count, 3)
        try await a.disconnect(workID)
        let stillPresent = try await b.check()
        XCTAssertEqual(rejoined.first?.id, stillPresent.first?.id)
        try await b.disconnect(try XCTUnwrap(stillPresent.first?.id))
        do { _ = try await b.check(); XCTFail() } catch SimpleDriveDevices.Failure.disconnected {}
    }

    @MainActor func testLostWriteRepliesDoNotDuplicateOrResurrectAnEnrollment() async throws {
        let server = Server()
        SimpleDeviceHTTP.reply = server.handle
        defer { SimpleDeviceHTTP.reply = nil }
        let client = try Client()
        server.loseNextReply = true
        do { _ = try await client.devices("Home").check(); XCTFail() } catch {}
        let devices = try client.devices("Home")
        let joined = try await devices.check()
        XCTAssertEqual(joined.count, 1)
        XCTAssertEqual(server.rows.count, 1)
        let id = try XCTUnwrap(joined.first?.id)
        server.loseNextReply = true
        do { try await devices.disconnect(id); XCTFail() } catch {}
        XCTAssertEqual(server.rows.count, 2)
        do { _ = try await devices.check(); XCTFail() } catch SimpleDriveDevices.Failure.disconnected {}
        server.rows.removeLast()
        do { _ = try await devices.check(); XCTFail() } catch SimpleDriveDevices.Failure.disconnected {}
        XCTAssertEqual(server.rows.count, 1)
    }

    @MainActor func testIncompleteListingWrongSpaceLostRegistrationAndCancelledGenerationFailClosed() async throws {
        let server = Server()
        SimpleDeviceHTTP.reply = server.handle
        defer { SimpleDeviceHTTP.reply = nil }
        let client = try Client()
        let devices = try client.devices("Home")
        let other = try Client(location: DriveLocation(folderID: "shared", name: "Shared"))
        XCTAssertThrowsError(try other.devices("Other"))
        server.incomplete = true
        do { _ = try await devices.check(); XCTFail() } catch HistoryError.corruptRecord {}
        XCTAssertTrue(server.rows.isEmpty)
        server.incomplete = false
        _ = try await devices.check()
        server.rows[0]["spaces"] = ["drive"]
        do { _ = try await devices.check(); XCTFail() } catch HistoryError.corruptRecord {}
        server.rows = []
        do { _ = try await devices.check(); XCTFail() } catch SimpleDriveDevices.Failure.disconnected {}
        XCTAssertTrue(server.rows.isEmpty)
        client.auth.cancelSignIn()
        do { _ = try await devices.check(reconnect: true); XCTFail() } catch is CancellationError {}
        XCTAssertTrue(server.rows.isEmpty)
    }
}
