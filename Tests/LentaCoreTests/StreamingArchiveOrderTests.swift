import Foundation
import XCTest
@testable import LentaCore

final class StreamingArchiveOrderTests: XCTestCase {
    private struct TestCipher: EnvelopeCipher {
        private let marker = Data("ORDER-TEST:".utf8)

        func seal(_ data: Data) throws -> Data { marker + data }

        func open(_ data: Data) throws -> Data {
            guard data.starts(with: marker) else { throw HistoryError.corruptRecord }
            return Data(data.dropFirst(marker.count))
        }
    }

    func testReadRejectsReorderedAndRepeatedOperationFramesBeforeVisitingThem() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }

        let original = directory.appendingPathComponent("original.lentabackup")
        let header = ArchiveHeader(salt: Data(repeating: 7, count: 16))
        let cipher = TestCipher()
        let operations = (1...3).map {
            HistoryOperation(clipID: UUID(), stamp: Stamp(counter: UInt64($0), device: "test"), change: .favorite(true))
        }
        let manifest = ArchiveManifest(operationCount: operations.count, catalog: Data(), settings: Data(), devices: Data())
        try StreamingArchive.write(to: original, header: header, manifest: manifest, operations: operations, cipher: cipher)

        var visited: [HistoryOperation] = []
        let restored = try StreamingArchive.read(from: original, expectedHeader: header, cipher: cipher) { visited.append($0) }
        XCTAssertEqual(restored.operationCount, operations.count)
        XCTAssertEqual(visited, operations)

        let bytes = try Data(contentsOf: original)
        // The header is magic (8 bytes), salt (16 bytes), and rounds (4 bytes).
        let headerSize = 8 + 16 + 4
        let frames = try archiveFrames(in: bytes, after: headerSize)
        guard frames.count == operations.count + 2 else {
            return XCTFail("Expected a manifest, three operation frames, and a footer")
        }
        let records = Array(frames.dropFirst().dropLast())

        // Keep the original header, manifest, footer, and frame count. Change only
        // the order or selection of intact length-prefixed operation frames.
        let variants: [(name: String, order: [Int], validPrefixCount: Int)] = [
            ("reordered", [0, 2, 1], 1),
            ("repeated", [0, 1, 1], 2)
        ]
        for variant in variants {
            var modified = Data(bytes.prefix(headerSize))
            modified.append(frames[0])
            for index in variant.order { modified.append(records[index]) }
            modified.append(frames[frames.count - 1])
            let file = directory.appendingPathComponent("\(variant.name).lentabackup")
            try modified.write(to: file)

            var delivered: [HistoryOperation] = []
            XCTAssertThrowsError(try StreamingArchive.read(from: file, expectedHeader: header, cipher: cipher) {
                delivered.append($0)
            }, variant.name) {
                XCTAssertEqual($0 as? HistoryError, .corruptRecord, variant.name)
            }
            XCTAssertEqual(delivered, Array(operations.prefix(variant.validPrefixCount)), variant.name)
        }
    }

    private func archiveFrames(in bytes: Data, after headerSize: Int) throws -> [Data] {
        guard bytes.count >= headerSize else { throw HistoryError.corruptRecord }
        var frames: [Data] = []
        var offset = headerSize
        while offset < bytes.count {
            guard bytes.count - offset >= 4 else { throw HistoryError.corruptRecord }
            let payloadStart = offset + 4
            let length = Int(bytes[offset..<payloadStart].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            guard length > 0, length <= bytes.count - payloadStart else { throw HistoryError.corruptRecord }
            let end = payloadStart + length
            frames.append(Data(bytes[offset..<end]))
            offset = end
        }
        return frames
    }
}
