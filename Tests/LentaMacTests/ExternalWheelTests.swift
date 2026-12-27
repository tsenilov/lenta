import AppKit
import LentaCore
import XCTest
@testable import Lenta

final class ExternalWheelTests: XCTestCase {
    private let profile = WheelInputTap.Profile(reverse: true, smooth: true, response: 0.1,
                                               speed: 1, minimumStep: 0, acceleratesSeries: true)

    private func wheel(pid: Int32) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                          wheel1: 2, wheel2: 0, wheel3: 0))
        event.flags = []
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        return event
    }

    func testOpenSaveHelperClosingOrSwitchingToPreciseCancelsItsTail() throws {
        // Model a separate recipient, without opening a panel or posting any input.
        let host = ProcessInfo.processInfo.processIdentifier + 1
        let helper = host + 1
        var options = WheelInputTap.Options(reverse: false, smooth: false, response: 0.1, speed: 1,
            minimumStep: 0, frontPID: host, running: [host, helper], excluded: [],
            profiles: [helper: WheelPreset.smooth.tuning])
        let pump = WheelFramePump(post: { _, _ in true })
        let tap = WheelInputTap(options: options, frames: pump, screenChanged: { _ in XCTFail() })
        defer { tap.shutdown(); pump.shutdown() }
        func startTail() throws {
            let input = try wheel(pid: helper)
            XCTAssertNil(tap.handle(type: .scrollWheel, event: input))
            XCTAssertTrue(pump.active)
            tap.update(options)
            XCTAssertTrue(pump.active)
        }
        try startTail()
        options.running.remove(helper)
        tap.update(options)
        XCTAssertFalse(pump.active)
        let stale = try wheel(pid: helper)
        XCTAssertTrue(tap.handle(type: .scrollWheel, event: stale)?.takeUnretainedValue() === stale)
        options.running.insert(helper)
        tap.update(options)
        try startTail()
        options.profiles[helper] = WheelPreset.precise.tuning
        tap.update(options)
        XCTAssertFalse(pump.active)
        let zoom = try wheel(pid: helper)
        XCTAssertTrue(tap.handle(type: .scrollWheel, event: zoom)?.takeUnretainedValue() === zoom)
        XCTAssertFalse(pump.active)
        XCTAssertEqual(zoom.getIntegerValueField(.scrollWheelEventDeltaAxis1), 2)
    }

    func testSessionRequiresExplicitExternalRecipientAndUsesItsProfile() throws {
        let own = ProcessInfo.processInfo.processIdentifier
        let front = own + 1, background = own + 2, excluded = own + 3
        var reversed = profile
        reversed.smooth = false
        let options = WheelInputTap.Options(reverse: false, smooth: false, response: 0.1, speed: 1, minimumStep: 0,
            frontPID: front, running: [own, front, background, excluded], excluded: [excluded],
            profiles: [own: reversed, background: reversed, excluded: reversed])
        let tap = WheelInputTap(options: options, frames: nil, screenChanged: { _ in XCTFail() })
        defer { tap.shutdown() }
        for pid in [0, own, front, background, excluded, own + 4] {
            let input = try wheel(pid: pid)
            let result = try XCTUnwrap(tap.handle(type: .scrollWheel, event: input)?.takeUnretainedValue())
            XCTAssertTrue(result === input)
            XCTAssertEqual(result.getIntegerValueField(.scrollWheelEventDeltaAxis1), pid == background ? -2 : 2)
        }
    }

    func testSessionRejectsMismatchedProcessAndRevokedAccess() {
        var granted = true
        var current = true
        let session = WheelInputTap.Session(granted: { granted }, isCurrent: { _, _ in current })
        let app = NSRunningApplication.current
        let pid = app.processIdentifier
        XCTAssertFalse(session.accept(nil, pid: pid, frames: nil))
        XCTAssertFalse(session.accept(app, pid: pid + 1, frames: nil))
        XCTAssertTrue(session.accept(app, pid: pid, frames: nil))
        XCTAssertTrue(session.canPost(to: pid))
        XCTAssertFalse(session.canPost(to: pid + 1))
        current = false
        XCTAssertFalse(session.canPost(to: pid))
        current = true
        granted = false
        XCTAssertFalse(session.accept(app, pid: pid, frames: nil))
        XCTAssertFalse(session.canPost(to: pid))
    }

    func testNativeWheelProfileSkipsPermissionCheckAndPassesThroughTheEvent() throws {
        let pid = ProcessInfo.processInfo.processIdentifier + 1
        var permissionChecks = 0
        let session = WheelInputTap.Session(granted: { permissionChecks += 1; return false })
        var settings = WheelInputTap.Options(reverse: false, smooth: false, response: 0.1, speed: 1,
            minimumStep: 0, frontPID: pid, running: [pid], excluded: [])
        let tap = WheelInputTap(options: settings, frames: nil, session: session, screenChanged: { _ in XCTFail() })
        defer { tap.shutdown() }
        let event = try wheel(pid: pid)
        XCTAssertTrue(tap.handle(type: .scrollWheel, event: event)?.takeUnretainedValue() === event)
        XCTAssertEqual(permissionChecks, 0)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), 2)

        settings.reverse = true
        tap.update(settings)
        XCTAssertTrue(tap.handle(type: .scrollWheel, event: event)?.takeUnretainedValue() === event)
        XCTAssertEqual(permissionChecks, 1)
        XCTAssertEqual(event.getIntegerValueField(.scrollWheelEventDeltaAxis1), 2)
    }

    func testCancellationMaskIncludesClicksAndFlags() {
        for type in [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .flagsChanged] {
            XCTAssertNotEqual(WheelInputTap.eventMask & (CGEventMask(1) << type.rawValue), 0)
        }
    }

    func testAccelerationRequiresSameAxisWindowProcessProfileAndModifiers() throws {
        var series = WheelInputTap.Series()
        var settings = profile
        var time: CGEventTimestamp = 1_000_000_000
        var flags: CGEventFlags = []
        var window: Int64 = 8
        func step(_ y: Double = 10, x: Double = 0, pid: Int32 = 91, delay: UInt64 = 80_000_000) -> Double {
            time += delay
            let context = MouseScrollController.WheelContext(window: window, flags: flags, location: .zero)
            let result = series.apply(.init(x: x, y: y), context: context, time: time, recipient: pid, profile: settings)
            return y == 0 ? result.x : result.y
        }
        XCTAssertEqual((0..<5).map { _ in step() }, [10, 12, 14, 16, 16])
        XCTAssertEqual(step(delay: 80_000_001), 10)
        XCTAssertEqual(step(-10), -10)
        XCTAssertEqual(step(0, x: -10), -10)
        XCTAssertEqual(step(10, x: 10), 10)
        XCTAssertEqual(step(), 10)
        XCTAssertEqual(step(pid: 92), 10)
        XCTAssertEqual(step(), 10)
        settings.speed = 2
        XCTAssertEqual(step(), 10)
        flags = .maskShift
        XCTAssertEqual(step(), 10)
        window = 9
        XCTAssertEqual(step(), 10)
        XCTAssertEqual(step(), 12)
        settings.acceleratesSeries = false
        XCTAssertEqual(step(), 10)
        XCTAssertEqual(step(), 10)
    }
}
