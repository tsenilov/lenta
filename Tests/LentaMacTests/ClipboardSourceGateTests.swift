import AppKit
import XCTest
@testable import Lenta

final class ClipboardSourceGateTests: XCTestCase {
    private let excluded = "test.invalid.private"
    private let allowed = "test.invalid.editor"
    private var gate = ClipboardSourceGate()
    private var lastChange = 0

    @MainActor func testIdleSamplingRefreshesAtDeadlineAndAfterActivation() throws {
        guard let app = NSWorkspace.shared.frontmostApplication, app.isActive, let id = app.bundleIdentifier else {
            throw XCTSkip("Needs an active foreground application")
        }
        let start = ContinuousClock.now
        var reads = 0
        func read() -> NSRunningApplication? { reads += 1; return app }
        gate.sampleIdle(now: start, foreground: read)
        gate.sampleIdle(now: start.advanced(by: .seconds(3)), foreground: read)
        XCTAssertEqual(reads, 1)
        gate.sampleIdle(now: start.advanced(by: .seconds(4)), foreground: read)
        XCTAssertEqual(reads, 2)
        gate.applicationActivated()
        XCTAssertFalse(poll(1, id))
        gate.sampleIdle(now: start.advanced(by: .seconds(5)), foreground: read)
        XCTAssertEqual(reads, 3)
        XCTAssertFalse(poll(2, excluded))
        gate.sampleIdle(now: start.advanced(by: .milliseconds(5100)), foreground: read)
        XCTAssertEqual(reads, 4)
        XCTAssertTrue(poll(3, id))
    }

    func testMissingForegroundNeverEstablishesAnIdleBaseline() {
        var reads = 0
        for _ in 0..<4 { gate.sampleIdle { reads += 1; return nil } }
        XCTAssertEqual(reads, 4)
        XCTAssertFalse(poll(1, allowed))
        XCTAssertFalse(poll(1, allowed))
    }

    private func poll(_ count: Int, _ foreground: String?, exclusions: String? = nil) -> Bool {
        gate.shouldCapture(changeCount: count, lastChange: &lastChange,
                           foreground: foreground, excludedApps: exclusions ?? excluded)
    }

    func testExcludedCopyThenSwitchBeforePollConsumesChange() {
        XCTAssertFalse(poll(0, excluded))
        XCTAssertFalse(poll(1, allowed))
        XCTAssertEqual(lastChange, 1)
        XCTAssertFalse(poll(1, allowed))
        XCTAssertTrue(poll(2, allowed))
    }

    func testReverseSwitchAndStableExcludedSourceAreRejected() {
        XCTAssertFalse(poll(0, allowed))
        XCTAssertFalse(poll(1, excluded))
        XCTAssertFalse(poll(2, excluded, exclusions: "\n  \(excluded)  \n"))
        XCTAssertFalse(poll(2, allowed))
        XCTAssertTrue(poll(3, allowed))
    }

    func testManualRuleIgnoresCaseAndRefreshesWithoutReplayingSkippedCopy() {
        let app = "test.invalid.Private"
        XCTAssertFalse(poll(0, app, exclusions: ""))
        XCTAssertFalse(poll(1, app, exclusions: "other.app\n TEST.invalid.PRIVATE "))
        XCTAssertEqual(lastChange, 1)
        XCTAssertFalse(poll(1, app, exclusions: ""))
        XCTAssertTrue(poll(2, app, exclusions: ""))
        XCTAssertTrue(poll(3, app, exclusions: "test.invalid.private.beta"))
        XCTAssertFalse(poll(4, app))
    }

    func testActivationRoundTripInvalidatesIdenticalSamples() {
        XCTAssertFalse(poll(0, allowed))
        gate.applicationActivated()
        gate.applicationActivated()
        XCTAssertFalse(poll(1, allowed))
        XCTAssertFalse(poll(1, allowed))
        XCTAssertTrue(poll(2, allowed))
    }

    func testIdlePollEstablishesNewAllowedBaseline() {
        XCTAssertFalse(poll(0, excluded))
        gate.applicationActivated()
        XCTAssertFalse(poll(0, allowed))
        XCTAssertTrue(poll(1, allowed))
        XCTAssertFalse(poll(1, allowed))
        XCTAssertTrue(poll(2, allowed))
    }

    func testUnknownOrAmbiguousSourceFailsClosedWithExclusions() {
        XCTAssertFalse(poll(1, allowed))
        XCTAssertFalse(poll(2, nil))
        XCTAssertFalse(poll(3, nil))
        XCTAssertFalse(poll(4, ""))
        XCTAssertFalse(poll(5, ""))
        XCTAssertFalse(poll(6, allowed))
        XCTAssertFalse(poll(7, "test.invalid.other"))
        XCTAssertTrue(poll(8, "test.invalid.other"))
    }

    func testEmptyExclusionsDoNotRequireStableOrKnownForeground() {
        XCTAssertTrue(poll(1, nil, exclusions: ""))
        XCTAssertTrue(poll(2, excluded, exclusions: " \n\t"))
        gate.applicationActivated()
        XCTAssertTrue(poll(3, allowed, exclusions: ""))
        XCTAssertFalse(poll(3, nil, exclusions: ""))
    }
}
