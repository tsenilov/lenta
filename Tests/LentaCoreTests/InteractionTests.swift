import XCTest
@testable import LentaCore

final class InteractionTests: XCTestCase {
    func testPhysicalNumberSlotsAndModifiers() {
        let codes: [UInt16] = [18,19,20,21,23,22,26,28,25]
        for (index, code) in codes.enumerated() {
            XCTAssertEqual(ClipShortcut.slot(keyCode: code, command: true, option: false, control: false, repeated: false), index)
        }
        XCTAssertNil(ClipShortcut.slot(keyCode: 29, command: true, option: false, control: false, repeated: false))
        XCTAssertNil(ClipShortcut.slot(keyCode: 19, command: false, option: false, control: false, repeated: false))
        XCTAssertNil(ClipShortcut.slot(keyCode: 19, command: true, option: true, control: false, repeated: false))
        XCTAssertNil(ClipShortcut.slot(keyCode: 19, command: true, option: false, control: true, repeated: false))
        XCTAssertNil(ClipShortcut.slot(keyCode: 19, command: true, option: false, control: false, repeated: true))
    }
    @MainActor func testPasteWaitsForFocusAndKeysThenPostsExactlyOnce() async {
        var step = 0, posts = 0, activations = 0
        let delivery = PasteDelivery(trusted: { true }, frontmost: { step < 5 ? 9 : 42 },
            keysHeld: { step < 8 }, activate: { XCTAssertEqual($0, 42); activations += 1 },
            post: { XCTAssertEqual($0, 42); XCTAssertGreaterThanOrEqual(step, 10); posts += 1; return true },
            pause: { step += 1 })
        let result = await delivery.deliver(to: 42)
        XCTAssertEqual(result, .sent); XCTAssertEqual(posts, 1); XCTAssertEqual(activations, 1)
    }
    @MainActor func testPasteNeverPostsWhenFocusDoesNotReturn() async {
        var posts = 0
        let d = PasteDelivery(trusted: { true }, frontmost: { 7 }, keysHeld: { false }, activate: { _ in },
            post: { _ in posts += 1; return true }, pause: {})
        let result = await d.deliver(to: 42, attempts: 8)
        XCTAssertEqual(result, .timedOut); XCTAssertEqual(posts, 0)
    }
    @MainActor func testPasteRestartsObservationAfterFinalFocusCheckFails() async {
        await assertPasteRestartsObservation(finalFocus: 7, finalKeysHeld: false)
    }

    @MainActor func testPasteRestartsObservationAfterFinalKeyCheckFails() async {
        await assertPasteRestartsObservation(finalFocus: Int32.max, finalKeysHeld: true)
    }

    @MainActor private func assertPasteRestartsObservation(finalFocus: Int32, finalKeysHeld: Bool) async {
        let target = Int32.max
        for attempts in [5, 6] {
            var attempt = 0
            var focusChecks = 0
            var postAttempts: [Int] = []
            let delivery = PasteDelivery(
                trusted: { true },
                frontmost: {
                    focusChecks += 1
                    return attempt == 3 && focusChecks == 2 ? finalFocus : target
                },
                keysHeld: { attempt == 3 && focusChecks == 2 && finalKeysHeld },
                activate: { _ in XCTFail("Unexpected activation") },
                post: {
                    XCTAssertEqual($0, target)
                    postAttempts.append(attempt)
                    return true
                },
                pause: {
                    attempt += 1
                    focusChecks = 0
                })

            let result = await delivery.deliver(to: target, attempts: attempts)
            if attempts == 5 {
                XCTAssertEqual(result, .timedOut)
                XCTAssertEqual(postAttempts, [])
            } else {
                XCTAssertEqual(result, .sent)
                XCTAssertEqual(postAttempts, [6])
            }
        }
    }

    @MainActor func testPasteNeverPostsWithHeldShortcut() async {
        var posts = 0
        let d = PasteDelivery(trusted: { true }, frontmost: { 42 }, keysHeld: { true }, activate: { _ in },
            post: { _ in posts += 1; return true }, pause: {})
        let result = await d.deliver(to: 42, attempts: 8)
        XCTAssertEqual(result, .timedOut); XCTAssertEqual(posts, 0)
    }
    @MainActor func testPasteRequiresPermissionAndTarget() async {
        var posts = 0
        let d = PasteDelivery(trusted: { false }, frontmost: { 42 }, keysHeld: { false }, activate: { _ in XCTFail() },
            post: { _ in posts += 1; return true }, pause: {})
        let denied = await d.deliver(to: 42); let missing = await d.deliver(to: nil)
        XCTAssertEqual(denied, .permissionRequired); XCTAssertEqual(missing, .noTarget); XCTAssertEqual(posts, 0)
    }
    @MainActor func testSequenceKeepsEntryWhenLentaIsItsOwnTarget() async throws {
        var sequence = HistoryPasteSequence()
        sequence.prepare(historyNewestFirst: [UUID()], available: { _ in true })
        let entry = try XCTUnwrap(sequence.next)
        let delivery = PasteDelivery(
            trusted: { XCTFail("No permission query is needed without an external receiver"); return false },
            frontmost: { nil }, keysHeld: { false },
            activate: { _ in XCTFail("Unexpected activation") },
            post: { _ in XCTFail("Unexpected paste"); return true }, pause: {})
        let result = await delivery.deliver(to: ProcessInfo.processInfo.processIdentifier)
        if result == .sent { sequence.finish(entryID: entry.id) }
        XCTAssertEqual(result, .noTarget)
        XCTAssertEqual(sequence.next?.id, entry.id)
    }

    @MainActor func testCancelledPasteNeverPosts() async {
        let d = PasteDelivery(trusted: { true }, frontmost: { 42 }, keysHeld: { false }, activate: { _ in },
            post: { _ in XCTFail(); return true }, pause: { throw CancellationError() })
        let result = await d.deliver(to: 42)
        XCTAssertEqual(result, .cancelled)
    }
    @MainActor func testPermissionRevokedWhileWaiting() async {
        var step = 0
        let d = PasteDelivery(trusted: { step < 2 }, frontmost: { 42 }, keysHeld: { false }, activate: { _ in },
            post: { _ in XCTFail(); return true }, pause: { step += 1 })
        let result = await d.deliver(to: 42)
        XCTAssertEqual(result, .permissionRequired)
    }
    func testMousePolicyPassesTrackpadAndGeneratedEventsUnchanged() {
        func handles(_ continuous: Bool = false, phase: Int64 = 0, momentum: Int64 = 0, synthetic: Bool = false, excluded: Bool = false, zoom: Bool = false, enabled: Bool = true) -> Bool {
            ScrollPolicy.handles(enabled: enabled, continuous: continuous, phase: phase, momentum: momentum,
                                 synthetic: synthetic, excluded: excluded, zoomModifier: zoom)
        }
        XCTAssertFalse(ScrollPolicy.handles(enabled: true, continuous: false, phase: 0, momentum: 0, synthetic: false, excluded: false, zoomModifier: false, scrollCount: 1))
        XCTAssertTrue(handles()); XCTAssertFalse(handles(true)); XCTAssertFalse(handles(phase: 1))
        XCTAssertFalse(handles(momentum: 2)); XCTAssertFalse(handles(synthetic: true)); XCTAssertFalse(handles(excluded: true))
        XCTAssertFalse(handles(zoom: true)); XCTAssertFalse(handles(enabled: false))
    }
    func testWheelReferenceStoppingThresholdFinishesWithoutReversing() {
        var m = ScrollMotion(); m.add(ScrollVector(x: -40, y: 120)); var sum = ScrollVector()
        for _ in 0..<300 {
            let d = m.advance(seconds: 1.0/120, response: 0.08)
            sum.x += d.x; sum.y += d.y
        }
        let fraction = 1 - exp(-1 / (60 * 0.08))
        let finalFrame = Int(ceil(log(1 / (120 * fraction)) / log(1 - fraction)))
        let expected = (0...finalFrame).reduce(0.0) { total, frame in
            total + 120 * fraction * 0.23 * (pow(1 - fraction, Double(frame)) - pow(0.77, Double(frame))) / (1 - fraction - 0.77)
        }
        XCTAssertEqual(sum.y, expected, accuracy: 0.0001)
        XCTAssertEqual(sum.x, -expected / 3, accuracy: 0.0001)
        XCTAssertTrue(m.pending.isEmpty)
    }
    func testSingleAxisImpulsePreservesMotionOnTheOtherAxis() {
        var motion = ScrollMotion()
        motion.add(ScrollVector(y: 120))
        _ = motion.advance(seconds: 0.02, response: 0.08)
        let pendingY = motion.pending.y
        XCTAssertGreaterThan(pendingY, 0)

        var horizontal = motion
        horizontal.add(ScrollVector(x: 40))
        XCTAssertEqual(horizontal.pending.x, 40)
        XCTAssertEqual(horizontal.pending.y, pendingY, accuracy: 1e-9)

        var stop = motion
        stop.add(ScrollVector())
        XCTAssertTrue(stop.pending.isEmpty)

        var reverse = motion
        reverse.add(ScrollVector(y: -30))
        XCTAssertEqual(reverse.pending.y, -30)
    }
    func testSingleAxisImpulsePreservesHorizontalMotion() {
        var motion = ScrollMotion()
        motion.add(ScrollVector(x: -120))
        _ = motion.advance(seconds: 0.02, response: 0.08)
        let pendingX = motion.pending.x
        XCTAssertLessThan(pendingX, 0)
        motion.add(ScrollVector(y: 40))
        XCTAssertEqual(motion.pending.x, pendingX, accuracy: 1e-9)
        XCTAssertEqual(motion.pending.y, 40)
    }
    func testSmoothDirectionChangeStopsOldTailAndResetClearsMotion() {
        var m = ScrollMotion(); m.add(ScrollVector(y: 120)); _ = m.advance(seconds: 0.02, response: 0.08)
        m.add(ScrollVector(y: -30)); XCTAssertEqual(m.pending.y, -30)
        XCTAssertEqual(m.advance(seconds: 0.01, response: 0.08).y, 0)
        XCTAssertLessThan(m.advance(seconds: 0.01, response: 0.08).y, 0)
        m.reset(); XCTAssertTrue(m.pending.isEmpty)
    }
    func testSmoothingRejectsInvalidInput() {
        var m = ScrollMotion(); m.add(ScrollVector(y: .nan)); XCTAssertTrue(m.pending.isEmpty)
        m.add(ScrollVector(y: 20)); XCTAssertTrue(m.advance(seconds: -1, response: 0.08).isEmpty)
        XCTAssertEqual(m.pending.y, 20)
    }
}
