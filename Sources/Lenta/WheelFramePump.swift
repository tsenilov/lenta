import AppKit
import QuartzCore
import LentaCore

/// Own frame executor. AppKit policy stays on the main actor; the frame path
/// uses only a captured event, bounded math and a serialized posting function.
final class WheelFramePump: NSObject, @unchecked Sendable {
    typealias Poster = (CGEvent, Int32) -> Bool
    typealias ScheduleWatchdog = (@escaping @Sendable () -> Void) -> () -> Void
    private enum Tick {
        case display(CADisplayLink)
        case watchdog(UInt64)
    }

    // Invalidation must release the target before install or shutdown returns.
    // Serialize it with this link's run-loop work outside the frame lock.
    private final class Display {
        let link: CADisplayLink
        private let lock = NSLock()
        private var valid = true

        init(_ link: CADisplayLink) { self.link = link }

        func update(paused: Bool, installing: Bool) {
            lock.lock(); defer { lock.unlock() }
            guard valid else { return }
            link.isPaused = paused
            if installing { link.add(to: .current, forMode: .common) }
        }

        func invalidate() {
            lock.lock(); defer { lock.unlock() }
            valid = false
            link.invalidate()
        }
    }

    private let lock = NSRecursiveLock()
    private let loopLock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var display: Display?
    private let clock: () -> Double
    private let scheduleWatchdog: ScheduleWatchdog
    private var cancelWatchdog: (() -> Void)?
    private var generation: UInt64 = 0
    private var motion = ScrollMotion()
    private var fractions = ScrollVector()
    private var template: CGEvent?
    private var recipient: Int32?
    private var response = WheelTuning.response
    private var lastFrame = 0.0
    private var lastMovement = 0.0
    private var startupFramesRemaining = 0
    private var fallback = false
    private var running = false
    private var closed = false
    private let post: Poster
    private let failed: () -> Void

    init(post: @escaping Poster, failed: @escaping () -> Void = {},
         clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         scheduleWatchdog: @escaping ScheduleWatchdog = WheelFramePump.makeWatchdogScheduler()) {
        self.post = post; self.failed = failed
        self.clock = clock; self.scheduleWatchdog = scheduleWatchdog
        super.init()
        let worker = Thread { [weak self] in
            guard let self else { return }
            let port = Port()
            RunLoop.current.add(port, forMode: .default)
            self.loopLock.lock(); self.runLoop = CFRunLoopGetCurrent(); self.loopLock.unlock()
            self.ready.signal()
            CFRunLoopRun()
            port.invalidate()
        }
        worker.name = "Lenta wheel frames"
        worker.qualityOfService = .userInteractive
        thread = worker; worker.start(); ready.wait()
    }

    /// The screen-bound link is constructed on main, then scheduled on our run loop.
    func install(_ link: CADisplayLink) {
        lock.lock()
        guard !closed else {
            lock.unlock()
            link.invalidate()
            return
        }
        guard display?.link !== link else { lock.unlock(); return }
        let old = display
        display = Display(link); fallback = false
        updateDisplayLocked(installing: true)
        lock.unlock()
        old?.invalidate()
    }

    // A delayed display operation must neither hold up the watchdog nor
    // reactivate a cancelled burst. Read the current state on the link's loop.
    private func updateDisplayLocked(installing: Bool = false) {
        guard !closed, let display else { return }
        perform { [weak self, weak display] in
            guard let self, let display else { return }
            self.lock.lock()
            let current = !self.closed && self.display === display
            let paused = !self.running || self.fallback
            self.lock.unlock()
            guard current else { return }
            display.update(paused: paused, installing: installing)
        }
    }

    /// Starts a burst by consuming the zero startup sample immediately, rather
    /// than spending a screen refresh on a frame that cannot move anything.
    @discardableResult func submit(_ input: ScrollVector, template: CGEvent, recipient: Int32,
                                   response: Double) -> Bool {
        guard recipient > 0, input.x.isFinite, input.y.isFinite, !input.isEmpty,
              let snapshot = template.copy() else { return false }
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return false }
        if let previous = self.template,
           self.recipient != recipient || !MouseScrollController.sameContext(previous, snapshot) {
            clearLocked()
        }
        self.response = response; self.template = snapshot; self.recipient = recipient
        if input.x == 0 || input.x * motion.pending.x < 0 { fractions.x = 0 }
        if input.y == 0 || input.y * motion.pending.y < 0 { fractions.y = 0 }
        motion.add(input)
        if !running {
            _ = motion.advance(seconds: 1.0 / 60, response: response)
            guard !motion.pending.isEmpty else { clearLocked(); return false }
            running = true; fallback = display == nil
            lastFrame = clock()
            lastMovement = lastFrame
            startupFramesRemaining = 2
            generation &+= 1
            let burst = generation
            cancelWatchdog = scheduleWatchdog { [weak self] in self?.advance(.watchdog(burst)) }
            updateDisplayLocked()
        }
        return true
    }

    func cancel() {
        lock.lock(); clearLocked(); lock.unlock()
    }
    var isStale: Bool { lock.lock(); defer { lock.unlock() }; return running && clock() - lastFrame >= 0.15 }
    var hasDisplayClock: Bool { lock.lock(); defer { lock.unlock() }; return display != nil }
    var active: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Explicit lifetime: the run loop does not depend on deinit to release itself.
    func shutdown() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true; clearLocked()
        let old = display; display = nil
        lock.unlock()
        old?.invalidate()
        loopLock.lock(); let loop = runLoop; loopLock.unlock()
        if let loop { CFRunLoopStop(loop); CFRunLoopWakeUp(loop) }
        thread = nil
    }

    @objc func displayFrame(_ link: CADisplayLink) { advance(.display(link)) }

    static func needsFallback(elapsed: Double, awaitingFirstFrame: Bool) -> Bool {
        // Allow one full 60 Hz refresh plus slack. A zero-delta display
        // callback is not evidence that the first movement reached the view.
        awaitingFirstFrame ? elapsed >= 0.018 : elapsed > 0.05
    }

    // Arm directly from submit. A stalled display run loop cannot delay the
    // first check. The queue has no source or periodic work between bursts.
    private static func makeWatchdogScheduler() -> ScheduleWatchdog {
        let queue = DispatchQueue(label: "Lenta wheel watchdog", qos: .userInteractive)
        return { tick in
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(19), repeating: 1.0 / 60, leeway: .milliseconds(1))
            timer.setEventHandler(handler: tick)
            timer.activate()
            return { timer.cancel() }
        }
    }

    private func advance(_ tick: Tick) {
        let failure = lock.withLock { advanceLocked(tick) }
        if failure { failed() }
    }

    // Check ownership and post in one critical section. A cancelled source
    // may already have a handler waiting for this lock when a new burst starts.
    private func advanceLocked(_ tick: Tick) -> Bool {
        guard running, !closed, let template, let recipient else { return false }
        let now = clock()
        switch tick {
        case .display(let link):
            guard display?.link === link, !fallback else { return false }
        case .watchdog(let burst):
            guard generation == burst else { return false }
            if !fallback {
                let starting = startupFramesRemaining > 0
                let elapsed = now - (starting ? lastMovement : lastFrame)
                guard Self.needsFallback(elapsed: elapsed, awaitingFirstFrame: starting) else { return false }
                fallback = true
                updateDisplayLocked()
            }
        }
        guard now - lastFrame < 0.15 else { clearLocked(); return false }
        let delta = motion.advance(seconds: now - lastFrame, response: response)
        lastFrame = now
        var failure = false
        fractions.x += delta.x; fractions.y += delta.y
        let x = Int32(fractions.x), y = Int32(fractions.y)
        fractions.x -= Double(x); fractions.y -= Double(y)
        if x != 0 || y != 0 {
            if let event = MouseScrollController.makeSmoothEvent(from: template, x: x, y: y) {
                // Serialize posting with cancellation: after cancel returns, no
                // captured frame from the old burst can escape this lock.
                let burst = generation
                failure = !post(event, recipient)
                guard running, generation == burst else { return false }
                if !failure && startupFramesRemaining > 0 {
                    startupFramesRemaining -= 1
                    lastMovement = now
                }
            } else { failure = true }
        }
        if failure || motion.pending.isEmpty { clearLocked() }
        return failure
    }

    private func clearLocked() {
        let pauseDisplay = running && !fallback
        running = false; fallback = false; startupFramesRemaining = 0
        motion.reset(); fractions = ScrollVector()
        template = nil; recipient = nil
        cancelWatchdog?(); cancelWatchdog = nil
        if pauseDisplay { updateDisplayLocked() }
    }
    private func perform(_ operation: @escaping () -> Void) {
        loopLock.lock(); let loop = runLoop; loopLock.unlock()
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, operation)
        CFRunLoopWakeUp(loop)
    }
}
