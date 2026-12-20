import XCTest
@testable import LentaCore

private struct FailingArchiveCipher: EnvelopeCipher {
    enum Failure: Error, Equatable { case sealOperation(UUID) }
    private struct Record: Decodable { let operation: HistoryOperation }
    private let marker = Data("ARCHIVE:".utf8)
    let failingOperationID: UUID?

    func seal(_ data: Data) throws -> Data {
        if let failingOperationID,
           let record = try? JSONDecoder().decode(Record.self, from: data),
           record.operation.id == failingOperationID {
            throw Failure.sealOperation(failingOperationID)
        }
        return marker + data
    }

    func open(_ data: Data) throws -> Data {
        guard data.starts(with: marker) else { throw HistoryError.corruptRecord }
        return Data(data.dropFirst(marker.count))
    }
}

final class StreamingArchiveCipherFailureTests: XCTestCase {
    func testOperationSealFailurePreservesReadableArchiveAndAllowsRetry() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let file = directory.appendingPathComponent("history.lentabackup")
        let header = ArchiveHeader(salt: Data(repeating: 7, count: 16))
        let cipher = FailingArchiveCipher(failingOperationID: nil)
        let operations = (1...4).map {
            HistoryOperation(clipID: UUID(), stamp: Stamp(counter: UInt64($0), device: "test"), change: .favorite(true))
        }
        let original = [operations[0]]
        let replacement = Array(operations.dropFirst())
        let originalManifest = ArchiveManifest(operationCount: original.count, catalog: Data("original".utf8),
                                               settings: Data(), devices: Data())
        let replacementManifest = ArchiveManifest(operationCount: replacement.count, catalog: Data("replacement".utf8),
                                                  settings: Data(), devices: Data())

        func checkArchive(_ expected: ArchiveManifest, operations: [HistoryOperation]) throws {
            var restored: [HistoryOperation] = []
            let manifest = try StreamingArchive.read(from: file, expectedHeader: header, cipher: cipher) {
                restored.append($0)
            }
            XCTAssertEqual(manifest.catalog, expected.catalog)
            XCTAssertEqual(manifest.operationCount, expected.operationCount)
            XCTAssertEqual(restored, operations)
            XCTAssertEqual(try manager.contentsOfDirectory(atPath: directory.path), [file.lastPathComponent])
        }

        try StreamingArchive.write(to: file, header: header, manifest: originalManifest, operations: original, cipher: cipher)
        let originalBytes = try Data(contentsOf: file)
        try checkArchive(originalManifest, operations: original)

        let failingID = replacement[1].id
        let failingCipher = FailingArchiveCipher(failingOperationID: failingID)
        var completed: [Int] = []
        XCTAssertThrowsError(try StreamingArchive.write(to: file, header: header, manifest: replacementManifest,
                                                        operations: replacement, cipher: failingCipher) { count, _ in
            completed.append(count)
        }) {
            XCTAssertEqual($0 as? FailingArchiveCipher.Failure, .sealOperation(failingID))
        }
        XCTAssertEqual(completed, [0, 1], "The manifest and first operation must be written before sealing fails")
        XCTAssertEqual(try Data(contentsOf: file), originalBytes)
        try checkArchive(originalManifest, operations: original)

        try StreamingArchive.write(to: file, header: header, manifest: replacementManifest,
                                   operations: replacement, cipher: cipher)
        XCTAssertNotEqual(try Data(contentsOf: file), originalBytes)
        try checkArchive(replacementManifest, operations: replacement)
    }
}
