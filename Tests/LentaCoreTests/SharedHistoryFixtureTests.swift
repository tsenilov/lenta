import Foundation
import XCTest
@testable import LentaCore

// Other platforms can consume the same UTF-8 lines. Each is the plaintext
// inside one envelope. Dates use Foundation seconds since 2001-01-01 UTC.
private struct PlainFixtureEnvelope: EnvelopeCipher {
    func open(_ data: Data) throws -> Data { data }
    func seal(_ data: Data) throws -> Data { data }
}

final class SharedHistoryFixtureTests: XCTestCase {
    func testInsertDeleteAndReplayFromPortableBytes() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent(".fixtures/history-v1.jsonl")
        let bytes = try Data(contentsOf: url)
        var lines = bytes.split(separator: 10, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        XCTAssertEqual(lines.count, 2)
        guard lines.count == 2 else { return }
        let clip = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000003"))
        let insertion = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000001"))
        let deletion = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000002"))
        let text = "Лента • Clipboard"
        let content = ClipContent(kind: .text, text: text, source: "Fixture", deviceName: "Device A",
                                  copiedAt: Date(timeIntervalSince1970: 1_700_000_000), fingerprint: "fixture-text-1")
        let expected = [
            HistoryOperation(id: insertion, clipID: clip, stamp: Stamp(counter: 1, device: "fixture-a"), change: .insert(content)),
            HistoryOperation(id: deletion, clipID: clip, stamp: Stamp(counter: 2, device: "fixture-b"), change: .delete)
        ]
        let cipher = PlainFixtureEnvelope()
        let operations = try zip(lines, expected).map { line, reference in
            let raw = Data(line)
            let name = OperationCodec.filename(reference.id)
            let decoded = try OperationCodec.decode(raw, name: name, cipher: cipher)
            XCTAssertEqual(decoded, reference)
            // Compare JSON objects, since key order is not part of the wire format.
            let encoded = try OperationCodec.encode(reference, cipher: cipher)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? NSDictionary)
            let current = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? NSDictionary)
            XCTAssertEqual(object, current)
            return decoded
        }
        var state = Replica(device: "reader")
        state.apply(operations[0])
        XCTAssertEqual(state.visible.map(\.id), [clip])
        XCTAssertEqual(state.visible.first?.content?.value.text, text)
        XCTAssertEqual(state.clock, 1)
        state.apply(operations[0])
        XCTAssertEqual(state.operations.count, 1)
        XCTAssertEqual(state.visible.count, 1)
        state.apply(operations[1])
        XCTAssertTrue(state.visible.isEmpty)
        for op in operations { state.apply(op) }
        XCTAssertTrue(state.visible.isEmpty)
        XCTAssertEqual(state.clips[clip]?.deleted, true)
        XCTAssertEqual(state.operations.count, 2)
        XCTAssertEqual(state.clock, 2)

        var reversed = Replica(device: "second-reader")
        for op in operations.reversed() {
            reversed.apply(op)
            XCTAssertTrue(reversed.visible.isEmpty)
        }
        XCTAssertEqual(reversed.clips.count, 1)
        XCTAssertEqual(reversed.clips[clip]?.deleted, true)
        XCTAssertEqual(reversed.clips[clip]?.content, state.clips[clip]?.content)
        XCTAssertEqual(reversed.operations, state.operations)
        XCTAssertEqual(reversed.clock, state.clock)
    }
}
