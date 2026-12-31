import Darwin
import Foundation
import LentaCore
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

    private func readReply(_ data: Data) throws -> DictationKeyReply {
        let output = Pipe()
        try output.fileHandleForWriting.write(contentsOf: data)
        try output.fileHandleForWriting.close()
        return DictationKeyReply.read(from: output.fileHandleForReading)
    }

    func testConfirmedKeyLeaseKeepsControlOpenUntilStopped() throws {
        let ids: [UInt64] = [1, 0x1_0000_0002]
        let reply = try readReply(XCTUnwrap(DictationKeyReply.encode(ids)))
        XCTAssertEqual(reply, .installed(ids))
        let input = Pipe()
        var ready = 0
        reply.acknowledge(control: input.fileHandleForWriting) { ready += 1 }
        XCTAssertEqual(ready, 1)
        try input.fileHandleForWriting.write(contentsOf: Data([1]))
        try input.fileHandleForWriting.close()
        XCTAssertEqual(try input.fileHandleForReading.readToEnd(), Data([1]))
        XCTAssertNil(reply.recoveryIDs(status: 0, cleanExit: true))
        XCTAssertEqual(reply.recoveryIDs(status: 9, cleanExit: false), ids)
        XCTAssertEqual(reply.recoveryIDs(status: 1, cleanExit: true), ids)
        XCTAssertEqual(reply.unexpectedExit(status: DictationKeyFailure.conflict.rawValue, cleanExit: true), .helper)
    }

    func testMissingAndInvalidRepliesReleaseHelperBeforeWaitingForExit() throws {
        let oversized = "[7]" + String(repeating: " ", count: Int(PIPE_BUF))
        for text in ["", "[]", "[0]", "[7,7]", "[-1]", "[7", "[7][9]", oversized] {
            let reply = try readReply(Data(text.utf8))
            XCTAssertEqual(reply, text.isEmpty ? .absent : .invalid)
            let input = Pipe()
            reply.acknowledge(control: input.fileHandleForWriting) { XCTFail("Unconfirmed lease") }
            // A regression should fail immediately instead of blocking the test on read.
            withExtendedLifetime(input) {
                let fd = input.fileHandleForReading.fileDescriptor
                guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return XCTFail("Cannot set nonblocking input") }
                var byte: UInt8 = 0
                XCTAssertEqual(Darwin.read(fd, &byte, 1), 0)
            }
            let reason = reply.unexpectedExit(status: DictationKeyFailure.conflict.rawValue, cleanExit: true)
            XCTAssertEqual(reason, text.isEmpty ? .conflict : .helper)
            XCTAssertEqual(reply.unexpectedExit(status: 0, cleanExit: true), .helper)
            XCTAssertNil(reply.recoveryIDs(status: DictationKeyFailure.conflict.rawValue, cleanExit: true))
            XCTAssertNil(reply.recoveryIDs(status: 9, cleanExit: false))
        }
    }

    func testHelperCannotSendEmptyDuplicateOrOversizedReceipts() {
        XCTAssertNil(DictationKeyReply.encode([]))
        XCTAssertNil(DictationKeyReply.encode([0]))
        XCTAssertNil(DictationKeyReply.encode([1, 1]))
        XCTAssertNil(DictationKeyReply.encode(Array(1...UInt64(PIPE_BUF))))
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

    @MainActor func testMixedUzbekVariantUsesLocalizedScriptAndLanguageNames() {
        let label = DictationSettings.name("uz-Latin-Russian")
        XCTAssertTrue(label.hasPrefix(DictationSettings.name("uz-Latn") + " + "))
        XCTAssertTrue(label.hasSuffix(L10n.locale.localizedString(forLanguageCode: "ru") ?? "ru"))
        XCTAssertNotEqual(label, DictationSettings.name("uz-Cyrl"))
        XCTAssertFalse(label.contains("Latin-Russian"))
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
