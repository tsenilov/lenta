import XCTest
@testable import Lenta

final class HotCornerTests: XCTestCase {
    func testDwellStartsOncePerVisitAndRestartsOnDisplayChange() {
        var visit = CornerVisit()
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        XCTAssertFalse(visit.changed(to: nil))
        XCTAssertTrue(visit.changed(to: screen))
        XCTAssertFalse(visit.changed(to: screen))
        XCTAssertTrue(visit.changed(to: nil))
        XCTAssertTrue(visit.changed(to: screen))
        XCTAssertTrue(visit.changed(to: screen.offsetBy(dx: 1440, dy: 0)))
    }

    func testCornersRespectScreenOriginAndSharedEdges() {
        let left = CGRect(x: -1440, y: -120, width: 1440, height: 900)
        let right = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let points: [(HotCorner, CGPoint)] = [
            (.topLeft, CGPoint(x: -1440, y: 779)),
            (.topRight, CGPoint(x: -1, y: 779)),
            (.bottomLeft, CGPoint(x: -1440, y: -120)),
            (.bottomRight, CGPoint(x: -1, y: -120))
        ]
        for (corner, point) in points {
            XCTAssertEqual(HotCorner.allCases.filter { $0.hit(point, in: left) }, [corner])
            XCTAssertFalse(corner.hit(point, in: right))
        }
        XCTAssertFalse(HotCorner.topRight.hit(CGPoint(x: 0, y: 779), in: left))
        XCTAssertFalse(HotCorner.topLeft.hit(CGPoint(x: 5, y: 1079), in: right))
        XCTAssertTrue(HotCorner.bottomLeft.hit(.zero, in: right))
    }
}
