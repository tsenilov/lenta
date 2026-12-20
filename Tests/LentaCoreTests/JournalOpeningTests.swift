import XCTest
@testable import LentaCore

private struct OpeningFixtureCipher: EnvelopeCipher {
    func seal(_ data: Data) throws -> Data { Data([7]) + data }
    func open(_ data: Data) throws -> Data {
        guard data.first == 7 else { throw HistoryError.corruptRecord }
        return data.dropFirst()
    }
}

final class JournalOpeningTests: XCTestCase {
    private let cipher = OpeningFixtureCipher()

    @MainActor func testBatchReadMatchesSerialAndReopensWithoutStaleRecords() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let journal = try EncryptedFileJournal(directory: directory, cipher: cipher)
        defer { try? FileManager.default.removeItem(at: directory) }
        var replica = Replica(device: "local")
        let bytes = Data(repeating: 3, count: 1_048_576)
        let image = ClipContent(kind: .image, text: "", source: "Test", deviceName: "Mac",
                                fingerprint: "image", representations: ["public.png": bytes])
        let target = replica.make(.insert(image), clipID: UUID())
        for index in 0..<1024 {
            let content = ClipContent(kind: .text, text: "Card \(index)", source: "Test", deviceName: "Mac",
                                      fingerprint: String(index))
            replica.make(.insert(content), clipID: UUID())
        }
        for operation in replica.operations.values {
            let file = directory.appendingPathComponent(OperationCodec.filename(operation.id))
            try OperationCodec.encode(operation, cipher: cipher).write(to: file)
        }
        let start = ProcessInfo.processInfo.systemUptime
        let serial = try journal.load()
        let middle = ProcessInfo.processInfo.systemUptime
        let parallel = try await journal.initialRecords()
        let end = ProcessInfo.processInfo.systemUptime
        print("LENTA_JOURNAL records=\(serial.count) serial_ms=\((middle-start)*1000) startup_ms=\((end-middle)*1000)")
        XCTAssertEqual(serial.count, 1025)
        XCTAssertEqual(parallel.count, serial.count)
        let expected = Dictionary(uniqueKeysWithValues: serial.map { ($0.id, $0) })
        XCTAssertEqual(Set(parallel.map(\.id)), Set(expected.keys))
        for operation in parallel { XCTAssertEqual(operation, expected[operation.id]) }

        let purge = replica.make(.purge([target.id]), clipID: target.clipID)
        try journal.append(purge)
        let result = try await HistorySession.open(device: "local", directory: directory, cipher: cipher)
        XCTAssertEqual(result.library.visible.count, 1024)
        XCTAssertNil(result.session.duplicate(fingerprint: "image"))
        XCTAssertNil(result.session.replica.operations[target.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(OperationCodec.filename(target.id)).path))
        let reopened = try await HistorySession.open(device: "local", directory: directory, cipher: cipher)
        XCTAssertEqual(reopened.session.replica.operations, result.session.replica.operations)
    }

    @MainActor func testFailurePreventsPurgeUntilEveryFileIsVerified() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let journal = try EncryptedFileJournal(directory: directory, cipher: cipher)
        defer { try? FileManager.default.removeItem(at: directory) }
        var replica = Replica(device: "local")
        let record = replica.make(.title("original"), clipID: UUID())
        let alias = directory.appendingPathComponent(OperationCodec.filename(record.id).lowercased())
        let valid = try OperationCodec.encode(record, cipher: cipher)
        try valid.write(to: alias)
        try journal.append(replica.make(.purge([record.id]), clipID: record.clipID))
        let other = replica.make(.delete, clipID: UUID())
        let mismatch = try OperationCodec.encode(other, cipher: cipher)
        let invalid: [(Data, HistoryError)] = [
            (Data([7]), .corruptRecord),
            (Data(repeating: 2, count: 1_048_577), .corruptRecord),
            (mismatch, .identityCollision)
        ]
        for (bytes, expected) in invalid {
            try bytes.write(to: alias)
            do {
                _ = try await HistorySession.open(device: "local", directory: directory, cipher: cipher)
                XCTFail("Unverified journal was opened")
            } catch {
                XCTAssertEqual(error as? HistoryError, expected)
            }
            XCTAssertEqual(try Data(contentsOf: alias), bytes)
        }
        try valid.write(to: alias)
        _ = try await HistorySession.open(device: "local", directory: directory, cipher: cipher)
        XCTAssertFalse(FileManager.default.fileExists(atPath: alias.path))
    }
}
