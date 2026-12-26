import XCTest
#if canImport(Darwin)
import Darwin
#endif
@testable import LentaCore

final class BoundedFileTests: XCTestCase {
    func testManagedRecordRejectsHardLinksWhileDocumentsCanStillOpen() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let file = directory.appendingPathComponent(OperationCodec.filename(UUID()))
        let link = directory.appendingPathComponent("linked-document")
        let bytes = Data([42])
        try bytes.write(to: file)
        XCTAssertEqual(try BoundedFile.readJournalRecord(file), bytes)
        try files.linkItem(at: file, to: link)
        XCTAssertEqual(try BoundedFile.read(link, maximumBytes: 1), bytes)
        XCTAssertThrowsError(try BoundedFile.readJournalRecord(file)) {
            XCTAssertEqual($0 as? HistoryError, .corruptRecord)
        }
    }

    #if canImport(Darwin)
    func testFramedReaderDoesNotOpenLinksOrPipes() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let regular = directory.appendingPathComponent("regular")
        let link = directory.appendingPathComponent("link")
        let pipe = directory.appendingPathComponent("pipe")
        try Data([42, 43, 44]).write(to: regular)
        try files.createSymbolicLink(at: link, withDestinationURL: regular)
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        let bytes = try BoundedFile.withRegularFile(regular) { file, size in
            XCTAssertEqual(size, 3)
            return try file.read(upToCount: 1)
        }
        XCTAssertEqual(bytes, Data([42]))
        for path in [link, pipe] {
            XCTAssertThrowsError(try BoundedFile.withRegularFile(path) { _, _ in
                XCTFail("Expected rejection before reading")
            }) { XCTAssertEqual($0 as? HistoryError, .corruptRecord) }
        }
    }
    #endif

    func testJournalRecordReaderPreservesFileAndSizeChecks() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let file = directory.appendingPathComponent(OperationCodec.filename(UUID()))
        XCTAssertThrowsError(try BoundedFile.readJournalRecord(file))
        let bytes = Data(repeating: 9, count: 65537)
        try bytes.write(to: file)
        XCTAssertEqual(try BoundedFile.readJournalRecord(file), bytes)
        let link = directory.appendingPathComponent(OperationCodec.filename(UUID()))
        try manager.createSymbolicLink(at: link, withDestinationURL: file)
        for invalid in [directory, link] {
            XCTAssertThrowsError(try BoundedFile.readJournalRecord(invalid)) {
                XCTAssertEqual($0 as? HistoryError, .corruptRecord)
            }
        }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(OperationCodec.maximumBytes) + 1)
        try handle.close()
        XCTAssertThrowsError(try BoundedFile.readJournalRecord(file)) {
            XCTAssertEqual($0 as? HistoryError, .oversizedRecord)
        }
    }

    func testExactEmptyOversizedAndNonRegularFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let file = directory.appendingPathComponent("document.json")
        XCTAssertThrowsError(try BoundedFile.read(file,maximumBytes:0)) {
            let error = $0 as NSError
            XCTAssertEqual(error.domain, NSCocoaErrorDomain)
            XCTAssertTrue([NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code))
        }
        try Data().write(to:file)
        XCTAssertEqual(try BoundedFile.read(file,maximumBytes:0),Data())
        try Data(repeating:7,count:65537).write(to:file)
        XCTAssertEqual(try BoundedFile.read(file,maximumBytes:65537).count,65537)
        XCTAssertThrowsError(try BoundedFile.read(file,maximumBytes:65536))
        XCTAssertThrowsError(try BoundedFile.read(directory,maximumBytes:100))
        let link = directory.appendingPathComponent("symlink")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:file)
        XCTAssertThrowsError(try BoundedFile.read(link,maximumBytes:100000))
        XCTAssertThrowsError(try BoundedFile.read(URL(string:"https://example.test/file")!,maximumBytes:100))
        XCTAssertThrowsError(try BoundedFile.read(file,maximumBytes:-1))
    }
    func testSparseOversizedDocumentIsRejectedWithoutLoadingItsBody() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:file) }
        XCTAssertTrue(FileManager.default.createFile(atPath:file.path,contents:nil))
        let handle = try FileHandle(forWritingTo:file); try handle.truncate(atOffset:512 * 1024 * 1024); try handle.close()
        do { _ = try BoundedFile.read(file,maximumBytes:4_000_000); XCTFail() }
        catch { XCTAssertEqual(error as? HistoryError,.oversizedRecord) }
    }
}
