import XCTest
@testable import Lenta

final class DictationKeyTests: XCTestCase {
    typealias Map = DictationKeyRules
    func testKeepsUnrelatedMappingsEvenIfAddedWhileRecording() throws {
        let old = [Map.source: UInt64(1), Map.target: 2]
        let later = [Map.source: UInt64(3), Map.target: 4]
        let installed = try XCTUnwrap(Map.adding(to: [old]))
        XCTAssertEqual(installed, [old, Map.route])
        XCTAssertEqual(Map.removing(from: installed + [later]), [old, later])
        XCTAssertNil(Map.removing(from: [old]))
        XCTAssertNil(Map.removing(from: [Map.route, Map.route]))
    }

    func testConflictsAndUnknownRulesAreNeverReplaced() {
        for usage in [Map.voice, Map.f5] {
            XCTAssertNil(Map.adding(to: [[Map.source: usage, Map.target: 1]]))
            XCTAssertNil(Map.adding(to: [[Map.source: 1, Map.target: usage]]))
        }
        XCTAssertNil(Map.adding(to: [["unknown": 42]]))
        XCTAssertEqual(Map.adding(to: []), [[Map.source: 0xC000000CF, Map.target: 0x70000003E]])
        XCTAssertEqual(Map.removing(from: [Map.route]), [])
    }
}
