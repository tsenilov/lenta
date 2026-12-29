import XCTest
@testable import Lenta

final class SpotlightCapacityTests: XCTestCase {
    func testLargeSnapshotDropsOnlyOptionalDigest() {
        let first = UUID(), second = UUID()
        let projection = Data(repeating: 1, count: 32)
        let extended = projection + Data(repeating: 2, count: 32)
        let input = [first: projection, second: extended]
        XCTAssertEqual(SpotlightIndex.checkpointDigests(input, extendedLimit: 2), input)
        XCTAssertEqual(SpotlightIndex.checkpointDigests(input, extendedLimit: 1),
                       [first: projection, second: projection])
    }
}
