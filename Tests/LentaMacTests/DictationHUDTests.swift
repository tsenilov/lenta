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

    func testCompactBadgeReservesSpaceForTextBeforeChoosingItsSide() async {
        let control = CGRect(x: -1140, y: 121, width: 380, height: 44)
        let caret = CGRect(x: -1101, y: 130, width: 0, height: 18)
        let anchor = DictationHUD.anchor(caret: caret, control: control)
        XCTAssertEqual(anchor?.midX, caret.midX)
        let preview = DictationBadge.previewSize
        let compact = DictationHUD.position(size: size, caret: anchor, pointer: .zero,
                                            visible: visible, reservedHeight: preview.height)
        let expanded = DictationHUD.position(size: preview, caret: anchor, pointer: .zero, visible: visible)
        XCTAssertEqual(compact.minY, control.maxY + 6)
        XCTAssertEqual(expanded.minY, compact.minY)
        XCTAssertTrue(visible.insetBy(dx: 8, dy: 8).contains(expanded))
    }

    func testCaretOnLowerDisplayIgnoresUnrelatedControl() async {
        let display = CGRect(x: 0, y: -1080, width: 1920, height: 1055)
        let caret = DictationHUD.convert(CGRect(x: 600, y: 1060, width: 0, height: 20), primaryHeight: 900)
        let anchor = DictationHUD.anchor(caret: caret, control: visible)
        XCTAssertEqual(anchor, caret)
        let frame = DictationHUD.position(size: DictationBadge.previewSize, caret: anchor,
                                          pointer: CGPoint(x: -75, y: 200), visible: display)
        XCTAssertEqual(frame.midX, caret.midX)
        XCTAssertEqual(frame.maxY, caret.minY - 6)
        XCTAssertTrue(display.contains(frame))
    }

    func testPreviewShowsLastTwoLinesAndKeepsCompletedLineStill() async {
        let width = DictationBadge.previewSize.width
        let message = "В понедельник встретимся после обеда и обсудим обновление"
        let lines = DictationBadge.lastLines(message, width: width)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines.joined(separator: " "), message)
        XCTAssertEqual(DictationBadge.lastLines(message + " Ленты", width: width).first, lines.first)
        let long = DictationBadge.lastLines(String(repeating: message + " ", count: 60) + "конец 👩🏽‍💻", width: width)
        XCTAssertEqual(long.count, 2)
        XCTAssertTrue(long.last?.hasSuffix("конец 👩🏽‍💻") == true)
        XCTAssertEqual(DictationBadge.lastLines("  \n\t ", width: width), [])
    }

    func testPreviewHandlesUnspacedScriptsAndLongWords() async {
        for word in ["很好", "ОченьДлинноеСлово", "🚀"] {
            let text = String(repeating: word, count: 120)
            let lines = DictationBadge.lastLines(text, width: 210)
            XCTAssertEqual(lines.count, 2)
            XCTAssertTrue(text.hasSuffix(lines.joined()))
        }
    }

    func testCompactStatusAndWrappedErrorFitWithoutClipping() async {
        _ = NSApplication.shared
        let limit = DictationBadge.previewSize
        let status = DictationBadge(recording: true, label: "Идёт запись · Esc")
        let compact = NSHostingController(rootView: status).sizeThatFits(in: limit)
        XCTAssertGreaterThan(compact.width, 0)
        XCTAssertGreaterThan(compact.height, 0)
        XCTAssertLessThan(compact.width, limit.width)
        let error = DictationBadge(recording: false, label: "Это сочетание клавиш занято другим приложением. Выберите другое сочетание.")
        let wrapped = NSHostingController(rootView: error).sizeThatFits(in: limit)
        XCTAssertLessThanOrEqual(wrapped.width, limit.width)
        XCTAssertGreaterThan(wrapped.height, compact.height)
        XCTAssertLessThanOrEqual(wrapped.height, limit.height)
    }
}
