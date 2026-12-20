import XCTest
@testable import LentaCore

final class ReplicaTests: XCTestCase {
    let content = ClipContent(kind: .text, text: "Hello", source: "Notes", deviceName: "Mac", fingerprint: "x")

    func testVisibleHistoryOrdersTiesAndTouchesAndSkipsIncompleteOrDeletedCards() throws {
        let first = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let second = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        let touched = UUID(), deleted = UUID()
        var replica = Replica(device: "test")
        for id in [second, first, deleted, touched] { replica.make(.insert(content), clipID: id) }
        replica.make(.touch(content.copiedAt.addingTimeInterval(1)), clipID: touched)
        replica.make(.delete, clipID: deleted)
        replica.make(.title("Pending insertion"), clipID: UUID())
        XCTAssertEqual(replica.visible.map(\.id), [touched, first, second])
        XCTAssertEqual(replica.visible(matching: { $0.id != first }).map(\.id), [touched, second])
        var visited = 0
        XCTAssertThrowsError(try replica.visible(matching: { _ in
            visited += 1
            throw CancellationError()
        })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(visited, 1)
    }

    func testFavoriteDoesNotRollbackConcurrentRename() {
        let id = UUID()
        var a = Replica(device: "a"), b = Replica(device: "b")
        let insert = a.make(.insert(content), clipID: id); b.apply(insert)
        let favorite = a.make(.favorite(true), clipID: id)
        let rename = b.make(.title("A useful note"), clipID: id)
        a.apply(rename); b.apply(favorite)
        XCTAssertEqual(a.visible.first?.isFavorite, true)
        XCTAssertEqual(b.visible.first?.displayTitle, "A useful note")
        XCTAssertEqual(a.visible.first?.displayTitle, b.visible.first?.displayTitle)
    }

    func testDeleteArrivingBeforeInsertStillWins() {
        let id = UUID(); var a = Replica(device: "a"), b = Replica(device: "b")
        let insert = a.make(.insert(content), clipID: id)
        let delete = a.make(.delete, clipID: id)
        b.apply(delete); b.apply(insert)
        XCTAssertTrue(b.visible.isEmpty)
    }

    func testDuplicateDeliveryAndReplayConverge() throws {
        let id = UUID(); var a = Replica(device: "a"), b = Replica(device: "b")
        let insert = a.make(.insert(content), clipID: id)
        let rename = a.make(.title("renamed"), clipID: id)
        let star = a.make(.favorite(true), clipID: id)
        [star, insert, rename, insert, star].forEach { b.apply($0) }
        XCTAssertEqual(b.operations.count, 3)
        XCTAssertEqual(b.visible.first?.displayTitle, "renamed")
        let restored = try JSONDecoder().decode(Replica.self, from: JSONEncoder().encode(b))
        XCTAssertEqual(restored.visible.first?.isFavorite, true)
    }

    func testConcurrentSameFieldHasDeterministicWinner() {
        let id = UUID(); var a = Replica(device: "a"), b = Replica(device: "b")
        let x = HistoryOperation(clipID: id, stamp: Stamp(counter: 1, device: "a"), change: .title("A"))
        let y = HistoryOperation(clipID: id, stamp: Stamp(counter: 1, device: "b"), change: .title("B"))
        [x,y].forEach { a.apply($0) }; [y,x].forEach { b.apply($0) }
        XCTAssertEqual(a.clips[id]?.displayTitle, b.clips[id]?.displayTitle)
        XCTAssertEqual(a.clips[id]?.displayTitle, "B")
    }

    func testJournalFilenameV1() throws {
        struct Row: Decodable {
            let filename: String
            let accepts: Bool
        }
        struct Fixture: Decodable {
            let uuid: String
            let canonical: String
            let cases: [Row]
        }

        let json = """
        {
          "uuid": "01234567-89AB-4CDE-8F01-23456789ABCD",
          "canonical": "lenta-v1-01234567-89AB-4CDE-8F01-23456789ABCD.bin",
          "cases": [
            {"filename":"lenta-v1-01234567-89AB-4CDE-8F01-23456789ABCD.bin","accepts":true},
            {"filename":"lenta-v1-01234567-89ab-4cde-8f01-23456789abcd.bin","accepts":true},
            {"filename":"Lenta-v1-01234567-89AB-4CDE-8F01-23456789ABCD.bin","accepts":false},
            {"filename":"lenta-v1-01234567-89AB-4CDE-8F01-23456789ABCD.BIN","accepts":false},
            {"filename":"lenta-v1-01234567-89AB-4CDE-8F01-23456789ABCG.bin","accepts":false}
          ]
        }
        """
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(json.utf8))
        let id = try XCTUnwrap(UUID(uuidString: fixture.uuid))
        XCTAssertEqual(OperationCodec.filename(id), fixture.canonical)

        for row in fixture.cases {
            let expected: UUID? = row.accepts ? id : nil
            XCTAssertEqual(OperationCodec.identity(from: row.filename), expected, row.filename)
        }
    }
}

final class DeviceHistoryTests: XCTestCase {
    func testTouchAndFavoriteFromAnotherMacDoNotMoveHistoryOrigin() {
        var a = Replica(device: "a"), b = Replica(device: "b")
        let idA = UUID(), idB = UUID()
        let content = ClipContent(kind: .text, text: "Same text", source: "Test", deviceName: "Mac", fingerprint: "same")
        let insertedA = a.make(.insert(content), clipID: idA), insertedB = b.make(.insert(content), clipID: idB)
        a.apply(insertedB); b.apply(insertedA)
        let favorite = b.make(.favorite(true), clipID: idA), touch = b.make(.touch(Date()), clipID: idA)
        a.apply(favorite); a.apply(touch)
        XCTAssertEqual(a.history(on: "a").map(\.id), [idA])
        XCTAssertEqual(a.history(on: "b").map(\.id), [idB])
        XCTAssertTrue(a.clips[idA]!.isFavorite)
        XCTAssertTrue(a.history(on: "unknown").isEmpty)
    }
}
