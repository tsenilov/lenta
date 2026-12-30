import XCTest
import AppKit
import LentaCore
@testable import Lenta

private final class WheelFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [(Double, CGEvent)] = []
    private var start = ProcessInfo.processInfo.systemUptime
    func begin() { lock.lock(); events = []; start = ProcessInfo.processInfo.systemUptime; lock.unlock() }
    func append(_ event: CGEvent) {
        lock.lock(); events.append(((ProcessInfo.processInfo.systemUptime - start) * 1000, event)); lock.unlock()
    }
    func snapshot() -> [(Double, CGEvent)] { lock.lock(); defer { lock.unlock() }; return events }
}

final class WheelFramePumpTests: XCTestCase {
    // Keep retired handlers callable to model a callback already dispatched
    // when cancel returns. All ticks in this fixture are driven synchronously.
    private final class ManualWatchdog {
        var now = 0.0
        var ticks: [@Sendable () -> Void] = []
        var cancelled: [Int] = []

        func schedule(_ tick: @escaping @Sendable () -> Void) -> () -> Void {
            let index = ticks.count
            ticks.append(tick)
            return { self.cancelled.append(index) }
        }
    }

    func testCancelledWatchdogCannotAdvanceANewBurstOrWakeAtRest() throws {
        let timer = ManualWatchdog()
        var recipients: [Int32] = []
        let pump = WheelFramePump(post: { _, pid in recipients.append(pid); return true },
                                  clock: { timer.now }, scheduleWatchdog: timer.schedule)
        defer { pump.shutdown() }
        let seed = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        func submit(_ pid: Int32) -> Bool {
            pump.submit(ScrollVector(y: 90.72), template: seed, recipient: pid, response: WheelTuning.response)
        }
        XCTAssertTrue(timer.ticks.isEmpty)
        XCTAssertTrue(submit(1111))
        let stale = try XCTUnwrap(timer.ticks.first)
        pump.cancel()
        XCTAssertEqual(timer.cancelled, [0])
        XCTAssertTrue(submit(2222))
        XCTAssertTrue(submit(2222))
        XCTAssertEqual(timer.ticks.count, 2, "Additional input reuses the active timer")
        let current = try XCTUnwrap(timer.ticks.last)
        timer.now = 0.019
        stale()
        XCTAssertTrue(recipients.isEmpty)
        current()
        XCTAssertEqual(recipients, [2222])

        for _ in 0..<90 where pump.active {
            timer.now += 1.0 / 60
            current()
        }
        XCTAssertFalse(pump.active)
        XCTAssertEqual(timer.cancelled, [0, 1], "Natural completion must retire the source")
        let delivered = recipients
        timer.now += 0.019
        current()
        XCTAssertEqual(recipients, delivered)
        XCTAssertTrue(submit(3333))
        let closing = try XCTUnwrap(timer.ticks.last)
        pump.shutdown()
        timer.now += 0.019
        closing()
        XCTAssertEqual(recipients, delivered)
        XCTAssertEqual(timer.cancelled, [0, 1, 2])
    }

    @MainActor func testZeroDisplayDeltaDoesNotPostponeFirstMovement() throws {
        let timer = ManualWatchdog()
        var deltas: [Int64] = []
        let pump = WheelFramePump(post: { event, _ in
            deltas.append(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
            return true
        }, clock: { timer.now }, scheduleWatchdog: timer.schedule)
        defer { pump.shutdown() }
        let screen = try XCTUnwrap(NSScreen.main)
        // The real link has an inert target. Only our explicit callback below
        // reaches the pump, regardless of the screen's phase or refresh rate.
        let link = screen.displayLink(target: FrameTarget(), selector: #selector(FrameTarget.tick(_:)))
        pump.install(link)
        let seed = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        XCTAssertTrue(pump.submit(ScrollVector(y: 90.72), template: seed, recipient: 1234, response: WheelTuning.response))
        let tick = try XCTUnwrap(timer.ticks.first)
        timer.now = 0.005
        pump.displayFrame(link)
        XCTAssertTrue(deltas.isEmpty)
        timer.now = 0.019
        tick()
        XCTAssertEqual(deltas.count, 1)
        timer.now += 1.0 / 60
        tick()
        XCTAssertEqual(deltas.count, 2)
        XCTAssertTrue(deltas.allSatisfy { $0 > 0 })
    }

    func testMissingFirstDisplayFrameKeepsTheExistingLatencyBudget() {
        let interval = 1.0 / 60
        for phase in 0..<17 {
            var motion = ScrollMotion()
            motion.add(ScrollVector(y: 90.72))
            _ = motion.advance(seconds: interval, response: WheelTuning.response)
            var lastFrame = 0.0
            var fallback = false
            var fraction = 0.0
            var emitted: [Double] = []
            for tick in 0..<5 {
                let now = Double(phase) / 1000 + Double(tick) * interval
                guard now < 0.060 else { break }
                let elapsed = now - lastFrame
                fallback = fallback || WheelFramePump.needsFallback(elapsed: elapsed, awaitingFirstFrame: lastFrame == 0)
                guard fallback else { continue }
                fraction += motion.advance(seconds: elapsed, response: WheelTuning.response).y
                lastFrame = now
                let delta = Int(fraction)
                fraction -= Double(delta)
                if delta != 0 { emitted.append(now) }
            }
            XCTAssertGreaterThanOrEqual(emitted.count, 2, "Watchdog phase \(phase) ms")
            XCTAssertLessThan(emitted.first ?? .infinity, 0.045, "Watchdog phase \(phase) ms")
        }
        XCTAssertFalse(WheelFramePump.needsFallback(elapsed: interval, awaitingFirstFrame: true))
        XCTAssertTrue(WheelFramePump.needsFallback(elapsed: 0.019, awaitingFirstFrame: true))
        XCTAssertFalse(WheelFramePump.needsFallback(elapsed: 0.05, awaitingFirstFrame: false))
        XCTAssertTrue(WheelFramePump.needsFallback(elapsed: 0.051, awaitingFirstFrame: false))
    }

    @MainActor func testFramesContinueDuringMainThreadWorkAndCancelCannotPostOldTail() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let frames = WheelFrames()
        let pump = WheelFramePump(post: { event, _ in frames.append(event); return true })
        defer { pump.shutdown() }
        pump.install(screen.displayLink(target: pump, selector: #selector(WheelFramePump.displayFrame(_:))))
        try await Task.sleep(nanoseconds: 50_000_000)
        let template = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        var first: [Double] = []
        for attempt in 1...8 {
            frames.begin()
            XCTAssertTrue(pump.submit(ScrollVector(y: 90.72), template: template, recipient: 1234, response: WheelTuning.response))
            // Only this fixture's main thread is busy. No global input is installed.
            occupyUI(for: 0.060)
            let delivered = frames.snapshot()
            XCTAssertGreaterThanOrEqual(delivered.count, 2, "Frame generation must not wait for the UI thread. Attempt \(attempt), times in ms \(delivered.map { $0.0 })")
            if let time = delivered.first?.0 { first.append(time) }
            XCTAssertFalse(delivered.contains { $0.1.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 0 }, "No wasted zero event")
            pump.cancel()
            let count = frames.snapshot().count
            occupyUI(for: 0.050)
            XCTAssertEqual(frames.snapshot().count, count, "Cancellation is serialized with posting")
            XCTAssertFalse(pump.active)
        }
        XCTAssertEqual(first.count, 8)
        guard !first.isEmpty else { return }
        let p50 = first.sorted()[first.count / 2]
        XCTAssertLessThan(p50, 45, "The first nonzero event must precede the 60 ms UI stall")
        print("WHEEL_WORKER_FIRST_NONZERO_P50_MS=\(p50); samples=\(first)")
        let generated = try XCTUnwrap(frames.snapshot().first?.1)
        let native = try XCTUnwrap(NSEvent(cgEvent: generated))
        XCTAssertTrue(native.hasPreciseScrollingDeltas)
        XCTAssertGreaterThan(native.scrollingDeltaY, 0)
        XCTAssertEqual(generated.getIntegerValueField(.scrollWheelEventScrollPhase), 0)
    }

    @MainActor func testProductionPosterReachesIndependentScrollViewDuringUIStall() async throws {
        guard let executable = ProcessInfo.processInfo.environment["LENTA_WHEEL_RECEIVER"] else {
            throw XCTSkip("Requires the separately compiled synthetic wheel receiver")
        }
        guard InteractiveTestScreen.require() != nil else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Lenta-wheel-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("receiver.json"), process = Process()
        process.executableURL = URL(fileURLWithPath: executable); process.arguments = [file.path]
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        func read() -> [String: Any]? {
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        var ready: [String: Any]?
        for _ in 0..<100 {
            if let value = read(), value["pid"] != nil { ready = value; break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let info = try XCTUnwrap(ready, "Owned receiver readiness: running=\(process.isRunning), status=\(process.isRunning ? -1 : process.terminationStatus)")
        let pid = try XCTUnwrap(info["pid"] as? Int32)
        guard process.isRunning, pid == process.processIdentifier else {
            return XCTFail("The synthetic wheel receiver did not identify its own process")
        }
        let x = try XCTUnwrap(info["x"] as? Double), y = try XCTUnwrap(info["y"] as? Double)
        let window = try XCTUnwrap(info["window"] as? Int64)
        let seed = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        seed.location = CGPoint(x: x, y: y)
        seed.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        seed.setIntegerValueField(.eventSourceUserData, value: MouseScrollController.marker)
        seed.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: window)
        seed.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: window)
        // Route only to the spawned receiver and its reported window. Do not
        // inject a session-wide event or move the owner\'s pointer.
        guard InteractiveTestScreen.require() != nil else { return }
        guard process.isRunning else { return XCTFail("The wheel receiver exited before the seed") }
        seed.postToPid(pid)
        var template: CGEvent?
        for _ in 0..<100 {
            if let encoded = read()?["seed"] as? String, let bytes = Data(base64Encoded: encoded) {
                template = CGEvent(withDataAllocator: nil, data: bytes as CFData); break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let captured = try XCTUnwrap(template, "The owned Cocoa window must first acknowledge its annotated seed")
        let pump = WheelFramePump(post: { event, recipient in
            guard recipient == pid else { return false }
            event.postToPid(recipient); return true
        })
        defer { pump.shutdown() }
        guard let screen = InteractiveTestScreen.require() else { return }
        guard process.isRunning else { return XCTFail("The wheel receiver exited before frame delivery") }
        pump.install(screen.displayLink(target: pump, selector: #selector(WheelFramePump.displayFrame(_:))))
        XCTAssertTrue(pump.submit(ScrollVector(y: -90.72), template: captured, recipient: pid, response: WheelTuning.response))
        occupyUI(for: 0.060)
        let during = (read()?["distances"] as? [Double]) ?? []
        XCTAssertGreaterThanOrEqual(during.count, 2, "A separate Cocoa process must receive frames before our main thread becomes free")
        XCTAssertTrue(during.allSatisfy { $0 < 0 }, "The receiving view sees the requested direction")
        XCTAssertGreaterThan((read()?["offset"] as? Double) ?? 0, 0, "The independent NSScrollView actually moves its document")
        pump.cancel()
        try await Task.sleep(nanoseconds: 120_000_000)
        let drained = (read()?["distances"] as? [Double])?.count ?? 0
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual((read()?["distances"] as? [Double])?.count, drained)
        print("WHEEL_EXTERNAL_RECEIVER_OK: received \(during.count) frames during a 60 ms sender UI stall; cancellation drained cleanly")
    }

    @MainActor private func occupyUI(for seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    @MainActor func testAChangedRecipientStartsAFreshBurstAndTinyInputCanPassThrough() async throws {
        let lock = NSLock(), recipients = NSMutableArray(), deltas = NSMutableArray()
        let pump = WheelFramePump(post: { event, recipient in
            lock.lock(); recipients.add(recipient); deltas.add(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)); lock.unlock()
            return true
        })
        defer { pump.shutdown() }
        let screen = try XCTUnwrap(NSScreen.main)
        pump.install(screen.displayLink(target: pump, selector: #selector(WheelFramePump.displayFrame(_:))))
        let template = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        XCTAssertFalse(pump.submit(ScrollVector(y: 90.72), template: template, recipient: 0, response: WheelTuning.response))
        XCTAssertFalse(pump.submit(ScrollVector(y: 1), template: template, recipient: 2222, response: WheelTuning.response), "A sub-threshold burst must be returned to the native input path")
        XCTAssertTrue(pump.submit(ScrollVector(y: 90.72), template: template, recipient: 1111, response: WheelTuning.response))
        XCTAssertTrue(pump.submit(ScrollVector(y: 90.72), template: template, recipient: 2222, response: WheelTuning.response))
        for _ in 0..<100 {
            if !pump.active { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(pump.active, "The bounded impulse must finish")
        pump.cancel()
        let snapshot = lock.withLock { (recipients.compactMap { ($0 as? NSNumber)?.int32Value }, deltas.compactMap { ($0 as? NSNumber)?.int64Value }) }
        let position = try XCTUnwrap(snapshot.0.firstIndex(of: 2222))
        let newDistance = zip(snapshot.0, snapshot.1).filter { $0.0 == 2222 }.reduce(Int64(0)) { $0 + $1.1 }
        XCTAssertEqual(newDistance, 73, "The new window gets exactly one complete impulse, independently of display callback phase")
        XCTAssertTrue(snapshot.0[position...].allSatisfy { $0 == 2222 })
    }

    private final class FrameTarget: NSObject {
        @objc func tick(_ link: CADisplayLink) {}
    }

    @MainActor func testInstallAfterShutdownInvalidatesTheRejectedLink() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let pump = WheelFramePump(post: { _, _ in true })
        pump.shutdown()

        weak var target: FrameTarget?
        let link = autoreleasepool {
            let receiver = FrameTarget()
            target = receiver
            return screen.displayLink(target: receiver, selector: #selector(FrameTarget.tick(_:)))
        }
        defer { link.invalidate() }
        XCTAssertNotNil(target)
        pump.install(link)
        XCTAssertFalse(pump.hasDisplayClock)
        XCTAssertNil(target, "Invalidating the rejected link must release its target")
    }

    @MainActor func testReplacingDisplayLinkReleasesThePreviousTarget() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let pump = WheelFramePump(post: { _, _ in true })
        defer { pump.shutdown() }

        weak var previousTarget: FrameTarget?
        let previous = autoreleasepool {
            let receiver = FrameTarget()
            previousTarget = receiver
            return screen.displayLink(target: receiver, selector: #selector(FrameTarget.tick(_:)))
        }
        defer { previous.invalidate() }
        pump.install(previous)
        XCTAssertNotNil(previousTarget)

        weak var replacementTarget: FrameTarget?
        let replacement = autoreleasepool {
            let receiver = FrameTarget()
            replacementTarget = receiver
            return screen.displayLink(target: receiver, selector: #selector(FrameTarget.tick(_:)))
        }
        defer { replacement.invalidate() }
        pump.install(replacement)
        XCTAssertNil(previousTarget)
        XCTAssertTrue(pump.hasDisplayClock)
        XCTAssertNotNil(replacementTarget)

        pump.shutdown()
        XCTAssertNil(replacementTarget)
        XCTAssertFalse(pump.hasDisplayClock)
    }

    @MainActor func testFailureStopsInsteadOfSwallowingFutureInputAndShutdownIsIdempotent() async throws {
        let failed = expectation(description: "Poster failure is reported")
        let pump = WheelFramePump(post: { _, _ in false }, failed: { failed.fulfill() })
        defer { pump.shutdown() }
        let screen = try XCTUnwrap(NSScreen.main)
        pump.install(screen.displayLink(target: pump, selector: #selector(WheelFramePump.displayFrame(_:))))
        let template = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        XCTAssertTrue(pump.submit(ScrollVector(y: 90.72), template: template, recipient: 1234, response: WheelTuning.response))
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertFalse(pump.active)
        pump.shutdown(); pump.shutdown()
        XCTAssertFalse(pump.submit(ScrollVector(y: 90.72), template: template, recipient: 1234, response: WheelTuning.response))
    }
}
