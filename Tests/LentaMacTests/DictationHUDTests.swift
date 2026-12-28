import AppKit
import XCTest
@testable import Lenta

@MainActor final class DictationHUDTests: XCTestCase {
    private let size = CGSize(width: 180, height: 34)
    private let visible = CGRect(x: -1200, y: 40, width: 1200, height: 830)

    func testZeroWidthCaretAbovePrimaryDisplay() async {
        let caret = DictationHUD.convert(CGRect(x: 350, y: -300, width: 0, height: 20), primaryHeight: 900)
        XCTAssertEqual(caret, CGRect(x: 350, y: 1180, width: 0, height: 20))
        let frame = DictationHUD.position(size: size, caret: caret, pointer: .zero,
                                          visible: CGRect(x: 0, y: 900, width: 1400, height: 900))
        XCTAssertEqual(frame.midX, caret.midX)
        XCTAssertEqual(frame.maxY, caret.minY - 6)
    }

    func testFlipsAboveDockAndClampsOnLeftMonitor() async {
        for x in [-1199, -1] {
            let caret = CGRect(x: x, y: 52, width: 0, height: 18)
            let frame = DictationHUD.position(size: size, caret: caret, pointer: .zero, visible: visible)
            XCTAssertTrue(visible.insetBy(dx: 8, dy: 8).contains(frame))
            XCTAssertEqual(frame.minY, caret.maxY + 6)
        }
    }

    func testFallbackFitsLongTranslation() async {
        let frame = DictationHUD.position(size: CGSize(width: 1500, height: 34), caret: nil, pointer: CGPoint(x: -600, y: 400), visible: visible)
        XCTAssertTrue(visible.contains(frame))
        XCTAssertEqual(frame.midX, visible.midX)
        XCTAssertEqual(frame.minY, 400 - 18 - 34)
    }

    func testPointerFallbackClearsCursorAtBottomEdge() async {
        let pointer = CGPoint(x: -400, y: 60)
        let frame = DictationHUD.position(size: size, caret: nil, pointer: pointer, visible: visible)
        XCTAssertEqual(frame.midX, pointer.x)
        XCTAssertEqual(frame.minY, pointer.y + 18)
    }
}
