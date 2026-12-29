import AppKit
import SwiftUI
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

    private let icon = CGSize(width: 20, height: 20)

    func testIndicatorUsesInsertionPointWithinTallEditor() async {
        let control = CGRect(x: -1140, y: 121, width: 380, height: 164)
        for x in [-1138, -1101, -763] {
            let caret = CGRect(x: x, y: 245, width: 0, height: 18)
            let frame = DictationHUD.indicatorPosition(size: icon, caret: caret, control: control, visible: visible)
            XCTAssertTrue(control.contains(frame))
            XCTAssertEqual(frame.maxY, caret.minY - 2)
            XCTAssertLessThanOrEqual(abs(frame.midX - caret.midX), 10)
        }
    }

    func testSingleLineStaysInsideAndAvoidsCaret() async {
        let control = CGRect(x: -1140, y: 122, width: 380, height: 22)
        for x in [-1138, -1101, -763] {
            let caret = CGRect(x: x, y: 124, width: 1, height: 18)
            let frame = DictationHUD.indicatorPosition(size: icon, caret: caret, control: control, visible: visible)
            XCTAssertTrue(control.contains(frame))
            XCTAssertFalse(frame.intersects(caret))
        }
    }

    func testMissingCaretUsesFieldAndMissingFieldUsesFixedStatus() async {
        let control = CGRect(x: -1140, y: 121, width: 380, height: 146)
        let frame = DictationHUD.indicatorPosition(size: icon, caret: nil, control: control, visible: visible)
        XCTAssertTrue(control.contains(frame))
        let status = DictationHUD.indicatorPosition(size: icon, caret: nil, control: nil, visible: visible)
        XCTAssertEqual(status.midX, visible.midX)
        XCTAssertTrue(visible.contains(status))
    }

    func testCaretOnLowerDisplayIgnoresUnrelatedControl() async {
        let display = CGRect(x: 0, y: -1080, width: 1920, height: 1055)
        let caret = DictationHUD.convert(CGRect(x: 600, y: 1060, width: 0, height: 20), primaryHeight: 900)
        let frame = DictationHUD.indicatorPosition(size: icon, caret: caret, control: visible, visible: display)
        XCTAssertEqual(frame.midX, caret.midX)
        XCTAssertEqual(frame.maxY, caret.minY - 2)
        XCTAssertTrue(display.contains(frame))
    }

    func testIndicatorSizeIsIndependentOfPhaseAndLocalizedLabel() async {
        _ = NSApplication.shared
        for phase in [DictationHUD.Phase.recording, .processing] {
            for label in ["Идёт запись · Esc", String(repeating: "Распознавание ", count: 40)] {
                let badge = DictationBadge(phase: phase, label: label)
                let size = NSHostingController(rootView: badge).sizeThatFits(in: DictationBadge.maximumSize)
                XCTAssertEqual(size, icon)
            }
        }
    }

    func testMessageWrapsEvenWithShortcutSuffix() async {
        _ = NSApplication.shared
        let limit = DictationBadge.maximumSize
        let error = DictationBadge(phase: .message, label: "Это сочетание клавиш занято другим приложением. Выберите другое сочетание. · Esc")
        let wrapped = NSHostingController(rootView: error).sizeThatFits(in: limit)
        XCTAssertGreaterThan(wrapped.width, 34)
        XCTAssertLessThanOrEqual(wrapped.width, limit.width)
        XCTAssertGreaterThan(wrapped.height, 36)
        XCTAssertLessThanOrEqual(wrapped.height, limit.height)
    }
}
