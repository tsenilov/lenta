import AppKit
import QuartzCore
import LentaCore

/// Own frame executor. AppKit policy stays on the main actor; the frame path
/// uses only a captured event, bounded math and a serialized posting function.
final class WheelFramePump: NSObject, @unchecked Sendable {
    typealias Poster = (CGEvent, Int32) -> Bool
    private let lock = NSRecursiveLock()
    private let loopLock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var displayLink: CADisplayLink?
    private var watchdog: Timer?
    private var motion = ScrollMotion()
    private var fractions = ScrollVector()
    private var template: CGEvent?
    private var recipient: Int32?
    private var response = WheelTuning.response
    private var lastFrame = 0.0
    private var startupFramesRemaining = 0
    private var fallback = false
    private var running = false
    private var closed = false
    private let post: Poster
    private let failed: () -> Void

    init(post: @escaping Poster, failed: @escaping () -> Void = {}) {
        self.post = post; self.failed = failed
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
        let old = displayLink
        displayLink = link; fallback = false; link.isPaused = !running
        lock.unlock()
        old?.invalidate()
        perform { [weak self, weak link] in
            guard let self, let link else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            guard !self.closed, self.displayLink === link else { return }
            link.add(to: .current, forMode: .common)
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
            running = true; fallback = displayLink == nil
            lastFrame = ProcessInfo.processInfo.systemUptime
            startupFramesRemaining = 2
            displayLink?.isPaused = false
            perform { [weak self] in self?.startWatchdog() }
        }
        return true
    }

    func cancel() {
        lock.lock(); clearLocked(); lock.unlock()
    }
    var isStale: Bool { lock.lock(); defer { lock.unlock() }; return running && ProcessInfo.processInfo.systemUptime - lastFrame >= 0.15 }
    var hasDisplayClock: Bool { lock.lock(); defer { lock.unlock() }; return displayLink != nil }
    var active: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Explicit lifetime: the run loop does not depend on deinit to release itself.
    func shutdown() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true; clearLocked()
        let link = displayLink; displayLink = nil
        lock.unlock()
        link?.invalidate()
        loopLock.lock(); let loop = runLoop; loopLock.unlock()
        if let loop { CFRunLoopStop(loop); CFRunLoopWakeUp(loop) }
        thread = nil
    }

    @objc func displayFrame(_ link: CADisplayLink) { advance(usingFallback: false) }

    static func needsFallback(elapsed: Double, awaitingFirstFrame: Bool) -> Bool {
        // Allow one full 60 Hz refresh plus slack. A zero-delta display
        // callback is not evidence that the first movement reached the view.
        awaitingFirstFrame ? elapsed >= 0.018 : elapsed > 0.05
    }

    private func startWatchdog() {
        lock.lock(); defer { lock.unlock() }
        guard running, !closed, watchdog == nil else { return }
        // Anchor to the input, rather than adding the worker dispatch delay.
        let delay = max(0, 0.019 - (ProcessInfo.processInfo.systemUptime - lastFrame))
        let timer = Timer(fire: Date(timeIntervalSinceNow: delay), interval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { return }
            self.lock.lock()
            guard self.watchdog === timer else { self.lock.unlock(); return }
            let elapsed = ProcessInfo.processInfo.systemUptime - self.lastFrame
            let due = self.running && Self.needsFallback(elapsed: elapsed, awaitingFirstFrame: self.startupFramesRemaining > 0)
            if due { self.fallback = true; self.displayLink?.isPaused = true }
            let tick = self.running && self.fallback
            self.lock.unlock()
            if tick { self.advance(usingFallback: true) }
        }
        timer.tolerance = 0.001
        watchdog = timer; RunLoop.current.add(timer, forMode: .common)
    }

    private func advance(usingFallback: Bool) {
        lock.lock()
        guard running, !closed, fallback == usingFallback, let template, let recipient else { lock.unlock(); return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFrame < 0.15 else { clearLocked(); lock.unlock(); return }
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
                failure = !post(event, recipient)
                if !failure && startupFramesRemaining > 0 { startupFramesRemaining -= 1 }
            } else { failure = true }
        }
        if failure || motion.pending.isEmpty { clearLocked() }
        lock.unlock()
        if failure { failed() }
    }

    private func clearLocked() {
        running = false; fallback = false; startupFramesRemaining = 0
        motion.reset(); fractions = ScrollVector()
        template = nil; recipient = nil
        displayLink?.isPaused = true
        watchdog?.invalidate(); watchdog = nil
    }
    private func perform(_ operation: @escaping () -> Void) {
        loopLock.lock(); let loop = runLoop; loopLock.unlock()
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, operation)
        CFRunLoopWakeUp(loop)
    }
}
