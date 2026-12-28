import AppKit
import XCTest
@testable import Lenta

final class DictationDestinationTests: XCTestCase {
    func testWebAndNativeControls() {
        for (role, subrole) in [(kAXTextFieldRole, "AXTextEntry"), (kAXTextAreaRole, "AXContentEditable")] {
            XCTAssertTrue(DictationDestination.permitsInsertion(role: role, subrole: subrole, result: .success, secureInput: false))
            XCTAssertFalse(DictationDestination.permitsInsertion(role: role, subrole: subrole, result: .success, secureInput: true))
        }
        XCTAssertTrue(DictationDestination.permitsInsertion(role: kAXTextFieldRole, subrole: nil,
            result: .attributeUnsupported, secureInput: false, exposesSelection: true))
        for subrole in [kAXSecureTextFieldSubrole, "AXPassword", "AXUnknown"] {
            XCTAssertFalse(DictationDestination.permitsInsertion(role: kAXTextFieldRole, subrole: subrole,
                result: .success, secureInput: false, exposesSelection: true))
        }
    }

    func testSelectionUsesUTF16AndRejectsBrokenRanges() {
        let value = "😀ёж"
        func replace(_ start: Int, _ length: Int) -> String? {
            DictationDestination.replacing(CFRange(location: start, length: length), in: value, with: "Я")
        }
        XCTAssertEqual(replace(2, 1), "😀Яж")
        XCTAssertEqual(replace(4, 0), "😀ёжЯ")
        XCTAssertEqual(replace(0, 4), "Я")
        XCTAssertNil(replace(1, 0))
        XCTAssertNil(replace(-1, 1))
        XCTAssertNil(replace(2, Int.max))
        XCTAssertNil(replace(Int.max, 0))
    }
}
