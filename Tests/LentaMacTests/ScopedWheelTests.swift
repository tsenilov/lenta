import AppKit
import LentaCore
import XCTest
@testable import Lenta

final class ScopedWheelTests: XCTestCase {
    private let target = WheelInputTap.Target(application: .current, pid: 1942, bundleID: "test.lenta.receiver", canPostFrames: false)
    private var otherPID: Int32 { target.pid + 1 }
    private var options: WheelInputTap.Options {
        .init(reverse: true, smooth: true, response: WheelTuning.response, speed: 1, minimumStep: 0,
              frontPID: target.pid, running: [target.pid, otherPID], excluded: [])
    }

    func testExtraWheelFramesRequireBothExistingGrantsAndTheSameRunningApplication() {
        for ax in [false, true] {
            for posting in [false, true] {
                XCTAssertEqual(WheelInputTap.Target.hasFrameAccess(.init(accessibility: ax, eventPosting: posting)),
                               ax && posting)
            }
        }
        XCTAssertFalse(target.canDeliverFrame(to: target.pid))
        let unrelated = WheelInputTap.Target(application: .current, pid: 1942, bundleID: "other.bundle", canPostFrames: true)
        XCTAssertFalse(unrelated.canDeliverFrame(to: otherPID))
        XCTAssertFalse(unrelated.isAuthorized)
    }

    private func event(_ delta: Int32 = 3, at time: UInt64 = 1_000_000_000) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                         wheel1: delta, wheel2: 0, wheel3: 0))
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(target.pid))
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: Double(delta))
        event.timestamp = time
        event.flags = []
        return event
    }

    func testScopedWheelReturnsEachPhysicalStepWithoutPostingAndResetsBetweenBursts() throws {
        let tap = WheelInputTap(options: options, target: target, frames: nil,
                                authorized: { $0 == self.target }, screenChanged: { _ in XCTFail() })
        defer { tap.shutdown() }
        func step(_ delta: Int32, _ milliseconds: UInt64) throws -> Double {
            let original = try event(delta, at: milliseconds * 1_000_000)
            let output = try XCTUnwrap(tap.handle(type: .scrollWheel, event: original)?.takeUnretainedValue())
            XCTAssertTrue(original === output)
            XCTAssertEqual(output.timestamp, milliseconds * 1_000_000)
            XCTAssertEqual(output.getIntegerValueField(.eventTargetUnixProcessID), Int64(target.pid))
            return output.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        }
        XCTAssertEqual(try step(12, 1000), -12)
        let second = try step(80, 1040)
        XCTAssertTrue((-80 ..< -12).contains(Int(second)))
        XCTAssertEqual(try step(-60, 1060), 60)
        XCTAssertEqual(try step(-12, 1360), 12)
    }

    func testScopedWheelPassesThroughRevocationsUnrelatedAppsAndTrackpads() throws {
        var authorized = true
        var settings = options
        let tap = WheelInputTap(options: settings, target: target, frames: nil,
                                authorized: { _ in authorized }, screenChanged: { _ in XCTFail() })
        defer { tap.shutdown() }
        func assertNative(_ configure: (CGEvent) -> Void = { _ in }) throws {
            let original = try event()
            configure(original)
            let before = original.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            let result = try XCTUnwrap(tap.handle(type: .scrollWheel, event: original)?.takeUnretainedValue())
            XCTAssertTrue(result === original)
            XCTAssertEqual(result.getDoubleValueField(.scrollWheelEventPointDeltaAxis1), before)
        }
        try assertNative { $0.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(otherPID)) }
        try assertNative { $0.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1) }
        try assertNative { $0.flags = .maskControl }
        try assertNative { $0.flags = .maskCommand }
        authorized = false
        try assertNative()
        authorized = true
        settings.frontPID = otherPID
        tap.update(settings)
        try assertNative()
        settings.frontPID = target.pid
        settings.excluded = [target.pid]
        tap.update(settings)
        try assertNative()
    }

    func testPreciseZoomPreservesNativeUnitsTimingAndSystemModifiers() throws {
        var settings = options
        var precise = WheelPreset.precise.tuning
        precise.reverse = true
        settings.profiles[target.pid] = precise
        let tap = WheelInputTap(options: settings, target: target, frames: nil,
                                authorized: { _ in true }, screenChanged: { _ in XCTFail() })
        defer { tap.shutdown() }
        let modifiers: [CGEventFlags] = [[], [], .maskShift, .maskAlternate, .maskControl, .maskCommand]
        for (index, flags) in modifiers.enumerated() {
            let time = UInt64(index + 1) * 20_000_000
            let input = try event(2, at: time)
            input.flags = flags
            let fields: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1,
                                          .scrollWheelEventPointDeltaAxis1]
            let before = fields.map { input.getDoubleValueField($0) }
            let direction: Double = flags.isEmpty || flags == .maskShift ? -1 : 1
            let result = try XCTUnwrap(tap.handle(type: .scrollWheel, event: input)?.takeUnretainedValue())
            XCTAssertTrue(input === result)
            XCTAssertEqual(result.timestamp, time)
            XCTAssertEqual(result.flags, flags)
            XCTAssertEqual(result.getIntegerValueField(.scrollWheelEventIsContinuous), 0)
            XCTAssertEqual(fields.map { result.getDoubleValueField($0) }, before.map { $0 * direction })
        }
    }

    func testScopedReversalDoesNotRequireSynthesizedFrames() throws {
        var settings = options
        settings.smooth = false
        let tap = WheelInputTap(options: settings, target: target, frames: nil,
                                authorized: { _ in true }, screenChanged: { _ in XCTFail() })
        defer { tap.shutdown() }
        let input = try event(7)
        let result = try XCTUnwrap(tap.handle(type: .scrollWheel, event: input)?.takeUnretainedValue())
        XCTAssertTrue(result === input)
        XCTAssertEqual(result.getIntegerValueField(.scrollWheelEventIsContinuous), 0)
        XCTAssertEqual(result.getDoubleValueField(.scrollWheelEventPointDeltaAxis1), -7)
    }
}
