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

    func testHelperReportsOnlyKnownStartupFailures() {
        for failure in [DictationKeyFailure.unavailable, .conflict, .rejected] {
            XCTAssertEqual(DictationKeyFailure.reported(exitStatus: failure.rawValue,
                                                        cleanExit: true, hadReceipt: false), failure)
            XCTAssertEqual(DictationKeyFailure.reported(exitStatus: failure.rawValue,
                                                        cleanExit: false, hadReceipt: false), .helper)
            XCTAssertEqual(DictationKeyFailure.reported(exitStatus: failure.rawValue,
                                                        cleanExit: true, hadReceipt: true), .helper)
        }
        XCTAssertEqual(DictationKeyFailure.reported(exitStatus: 0, cleanExit: true, hadReceipt: false), .helper)
    }

    func testTransientKeyFailuresRetryTwiceAndNeverOverrideConflicts() {
        for failure in [DictationKeyFailure.unavailable, .helper] {
            XCTAssertEqual(failure.retryDelay(attempt: 0), .seconds(1))
            XCTAssertEqual(failure.retryDelay(attempt: 1), .seconds(4))
            XCTAssertNil(failure.retryDelay(attempt: 2))
        }
        for failure in [DictationKeyFailure.shortcut, .conflict, .rejected] {
            XCTAssertNil(failure.retryDelay(attempt: 0))
        }
    }

    @MainActor func testShortcutDoesNotAdvertiseAnUnavailableMicrophoneKey() async {
        for key in ["F5", "⌃⌥D"] {
            XCTAssertEqual(DictationSettings.keyLabel(key, available: false), key)
            let both = DictationSettings.keyLabel(key, available: true)
            XCTAssertTrue(both.contains(key))
            XCTAssertNotEqual(both, key)
        }
    }
}
