import XCTest
import LentaCore
@testable import Lenta

final class NearbyCardsTests: XCTestCase {
    private func insert(_ time: Int, into replica: inout Replica, id: UUID = UUID()) -> UUID {
        let content = ClipContent(kind: .text, text: "Card \(time)", source: "Notes", deviceName: "Mac",
                                  copiedAt: Date(timeIntervalSince1970: Double(time)), fingerprint: id.uuidString)
        replica.make(.insert(content), clipID: id)
        return id
    }

    func testUsesCopyTimeAndDeviceIdentityRegardlessOfPasteOrShelfOrder() async throws {
        var replica = Replica(device: "left"), other = Replica(device: "right")
        let center = insert(40, into: &replica)
        let ids = [70, 50, 20, 10, 30, 60].map { insert($0, into: &replica) }
        replica.make(.touch(Date()), clipID: ids[4])
        replica.make(.favorite(true), clipID: ids[0])
        replica.make(.collection("Work"), clipID: ids[2])
        _ = insert(41, into: &other)
        for operation in other.operations.values { replica.apply(operation) }
        let result = try await NearbyCards.scan(replica.clips, around: center)
        XCTAssertEqual(result, [ids[2], ids[4], center, ids[1], ids[5]])
    }

    func testTiesUseInsertStampAndRefreshAfterDeleteAndRecopy() async throws {
        var replica = Replica(device: "left")
        let ids = (0..<6).map { _ in insert(10, into: &replica) }
        let center = ids[2]
        var result = try await NearbyCards.scan(replica.clips, around: center)
        XCTAssertEqual(result, Array(ids.prefix(5)))
        replica.make(.delete, clipID: ids[3])
        result = try await NearbyCards.scan(replica.clips, around: center)
        XCTAssertEqual(result, [ids[0], ids[1], center, ids[4], ids[5]])
        _ = insert(20, into: &replica, id: center)
        result = try await NearbyCards.scan(replica.clips, around: center)
        XCTAssertEqual(result, [ids[4], ids[5], center])
        replica.make(.delete, clipID: center)
        result = try await NearbyCards.scan(replica.clips, around: center)
        XCTAssertTrue(result.isEmpty)
    }

    func testOnlyAnchorAndIncompleteRecord() async throws {
        var replica = Replica(device: "left")
        let center = insert(1, into: &replica)
        replica.make(.title("Pending"), clipID: UUID())
        let result = try await NearbyCards.scan(replica.clips, around: center)
        XCTAssertEqual(result, [center])
    }
}
