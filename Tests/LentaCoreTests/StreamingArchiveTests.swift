import XCTest
@testable import LentaCore

private struct ArchiveTestCipher: EnvelopeCipher {
    private let marker = Data("ARCHIVE:".utf8)

    func seal(_ data: Data) throws -> Data { marker + data }
    func open(_ data: Data) throws -> Data {
        guard data.starts(with: marker) else { throw HistoryError.corruptRecord }
        return Data(data.dropFirst(marker.count))
    }
}
final class StreamingArchiveTests: XCTestCase {
    func testPeerDeletionEvidenceRequiresAnExplicitManifestVersion() throws {
        var manifest = ArchiveManifest(operationCount: 0, catalog: Data(), settings: Data(), devices: Data())
        try manifest.validate()
        manifest.removedCards = [UUID()]
        XCTAssertThrowsError(try manifest.validate())
        manifest.version = 2
        try manifest.validate()
        manifest.operationCount = 100_000
        XCTAssertThrowsError(try manifest.validate())
        manifest.operationCount = 0
        manifest.removedCards = []
        XCTAssertThrowsError(try manifest.validate())
        manifest.removedCards = nil
        XCTAssertThrowsError(try manifest.validate())
    }

    func testWriteReleasesRecordTemporariesAndRoundTripsInOrder() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let header = ArchiveHeader(salt: Data(repeating: 3, count: 16))
        let cipher = ArchiveTestCipher()
        let operations = (1...3).reversed().map {
            HistoryOperation(clipID: UUID(), stamp: Stamp(counter: UInt64($0), device: "test"), change: .favorite(true))
        }
        let manifest = ArchiveManifest(operationCount: operations.count, catalog: Data(), settings: Data(), devices: Data())
        var progress: [Int] = []
        #if canImport(Darwin)
        weak var previous: NSObject?
        #endif
        func writeArchive() throws {
            try StreamingArchive.write(to: file, header: header, manifest: manifest, operations: operations, cipher: cipher) { completed, total in
                XCTAssertEqual(total, operations.count)
                progress.append(completed)
                #if canImport(Darwin)
                guard completed > 0 else { return }
                XCTAssertNil(previous)
                let temporary = NSObject()
                previous = temporary
                _ = Unmanaged.passRetained(temporary).autorelease()
                #endif
            }
            #if canImport(Darwin)
            XCTAssertNil(previous)
            #endif
        }
        #if canImport(Darwin)
        // Without a record pool, the sentinels would live until this outer pool drains.
        try autoreleasepool(invoking: writeArchive)
        #else
        try writeArchive()
        #endif
        XCTAssertEqual(progress, Array(0...operations.count))
        var restored: [HistoryOperation] = []
        try StreamingArchive.read(from: file, expectedHeader: header, cipher: cipher) { restored.append($0) }
        XCTAssertEqual(restored, operations)
    }

    func testReadReleasesFrameTemporariesAndPropagatesVisitorError() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let header = ArchiveHeader(salt: Data(repeating: 3, count: 16))
        let cipher = ArchiveTestCipher()
        let operations = (1...3).map {
            HistoryOperation(clipID: UUID(), stamp: Stamp(counter: UInt64($0), device: "test"), change: .favorite(true))
        }
        let manifest = ArchiveManifest(operationCount: operations.count, catalog: Data(), settings: Data(), devices: Data())
        try StreamingArchive.write(to: file, header: header, manifest: manifest, operations: operations, cipher: cipher)
        enum Stop: Error { case requested }
        var saved: [HistoryOperation] = []
        #if canImport(Darwin)
        weak var previous: NSObject?
        #endif
        XCTAssertThrowsError(try StreamingArchive.read(from: file, expectedHeader: header, cipher: cipher) { operation in
            #if canImport(Darwin)
            XCTAssertNil(previous)
            let temporary = NSObject()
            previous = temporary
            // Hold one reference until the enclosing autorelease pool drains.
            _ = Unmanaged.passRetained(temporary).autorelease()
            #endif
            saved.append(operation)
            if saved.count == 2 { throw Stop.requested }
        }) { XCTAssertTrue($0 is Stop) }
        #if canImport(Darwin)
        XCTAssertNil(previous)
        #endif
        XCTAssertEqual(saved, Array(operations.prefix(2)))
        var replayed: [HistoryOperation] = []
        try StreamingArchive.read(from: file, expectedHeader: header, cipher: cipher) { replayed.append($0) }
        XCTAssertEqual(replayed, operations)
    }

    func testStreamRoundTripAndRejectTruncationTrailingFramesAndInvalidHeader() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.lentabackup"), header = ArchiveHeader(salt:Data(repeating:7,count:16)), cipher = ArchiveTestCipher()
        var replica = Replica(device:"source")
        let id = UUID(); replica.make(.insert(ClipContent(kind:.text,text:"Saved",source:"Test",deviceName:"Mac",fingerprint:"saved")),clipID:id); replica.make(.favorite(true),clipID:id)
        let operations = replica.operations.values.sorted { $0.stamp < $1.stamp }
        let manifest = ArchiveManifest(operationCount:operations.count,catalog:Data("catalog".utf8),settings:Data(),devices:Data())
        try StreamingArchive.write(to:file,header:header,manifest:manifest,operations:operations,cipher:cipher)
        XCTAssertEqual(try StreamingArchive.header(at:file),header)
        var restored = Replica(device:"target")
        let result = try StreamingArchive.read(from:file,expectedHeader:header,cipher:cipher) { restored.apply($0) }
        XCTAssertEqual(result.catalog,manifest.catalog); XCTAssertEqual(restored.visible.first?.isFavorite,true)
        let original = try Data(contentsOf:file)
        try original.dropLast(1).write(to:file)
        XCTAssertThrowsError(try StreamingArchive.read(from:file,expectedHeader:header,cipher:cipher) { _ in })
        try (original + Data([0])).write(to:file)
        XCTAssertThrowsError(try StreamingArchive.read(from:file,expectedHeader:header,cipher:cipher) { _ in })
        try original.write(to:file)
        XCTAssertThrowsError(try StreamingArchive.read(from:file,expectedHeader:ArchiveHeader(salt:Data(repeating:0,count:16)),cipher:cipher) { _ in })
        var bad = original; bad.replaceSubrange(24..<28, with:Data(repeating:255,count:4)); try bad.write(to:file)
        XCTAssertThrowsError(try StreamingArchive.header(at:file),"Untrusted KDF cost is bounded before key derivation")
    }
    func testCancelledExportNeverReplacesExistingFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let url = directory.appendingPathComponent("existing"), original = Data("keep existing backup".utf8)
        try original.write(to:url)
        XCTAssertThrowsError(try StreamingArchive.write(to:url,header:ArchiveHeader(salt:Data(repeating:1,count:16)),manifest:ArchiveManifest(operationCount:0,catalog:Data(),settings:Data(),devices:Data()),operations:[],cipher:ArchiveTestCipher(),progress:{ _,_ in throw CancellationError() }))
        XCTAssertEqual(try Data(contentsOf:url),original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:directory.path),["existing"])
    }
}


extension StreamingArchiveTests {
    func testInterruptedReplacementAfterFirstRecordPreservesReadableBackup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("existing.lentabackup")
        let header = ArchiveHeader(salt: Data(repeating: 1, count: 16))
        let cipher = ArchiveTestCipher()
        let operations = (1...3).map {
            HistoryOperation(clipID: UUID(), stamp: Stamp(counter: UInt64($0), device: "test"), change: .favorite(true))
        }
        let original = ArchiveManifest(operationCount: 1, catalog: Data("original".utf8), settings: Data(), devices: Data())
        let replacement = ArchiveManifest(operationCount: 2, catalog: Data("replacement".utf8), settings: Data(), devices: Data())
        try StreamingArchive.write(to: file, header: header, manifest: original, operations: [operations[0]], cipher: cipher)
        let originalBytes = try Data(contentsOf: file)

        func assertOriginalIsIntact() throws {
            XCTAssertEqual(try Data(contentsOf: file), originalBytes)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [file.lastPathComponent])
            var restored: [HistoryOperation] = []
            let manifest = try StreamingArchive.read(from: file, expectedHeader: header, cipher: cipher) { restored.append($0) }
            XCTAssertEqual(manifest.catalog, original.catalog)
            XCTAssertEqual(restored, [operations[0]])
        }

        let work = Task.detached {
            try StreamingArchive.write(to: file, header: header, manifest: replacement,
                                       operations: Array(operations.dropFirst()), cipher: cipher) { completed, _ in
                if completed == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                XCTAssertLessThan(completed, 2)
            }
        }
        do { try await work.value; XCTFail("Cancelled export must not replace the backup") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        try assertOriginalIsIntact()

        var progress: [Int] = []
        XCTAssertThrowsError(try StreamingArchive.write(to: file, header: header, manifest: replacement,
                                                        operations: [operations[1], operations[1]], cipher: cipher) { completed, _ in
            progress.append(completed)
        }) { XCTAssertEqual($0 as? HistoryError, .identityCollision) }
        XCTAssertEqual(progress, [0, 1])
        try assertOriginalIsIntact()
    }

    func testCancellationAtFinalProgressDoesNotPublishEmptyArchive() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let file = directory.appendingPathComponent("existing"), original = Data("Keep previous complete archive".utf8)
        try original.write(to:file)
        let work = Task.detached {
            try StreamingArchive.write(to:file,header:ArchiveHeader(salt:Data(repeating:1,count:16)),manifest:ArchiveManifest(operationCount:0,catalog:Data(),settings:Data(),devices:Data()),operations:[],cipher:ArchiveTestCipher()) { _,_ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { try await work.value; XCTFail("Cancelled task must not publish its temporary file") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(try Data(contentsOf:file),original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:directory.path),["existing"])
    }
}

extension StreamingArchiveTests {
    func testArchiveBinaryFieldsHaveTheSameSizeForZeroAndSlashHeavyData() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let header = ArchiveHeader(salt: Data(repeating: 1, count: 16))
        let cipher = ArchiveTestCipher()
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        func roundTrip(_ byte: UInt8) throws -> Int {
            let data = Data(repeating: byte, count: 4096)
            var manifest = ArchiveManifest(operationCount: 1, catalog: data, settings: data, devices: data)
            manifest.createdAt = date
            let value = ClipContent(kind: .files, text: "file.pdf", source: "Test", deviceName: "Mac",
                copiedAt: date, fingerprint: "pdf", representations: ["com.adobe.pdf": data])
            let op = HistoryOperation(clipID: UUID(), stamp: Stamp(counter: 1, device: "Mac"), change: .insert(value))
            try StreamingArchive.write(to: file, header: header, manifest: manifest, operations: [op], cipher: cipher)
            var records: [HistoryOperation] = []
            let restored = try StreamingArchive.read(from: file, expectedHeader: header, cipher: cipher) { records.append($0) }
            XCTAssertEqual(records, [op])
            XCTAssertEqual([restored.catalog, restored.settings, restored.devices], [data, data, data])
            return try Data(contentsOf: file).count
        }
        XCTAssertEqual(try roundTrip(0xff), try roundTrip(0))
    }

    func testOversizedSealedManifestPreservesReadableBackup() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("existing.lentabackup")
        let header = ArchiveHeader(salt: Data(repeating: 1, count: 16))
        let cipher = ArchiveTestCipher()
        let original = ArchiveManifest(operationCount: 0, catalog: Data("catalog".utf8),
                                       settings: Data("settings".utf8), devices: Data("devices".utf8))
        try StreamingArchive.write(to: file, header: header, manifest: original, operations: [], cipher: cipher)
        let originalBytes = try Data(contentsOf: file)

        // Force a one-byte overflow after sealing, independent of JSON escaping.
        struct OversizedSeal: EnvelopeCipher {
            func seal(_ bytes: Data) throws -> Data {
                // Keep the footer valid so only the manifest can trigger rejection.
                if bytes.count <= 4_000_000 { return try ArchiveTestCipher().seal(bytes) }
                return Data(repeating: 1, count: 9_000_001)
            }
            func open(_ bytes: Data) throws -> Data { throw HistoryError.corruptRecord }
        }
        var replacement = original
        replacement.settings = Data(repeating: 0xff, count: 4_000_000)
        try replacement.validate()
        let encoded = try OperationCodec.storageEncoder().encode(replacement)
        XCTAssertLessThanOrEqual(encoded.count, 9_000_000)
        XCTAssertEqual(try OversizedSeal().seal(encoded).count, 9_000_001)
        XCTAssertThrowsError(try StreamingArchive.write(to: file, header: header, manifest: replacement,
                                                        operations: [], cipher: OversizedSeal())) {
            XCTAssertEqual($0 as? HistoryError, .oversizedRecord)
        }
        XCTAssertEqual(try Data(contentsOf: file), originalBytes)
        let restored = try StreamingArchive.read(from: file, expectedHeader: header, cipher: cipher) { _ in
            XCTFail("The original backup contains no operations")
        }
        XCTAssertEqual(restored.catalog, original.catalog)
        XCTAssertEqual(restored.settings, original.settings)
        XCTAssertEqual(restored.devices, original.devices)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [file.lastPathComponent])
    }
}
