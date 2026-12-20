import XCTest
import LentaCore
@testable import Lenta

private final class UploadHTTP: URLProtocol {
    struct Reply {
        var status: Int
        var headers: [String: String] = [:]
        var data = Data()
    }
    static let target = "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&upload_id=fixture"
    static let initiated = Reply(status: 200, headers: ["Location": target])
    static let complete = Reply(status: 200, data: Data(#"{"id":"stored"}"#.utf8))
    static var reply: ((URLRequest) throws -> Reply)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            var captured = request
            if let stream = request.httpBodyStream, request.httpBody == nil {
                stream.open()
                defer { stream.close() }
                var bytes = Data()
                var buffer = [UInt8](repeating: 0, count: 65536)
                while true {
                    let length = stream.read(&buffer, maxLength: buffer.count)
                    guard length >= 0 else { throw URLError(.cannotDecodeRawData) }
                    if length == 0 { break }
                    bytes.append(buffer, count: length)
                }
                captured.httpBody = bytes
            }
            let response = try XCTUnwrap(Self.reply)(captured)
            let http = HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: nil,
                                       headerFields: response.headers)!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            if !response.data.isEmpty { client?.urlProtocol(self, didLoad: response.data) }
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

private struct PaddedCatalogCipher: EnvelopeCipher {
    let size: Int

    func seal(_ bytes: Data) throws -> Data {
        guard bytes.count <= size else { throw HistoryError.invalidOperation }
        return bytes + Data(repeating: 0, count: size - bytes.count)
    }

    func open(_ bytes: Data) throws -> Data {
        guard let end = bytes.lastIndex(where: { $0 != 0 }) else { throw HistoryError.corruptRecord }
        return Data(bytes[...end])
    }
}

final class DriveUploadTests: XCTestCase {
    private let filename = OperationCodec.filename(UUID())
    private let chunk = 4 * 1024 * 1024

    @MainActor private func provider(folder: String? = nil) -> GoogleDriveProvider {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UploadHTTP.self]
        return GoogleDriveProvider(auth: GoogleOAuth(loadSavedCredentials: false),
            location: DriveLocation(folderID: folder, name: "Test"),
            session: URLSession(configuration: config), tokenOverride: { "fixture" })
    }

    @MainActor func testMergedCatalogCiphertextLimitForCreationAndUpdate() async throws {
        defer { UploadHTTP.reply = nil }
        let device = "local"
        let prefix = "lenta-collections-v1-"
        let ownName = prefix + CloudVault.identity(Data(device.utf8)) + ".bin"
        let peerName = prefix + CloudVault.identity(Data("peer".utf8)) + ".bin"
        var remote = CollectionCatalog(), local = CollectionCatalog()
        try remote.create("Work", device: "peer")
        try local.create("Home", device: device)
        var expected = local
        try expected.merge(remote)
        let original = try PaddedCatalogCipher(size: 1024).seal(JSONEncoder().encode(remote))
        let accepted = PaddedCatalogCipher(size: 999_999)

        for updating in [false, true] {
            for size in [999_999, 1_000_000, 1_000_001] {
                let drive = provider()
                let previous: Data? = updating ? original : nil
                var stored = previous
                var writes: [String] = []
                UploadHTTP.reply = { request in
                    let url = try XCTUnwrap(request.url)
                    switch (request.httpMethod, url.path) {
                    case ("GET", "/drive/v3/files"):
                        var files = [["id": "peer", "name": peerName, "version": "1"]]
                        if stored != nil {
                            files.append(["id": "own", "name": ownName, "version": String(writes.count + 1)])
                        }
                        return .init(status: 200, data: try JSONSerialization.data(withJSONObject: ["files": files]))
                    case ("GET", "/drive/v3/files/peer"):
                        return .init(status: 200, data: original)
                    case ("GET", "/drive/v3/files/own"):
                        return .init(status: 200, data: try XCTUnwrap(stored))
                    case ("POST", "/upload/drive/v3/files"):
                        writes.append("POST")
                        let body = try XCTUnwrap(request.httpBody)
                        let contentType = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
                        let boundary = try XCTUnwrap(contentType.components(separatedBy: "boundary=").dropFirst().first)
                        let header = Data("Content-Type: application/octet-stream\r\n\r\n".utf8)
                        let start = try XCTUnwrap(body.range(of: header)).upperBound
                        let trailer = Data("\r\n--\(boundary)--\r\n".utf8)
                        XCTAssertEqual(Data(body.suffix(trailer.count)), trailer)
                        stored = body.subdata(in: start..<(body.count - trailer.count))
                        return UploadHTTP.complete
                    case ("PATCH", "/upload/drive/v3/files/own"):
                        writes.append("PATCH")
                        stored = try XCTUnwrap(request.httpBody)
                        return UploadHTTP.complete
                    default:
                        XCTFail("Unexpected catalog request \(request)")
                        return .init(status: 404)
                    }
                }

                if size >= 1_000_000 {
                    do {
                        _ = try await drive.synchronizeCollections(local, device: device, cipher: PaddedCatalogCipher(size: size))
                        XCTFail("Accepted a \(size)-byte catalog")
                    } catch HistoryError.oversizedRecord {}
                    XCTAssertTrue(writes.isEmpty)
                    XCTAssertEqual(stored, previous)
                }

                let merged = try await drive.synchronizeCollections(local, device: device, cipher: accepted)
                XCTAssertEqual(merged, expected)
                XCTAssertEqual(stored?.count, 999_999)
                let restored = try await drive.synchronizeCollections(CollectionCatalog(), device: device, cipher: accepted)
                XCTAssertEqual(restored, expected)
                XCTAssertEqual(writes, [updating ? "PATCH" : "POST"])
            }
        }
    }

    @MainActor func testMultipartBoundaryAndPartialResumableAcknowledgement() async throws {
        defer { UploadHTTP.reply = nil }
        let drive = provider(folder: "sample-folder")
        var requests: [URLRequest] = []
        let total = 5_000_001
        let accepted = 3 * 1024 * 1024
        var bytes = Data(repeating: 0x3f, count: total)
        bytes[accepted] = 0xfe
        bytes[total - 1] = 0x01
        UploadHTTP.reply = { request in
            requests.append(request)
            switch requests.count {
            case 2: return UploadHTTP.initiated
            case 3: return .init(status: 308, headers: ["Range": "bytes=0-\(accepted - 1)"])
            default: return UploadHTTP.complete
            }
        }
        try await drive.upload(name: filename, ciphertext: Data(bytes.dropLast()))
        try await drive.upload(name: filename, ciphertext: bytes)
        XCTAssertEqual(requests.map(\.httpMethod), ["POST", "POST", "PUT", "PUT"])
        guard requests.count == 4 else { return }
        XCTAssertTrue(requests[0].url!.query!.contains("uploadType=multipart"))
        let start = requests[1]
        XCTAssertTrue(start.url!.query!.contains("uploadType=resumable"))
        XCTAssertEqual(start.value(forHTTPHeaderField: "X-Upload-Content-Length"), String(total))
        XCTAssertEqual(start.value(forHTTPHeaderField: "X-Upload-Content-Type"), "application/octet-stream")
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(start.httpBody)) as? [String: Any])
        XCTAssertEqual(metadata["parents"] as? [String], ["sample-folder"])
        XCTAssertEqual(metadata["name"] as? String, filename)
        for (request, span) in zip(requests.dropFirst(2), [0..<chunk, accepted..<total]) {
            XCTAssertEqual(request.url?.absoluteString, UploadHTTP.target)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Length"), String(span.count))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Range"), "bytes \(span.lowerBound)-\(span.upperBound - 1)/\(total)")
            XCTAssertTrue(request.httpBody == bytes.subdata(in: span))
        }
    }

    @MainActor func testInterruptedFinalPutChecksStatusWithoutCreatingADuplicate() async throws {
        defer { UploadHTTP.reply = nil }
        let drive = provider()
        var requests: [URLRequest] = []
        let total = 5_000_001
        UploadHTTP.reply = { [chunk] request in
            requests.append(request)
            switch requests.count {
            case 1: return UploadHTTP.initiated
            case 2: return .init(status: 308, headers: ["Range": "bytes=0-\(chunk - 1)"])
            case 3: throw URLError(.networkConnectionLost)
            default: return UploadHTTP.complete
            }
        }
        try await drive.upload(name: filename, ciphertext: Data(repeating: 1, count: total))
        XCTAssertEqual(requests.map(\.httpMethod), ["POST", "PUT", "PUT", "PUT"])
        let status = try XCTUnwrap(requests.last)
        XCTAssertEqual(status.url?.absoluteString, UploadHTTP.target)
        XCTAssertEqual(status.value(forHTTPHeaderField: "Content-Length"), "0")
        XCTAssertEqual(status.value(forHTTPHeaderField: "Content-Range"), "bytes */\(total)")
        XCTAssertTrue(status.httpBody?.isEmpty ?? true)
    }

    @MainActor func testArchiveAndMigrationResumeFromServerRangeAfterUnavailable() async throws {
        defer { UploadHTTP.reply = nil }
        let drive = provider()
        let part = ArchiveCloud.devicePrefix("test") + "1730000000000-" + UUID().uuidString + "-00000.bin"
        let total = 5_000_001
        let bytes = Data(repeating: 0xee, count: total + 9).dropFirst(9)
        for migration in [false, true] {
            var requests: [URLRequest] = []
            let offset = migration ? 0 : 43
            UploadHTTP.reply = { [chunk] request in
                requests.append(request)
                switch requests.count {
                case 1: return UploadHTTP.initiated
                case 2: return .init(status: 503)
                case 3: return .init(status: 308, headers: offset == 0 ? [:] : ["Range": "bytes=0-42"])
                case 4: return .init(status: 308, headers: ["Range": "bytes=0-\(offset + chunk - 1)"])
                default: return .init(status: 201, data: UploadHTTP.complete.data)
                }
            }
            if migration { try await drive.migrationWrite(name: filename, bytes: bytes) }
            else { try await drive.archiveWrite(name: part, bytes: bytes) }
            XCTAssertEqual(requests.count, 5)
            guard requests.count == 5 else { return }
            let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(requests[0].httpBody)) as? [String: Any])
            XCTAssertEqual(metadata["parents"] as? [String], ["appDataFolder"])
            XCTAssertEqual(metadata["name"] as? String, migration ? filename : part)
            XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Content-Range"), "bytes */\(total)")
            XCTAssertEqual(requests[3].value(forHTTPHeaderField: "Content-Range"), "bytes \(offset)-\(offset + chunk - 1)/\(total)")
            XCTAssertEqual(requests[4].httpBody?.count, total - offset - chunk)
        }
    }

    @MainActor func testExpiredIncompleteSessionRestartsOnlyOnce() async throws {
        defer { UploadHTTP.reply = nil }
        var methods: [String] = []
        UploadHTTP.reply = { request in
            methods.append(request.httpMethod!)
            return request.httpMethod == "POST" ? UploadHTTP.initiated : .init(status: 404)
        }
        do {
            try await provider().upload(name: filename, ciphertext: Data(repeating: 9, count: 5_000_001))
            XCTFail("Expired session accepted")
        } catch { XCTAssertEqual((error as? GoogleDriveFailure)?.statusCode, 404) }
        XCTAssertEqual(methods, ["POST", "PUT", "POST", "PUT"])
    }

    @MainActor func testLostFinalReplyThenExpiredStatusNeverRestartsTheUpload() async throws {
        defer { UploadHTTP.reply = nil }
        var calls = 0
        UploadHTTP.reply = { [chunk] _ in
            calls += 1
            switch calls {
            case 1: return UploadHTTP.initiated
            case 2: return .init(status: 308, headers: ["Range": "bytes=0-\(chunk - 1)"])
            case 3: throw URLError(.timedOut)
            default: return .init(status: 404)
            }
        }
        do {
            try await provider().upload(name: filename, ciphertext: Data(repeating: 9, count: 5_000_001))
            XCTFail("Unconfirmed final write accepted")
        } catch { XCTAssertEqual((error as? GoogleDriveFailure)?.statusCode, 404) }
        XCTAssertEqual(calls, 4)
    }

    @MainActor func testInvalidUploadCoordinatesAndEarlySuccessStopImmediately() async throws {
        defer { UploadHTTP.reply = nil }
        let bytes = Data(repeating: 1, count: 5_000_001)
        let drive = provider()
        for value in ["https://example.invalid/upload/drive/v3/files?upload_id=test",
                      "http://www.googleapis.com/upload/drive/v3/files?upload_id=test",
                      "https://www.googleapis.com/other?upload_id=test"] {
            var calls = 0
            UploadHTTP.reply = { _ in
                calls += 1
                return .init(status: 200, headers: ["Location": value])
            }
            do { try await drive.upload(name: filename, ciphertext: bytes); XCTFail("Unexpected destination") }
            catch { XCTAssertEqual((error as? URLError)?.code, .badServerResponse) }
            XCTAssertEqual(calls, 1)
        }
        let invalid: [UploadHTTP.Reply] = [
            .init(status: 308, headers: ["Range": "bytes=0-\(chunk)"]),
            .init(status: 308, headers: ["Range": "bytes=5-12"]),
            .init(status: 308, headers: ["Range": "bytes=0-\(Int.max)"]),
            .init(status: 308, headers: ["Location": UploadHTTP.target]),
            UploadHTTP.complete
        ]
        for reply in invalid {
            var calls = 0
            UploadHTTP.reply = { _ in calls += 1; return calls == 1 ? UploadHTTP.initiated : reply }
            do { try await drive.upload(name: filename, ciphertext: bytes); XCTFail("Invalid position accepted") }
            catch { XCTAssertEqual((error as? URLError)?.code, .badServerResponse) }
            XCTAssertEqual(calls, 2)
        }
    }

    @MainActor func testStatusWithNoReceivedBytesDoesNotSpendAnExtraRetry() async throws {
        defer { UploadHTTP.reply = nil }
        var requests: [URLRequest] = []
        UploadHTTP.reply = { [chunk] request in
            requests.append(request)
            switch requests.count {
            case 1: return UploadHTTP.initiated
            case 2, 4: return .init(status: 503, headers: ["Retry-After": "1"])
            case 3, 5: return .init(status: 308)
            case 6: return .init(status: 308, headers: ["Range": "bytes=0-\(chunk - 1)"])
            default: return UploadHTTP.complete
            }
        }
        try await provider().upload(name: filename, ciphertext: Data(repeating: 4, count: 5_000_001))
        let part = "bytes 0-\(chunk - 1)/5000001", query = "bytes */5000001"
        XCTAssertEqual(requests.dropFirst().compactMap { $0.value(forHTTPHeaderField: "Content-Range") },
                       [part, query, part, query, part, "bytes \(chunk)-5000000/5000001"])
    }

    @MainActor func testTerminalDriveFailureDoesNotCreateAnotherUpload() async throws {
        defer { UploadHTTP.reply = nil }
        let drive = provider()
        for status in [401, 403, 413] {
            var calls = 0
            UploadHTTP.reply = { _ in
                calls += 1
                return calls == 1 ? UploadHTTP.initiated : .init(status: status, data: Data("fixture-detail".utf8))
            }
            do {
                try await drive.upload(name: filename, ciphertext: Data(repeating: 4, count: 5_000_001))
                XCTFail("Drive error accepted")
            } catch {
                XCTAssertEqual((error as? GoogleDriveFailure)?.statusCode, status)
                XCTAssertFalse(error.localizedDescription.contains("fixture-detail"))
                XCTAssertFalse(error.localizedDescription.contains("upload_id"))
            }
            XCTAssertEqual(calls, 2)
        }
    }

    @MainActor func testServerMayConsistentlyAcceptSmallerChunks() async throws {
        defer { UploadHTTP.reply = nil }
        let total = 5_000_001
        var position = 0
        UploadHTTP.reply = { [chunk] request in
            if request.httpMethod == "POST" { return UploadHTTP.initiated }
            let end = min(total, position + chunk)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Range"), "bytes \(position)-\(end - 1)/\(total)")
            position = min(total, position + 256 * 1024)
            return position == total ? UploadHTTP.complete : .init(status: 308, headers: ["Range": "bytes=0-\(position - 1)"])
        }
        try await provider().upload(name: filename, ciphertext: Data(repeating: 4, count: total))
        XCTAssertEqual(position, total)
    }

    @MainActor func testTinyAcknowledgementsCannotLoopForever() async throws {
        defer { UploadHTTP.reply = nil }
        var calls = 0
        UploadHTTP.reply = { _ in
            calls += 1
            if calls == 1 { return UploadHTTP.initiated }
            if calls > 30 { throw URLError(.cancelled) }
            return .init(status: 308, headers: ["Range": "bytes=0-\(calls - 2)"])
        }
        do {
            try await provider().upload(name: filename, ciphertext: Data(repeating: 4, count: 5_000_001))
            XCTFail("Never completed")
        } catch { XCTAssertEqual((error as? URLError)?.code, .badServerResponse) }
        XCTAssertTrue((3...30).contains(calls))
    }

    @MainActor func testEncryptedAttachmentSyncResumesWithoutLosingBytesThenReopens() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { UploadHTTP.reply = nil; try? FileManager.default.removeItem(at: root) }
        let sourceKey = try Vault(rawKey: Vault.randomKey())
        let targetKey = try Vault(rawKey: Vault.randomKey())
        let wireKey = try Vault(rawKey: Vault.randomKey())
        func open(_ device: String, _ key: Vault) throws -> HistorySession {
            let journal = try EncryptedFileJournal(directory: root.appendingPathComponent(device), cipher: key)
            return try HistorySession(device: device, journal: journal, cipher: key)
        }
        let full = ProcessInfo.processInfo.environment["LENTA_TEST_FULL_DRIVE"] == "1"
        let size = full ? OperationCodec.maximumRepresentationBytes : 4_000_000
        let payload = Data(repeating: 0xff, count: size)
        let id = UUID(), source = try open("source", sourceKey)
        let content = ClipContent(kind: .files, text: "example.pdf", source: "Fixture", deviceName: "Mac",
            fingerprint: id.uuidString, representations: ["com.adobe.pdf": payload], fileName: "example.pdf")
        let operation = try await source.changeAsync(.insert(content), clipID: id)
        let filename = OperationCodec.filename(operation.id)
        var creates = 0, downloads = 0, writes = 0, expected = 0, queries = 0
        var stored = Data()
        let split = 1_000_003
        UploadHTTP.reply = { request in
            if request.httpMethod == "GET" {
                if request.url?.lastPathComponent == "stored" {
                    downloads += 1
                    return .init(status: 200, data: stored)
                }
                let files = expected > 0 && stored.count == expected ? [["id": "stored", "name": filename]] : []
                return .init(status: 200, data: try JSONSerialization.data(withJSONObject: ["files": files]))
            }
            if request.httpMethod == "POST" {
                creates += 1
                expected = try XCTUnwrap(request.value(forHTTPHeaderField: "X-Upload-Content-Length").flatMap(Int.init))
                return UploadHTTP.initiated
            }
            let range = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Range"))
            if range == "bytes */\(expected)" {
                queries += 1
                XCTAssertEqual(stored.count, split)
            } else {
                let body = try XCTUnwrap(request.httpBody)
                XCTAssertEqual(range, "bytes \(stored.count)-\(stored.count + body.count - 1)/\(expected)")
                writes += 1
                if writes == 1 {
                    stored.append(body.prefix(split))
                    throw URLError(.networkConnectionLost)
                }
                stored.append(body)
            }
            return stored.count == expected ? UploadHTTP.complete :
                .init(status: 308, headers: ["Range": "bytes=0-\(stored.count - 1)"])
        }
        let first = try await source.synchronize(with: provider(), transportCipher: wireKey)
        XCTAssertEqual(first.uploaded, 1)
        XCTAssertEqual(first.pending, 0)
        let target = try open("target", targetKey)
        let second = try await target.synchronize(with: provider(), transportCipher: wireKey)
        XCTAssertEqual(second.downloaded, 1)
        XCTAssertEqual(second.uploaded, 0)
        let reopened = try open("target", targetKey)
        XCTAssertTrue(reopened.replica.clips[id]?.content?.value.representations["com.adobe.pdf"] == payload)
        let repeated = try await reopened.synchronize(with: provider(), transportCipher: wireKey)
        XCTAssertEqual(repeated.downloaded + repeated.uploaded + repeated.pending, 0)
        XCTAssertEqual([creates, queries, downloads], [1, 1, 1])
        XCTAssertEqual(stored.count, expected)
        XCTAssertEqual(writes, 1 + (expected - split + chunk - 1) / chunk)
        if full { print("LENTA_DRIVE_FIXTURE input=\(size) encrypted=\(expected) split=\(split) puts=\(writes) creates=\(creates) status=\(queries) downloads=\(downloads)") }
    }

    @MainActor func testCancelledOrChangedAccountCannotCommitAnotherPart() async throws {
        defer { UploadHTTP.reply = nil }
        let bytes = Data(repeating: 1, count: 5_000_001)
        let auth = GoogleOAuth(loadSavedCredentials: false)
        var calls = 0
        UploadHTTP.reply = { _ in calls += 1; return UploadHTTP.initiated }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UploadHTTP.self]
        var reads = 0
        let drive = GoogleDriveProvider(auth: auth, session: URLSession(configuration: configuration), tokenOverride: {
            reads += 1
            if reads == 2 { auth.cancelSignIn() }
            return "fixture"
        })
        do { try await drive.upload(name: filename, ciphertext: bytes); XCTFail("Changed account accepted") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(calls, 1)
        let task = Task { try await drive.upload(name: filename, ciphertext: bytes) }
        task.cancel()
        do { try await task.value; XCTFail("Cancellation ignored") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(calls, 1)
    }
}
