import Foundation
import XCTest
import LentaCore
@testable import Lenta

private final class SettingsDriveHTTP: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let handler = try XCTUnwrap(Self.handler)
            let (code, data) = try handler(request)
            let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: code,
                                                         httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class SettingsSyncTransportTests: XCTestCase {
    private let device = String(repeating: "a", count: 64)
    private let peer = String(repeating: "b", count: 64)
    private let bytes = SettingsSyncKey.marker + Data(repeating: 1, count: 80)

    @MainActor private func provider(token: @escaping () async throws -> String = { "fixture" }) -> GoogleDriveProvider {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SettingsDriveHTTP.self]
        return GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false),
                                   session: URLSession(configuration: config), tokenOverride: token)
    }

    private func key(_ revision: UInt64) -> SettingsSyncKey {
        SettingsSyncKey(device: device, revision: revision)
    }

    private func file(_ id: String, _ name: String) -> [String: String] {
        ["id": id, "name": name, "version": "1"]
    }

    @MainActor func testCanonicalNamesAndRevisionOrder() async throws {
        XCTAssertEqual(SettingsSyncKey(name: key(.max).name), key(.max))
        XCTAssertLessThan(key(9), key(10))
        XCTAssertLessThan(key(10), SettingsSyncKey(device: peer, revision: 10))
        XCTAssertTrue(GoogleDriveProvider.migrationName(key(10).name))
        for invalid in ["01", "1.5", "+2", "-1", "18446744073709551616", ""] {
            XCTAssertNil(SettingsSyncKey(name: "lenta-prefs-v1-\(device)-\(invalid).bin"))
        }
        XCTAssertNil(SettingsSyncKey(name: "lenta-settings-v2-\(device)-1234567890.json"))
    }

    @MainActor func testListsAllPagesAndPrunesOnlyOwnObsoleteRevisions() async throws {
        let drive = provider()
        let rows = [file("old", key(8).name), file("manual", "lenta-settings-v2-\(device)-1234567890.json"),
                    file("peer", SettingsSyncKey(device: peer, revision: 11).name)]
        let first = try JSONSerialization.data(withJSONObject: ["files": rows, "nextPageToken": "next"])
        let second = try JSONSerialization.data(withJSONObject: ["files": [file("new", key(10).name), file("prev", key(9).name)]])
        let ciphertext = bytes
        var deletes: [String] = []
        SettingsDriveHTTP.handler = { request in
            let url = try XCTUnwrap(request.url)
            switch request.httpMethod {
            case "POST": return (200, Data())
            case "DELETE": deletes.append(url.lastPathComponent); return (204, Data())
            case "GET" where url.lastPathComponent == "files":
                return (200, url.query?.contains("pageToken=next") == true ? second : first)
            case "GET" where url.lastPathComponent == "new": return (200, ciphertext)
            default: throw HistoryError.invalidOperation
            }
        }
        defer { SettingsDriveHTTP.handler = nil }
        let inventory = try await drive.settingsSyncObjects()
        XCTAssertEqual(Set(inventory.map(\.id)), ["old", "peer", "prev", "new"])
        let downloaded = try await drive.readSettingsSync(XCTUnwrap(inventory.first { $0.id == "new" }))
        XCTAssertEqual(downloaded, bytes)
        try await drive.writeSettingsSync(name: key(10).name, ciphertext: bytes, isEnabled: { true })
        XCTAssertEqual(deletes, ["old"])
    }

    @MainActor func testOversizedDownloadFailsBeforeDecoding() async throws {
        let object = StorageObject(id: "large", name: key(1).name, version: "1")
        SettingsDriveHTTP.handler = { _ in (200, Data(count: SettingsSyncKey.limit + 1)) }
        defer { SettingsDriveHTTP.handler = nil }
        do {
            _ = try await provider().readSettingsSync(object)
            XCTFail("Accepted an oversized snapshot")
        } catch HistoryError.oversizedRecord {}
    }

    @MainActor func testNoReplayOrCleanupOnAmbiguousPost() async throws {
        var methods: [String] = []
        SettingsDriveHTTP.handler = { request in
            methods.append(request.httpMethod ?? "")
            return (503, Data())
        }
        defer { SettingsDriveHTTP.handler = nil }
        do {
            try await provider().writeSettingsSync(name: key(5).name, ciphertext: bytes, isEnabled: { true })
            XCTFail("Expected upload failure")
        } catch is GoogleDriveFailure {}
        XCTAssertEqual(methods, ["POST"])
    }

    @MainActor func testOptOutDuringAuthorizationAndInvalidPayloadsPreventUpload() async throws {
        var enabled = true
        let drive = provider { enabled = false; return "fixture" }
        SettingsDriveHTTP.handler = { _ in XCTFail("Unexpected network request"); return (500, Data()) }
        defer { SettingsDriveHTTP.handler = nil }
        for invalid in [Data("{}".utf8), SettingsSyncKey.marker + Data(count: SettingsSyncKey.limit)] {
            do {
                try await drive.writeSettingsSync(name: key(1).name, ciphertext: invalid, isEnabled: { true })
                XCTFail("Invalid payload was accepted")
            } catch is HistoryError {}
        }
        XCTAssertTrue(enabled)
        do {
            try await drive.writeSettingsSync(name: key(1).name, ciphertext: bytes, isEnabled: { enabled })
            XCTFail("Disabled during token retrieval")
        } catch is CancellationError {}
        XCTAssertFalse(enabled)
    }

    @MainActor func testAmbiguousInventoryDefersCleanup() async throws {
        let drive = provider()
        let old = [file("one", key(1).name), file("two", key(2).name), file("three", key(3).name)]
        let current = file("new", key(4).name)
        defer { SettingsDriveHTTP.handler = nil }
        for extra in [[], [current, file("duplicate", key(4).name)], [current, file("later", key(5).name)]] {
            let page = try JSONSerialization.data(withJSONObject: ["files": old + extra])
            SettingsDriveHTTP.handler = { request in
                XCTAssertNotEqual(request.httpMethod, "DELETE")
                return (200, page)
            }
            try await drive.writeSettingsSync(name: key(4).name, ciphertext: bytes, isEnabled: { true })
        }
    }
}
