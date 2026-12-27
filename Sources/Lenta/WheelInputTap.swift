import AppKit
import ApplicationServices
import LentaCore

/// The input run loop checks the captured process identity without dispatching
/// to the main actor.
final class WheelInputTap: @unchecked Sendable {
    /// A process-bound tap cannot be retargeted by changing its options.
    struct Target: Equatable, Sendable {
        let application: NSRunningApplication
        let pid: Int32
        let bundleID: String
        let canPostFrames: Bool

        static func hasFrameAccess(_ snapshot: PastePermission.Snapshot) -> Bool {
            snapshot.accessibility && snapshot.eventPosting
        }

        var isAuthorized: Bool {
            guard pid > 0, application.processIdentifier == pid, application.isActive, !application.isTerminated,
                  application.bundleIdentifier == bundleID,
                  NSRunningApplication(processIdentifier: pid)?.isEqual(application) == true else { return false }
            return PastePermission.isAuthorized(for: bundleID)
        }

        func canDeliverFrame(to recipient: Int32) -> Bool {
            canPostFrames && recipient == pid && Self.hasFrameAccess(.read()) && isAuthorized
        }
    }

    /// One session tap can serve several processes. Retain the process identity
    /// for the current burst so a recycled PID cannot inherit queued frames.
    final class Session: @unchecked Sendable {
        private let lock = NSLock()
        private var recipient: NSRunningApplication?
        private let granted: () -> Bool
        private let isCurrent: (NSRunningApplication, Int32) -> Bool

        init(granted: @escaping () -> Bool = { Target.hasFrameAccess(.read()) },
             isCurrent: @escaping (NSRunningApplication, Int32) -> Bool = {
                 !$0.isTerminated && $0.isEqual(NSRunningApplication(processIdentifier: $1))
             }) {
            self.granted = granted
            self.isCurrent = isCurrent
        }

        func accept(_ application: NSRunningApplication?, pid: Int32, frames: WheelFramePump?) -> Bool {
            guard granted(), let application, application.processIdentifier == pid, isCurrent(application, pid) else { return false }
            lock.lock()
            let changed = recipient != application
            lock.unlock()
            // Never wait on the pump while holding the recipient lock.
            if changed {
                frames?.cancel()
                lock.lock()
                recipient = application
                lock.unlock()
            }
            return true
        }

        func canPost(to pid: Int32) -> Bool {
            lock.lock()
            let app = recipient
            lock.unlock()
            guard granted(), let app, app.processIdentifier == pid else { return false }
            return isCurrent(app, pid)
        }
    }

    struct Profile: Equatable, Sendable {
        var reverse: Bool
        var smooth: Bool
        var response: Double
        var speed: Double
        var minimumStep: Double
        var acceleratesSeries: Bool = false
    }

    struct Display: Sendable {
        let id: CGDirectDisplayID
        let bounds: CGRect
    }
    struct Options: Sendable {
        var reverse: Bool
        var smooth: Bool
        var response: Double
        var speed: Double
        var minimumStep: Double
        var frontPID: Int32?
        var running: Set<Int32>
        var excluded: Set<Int32>
        var displays: [Display] = []
        var applications: [Int32: NSRunningApplication] = [:]
        var profiles: [Int32: Profile] = [:]

        func profile(for pid: Int32) -> Profile {
            profiles[pid] ?? Profile(reverse: reverse, smooth: smooth, response: response, speed: speed, minimumStep: minimumStep)
        }
    }
    private let lock = NSRecursiveLock()
    private var options: Options
    let target: Target?
    private let session: Session?
    private let authorized: (Target) -> Bool
    private let frames: WheelFramePump?
    private var impulse = WheelImpulse()
    private var series = Series()
    private var burstPID: Int32?
    private func resetBurst() {
        frames?.cancel()
        burstPID = nil
        impulse = WheelImpulse()
        series = Series()
    }

    struct Series {
        private var pid: Int32?
        private var profile: Profile?
        private var context: MouseScrollController.WheelContext?
        private var timestamp: CGEventTimestamp = 0
        private var last = ScrollVector()
        private var level = 0

        mutating func apply(_ input: ScrollVector, context current: MouseScrollController.WheelContext,
                            time: CGEventTimestamp, recipient: Int32, profile next: Profile) -> ScrollVector {
            guard next.acceleratesSeries, (input.x == 0) != (input.y == 0) else {
                self = Series()
                return input
            }
            let continues = recipient == pid && profile == next && context?.matches(current) == true
                && time > timestamp && time - timestamp <= 80_000_000
                && (last.x * input.x > 0 || last.y * input.y > 0)
            level = continues ? min(level + 1, 3) : 0
            pid = recipient
            profile = next
            context = current
            timestamp = time
            last = input
            let multiplier = 1 + Double(level) / 5
            func scaled(_ value: Double) -> Double { max(-8000, min(8000, value * multiplier)) }
            return ScrollVector(x: scaled(input.x), y: scaled(input.y))
        }
    }
    private let screenChanged: (CGDirectDisplayID) -> Void
    private var screen: CGDirectDisplayID?
    private var loop: CFRunLoop?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var thread: Thread?
    private var closed = false

    init(options: Options, target: Target? = nil, frames: WheelFramePump?,
         session: Session? = nil, authorized: @escaping (Target) -> Bool = { $0.isAuthorized },
         screenChanged: @escaping (CGDirectDisplayID) -> Void) {
        self.session = session
        self.target = target
        self.authorized = authorized
        self.options = options; self.frames = frames; self.screenChanged = screenChanged
    }

    static let eventMask = [CGEventType.scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown, .flagsChanged]
        .reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }

    private func createTap() -> CFMachPort? {
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            return Unmanaged<WheelInputTap>.fromOpaque(info).takeUnretainedValue().handle(type: type, event: event)
        }
        let mask = Self.eventMask
        if #available(macOS 27.3, *) {
            if let target {
                guard target.pid > 0, authorized(target) else { return nil }
                return CGEvent.tapCreateForPid(pid: target.pid, place: .tailAppendEventTap, options: .defaultTap,
                                                eventsOfInterest: mask, callback: callback, userInfo: pointer)
            }
            guard session != nil, Target.hasFrameAccess(.read()) else { return nil }
        }
        return CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap,
                                 options: .defaultTap, eventsOfInterest: mask, callback: callback, userInfo: pointer)
    }
    @discardableResult func start() -> Bool {
        let ready = DispatchSemaphore(value: 0)
        let worker = Thread { [weak self] in
            guard let self else { ready.signal(); return }
            let tap = self.createTap()
            self.lock.lock()
            self.loop = CFRunLoopGetCurrent(); self.tap = tap
            if let tap { self.source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) }
            let source = self.source
            self.lock.unlock()
            if let source { CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes) }
            if let tap, source != nil { CGEvent.tapEnable(tap: tap, enable: true) }
            ready.signal()
            if let tap, source != nil, CGEvent.tapIsEnabled(tap: tap) {
                CFRunLoopRun()
                CFMachPortInvalidate(tap)
            }
        }
        worker.name = "Lenta wheel input"; worker.qualityOfService = .userInteractive
        thread = worker; worker.start(); ready.wait()
        lock.lock(); defer { lock.unlock() }
        guard let tap, source != nil else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }
    @discardableResult func update(_ next: Options, reset: Bool = false) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        // A system file panel can close without activating another application.
        // Cancel its tail as soon as the process snapshot loses that recipient.
        if reset { resetBurst() }
        else if let pid = burstPID,
                !next.running.contains(pid) || next.excluded.contains(pid)
                || options.applications[pid] != next.applications[pid]
                || options.profile(for: pid) != next.profile(for: pid)
                || (target != nil && next.frontPID != pid) {
            resetBurst()
        }
        options = next
        guard let tap, !closed else { return false }
        if target == nil, session == nil, !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
        return CGEvent.tapIsEnabled(tap: tap)
    }
    func shutdown() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true; frames?.cancel()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let loop { CFRunLoopStop(loop); CFRunLoopWakeUp(loop) }
        lock.unlock(); thread = nil
    }
    /// Also exercised directly by synthetic tests: no session-wide injection.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return Unmanaged.passUnretained(event) }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            resetBurst()
            if let tap, (target == nil && session == nil) || type == .tapDisabledByTimeout {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == MouseScrollController.marker { return Unmanaged.passUnretained(event) }
        guard type == .scrollWheel else {
            resetBurst()
            return Unmanaged.passUnretained(event)
        }
        let annotated = event.getIntegerValueField(.eventTargetUnixProcessID)
        // A session tap may see scrolling over an inactive window. Only a
        // process-bound tap can identify an unannotated recipient.
        let pid = annotated == 0 ? target?.pid : Int32(exactly: annotated)
        guard let pid, pid > 0, pid != ProcessInfo.processInfo.processIdentifier, options.running.contains(pid),
              target == nil || (pid == target?.pid && pid == options.frontPID),
              ScrollPolicy.handles(enabled: true,
                continuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
                phase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
                momentum: event.getIntegerValueField(.scrollWheelEventMomentumPhase), synthetic: false,
                excluded: options.excluded.contains(pid),
                zoomModifier: !event.flags.intersection([.maskControl, .maskCommand, .maskAlternate]).isEmpty,
                scrollCount: event.getIntegerValueField(.scrollWheelEventScrollCount)) else {
            resetBurst()
            return Unmanaged.passUnretained(event)
        }
        let profile = options.profile(for: pid)
        // An unchanged event does not need another permission/identity lookup.
        guard profile.reverse || profile.smooth else {
            resetBurst()
            return Unmanaged.passUnretained(event)
        }
        if let target, !authorized(target) {
            resetBurst()
            return Unmanaged.passUnretained(event)
        }
        if let session, !session.accept(options.applications[pid], pid: pid, frames: frames) {
            resetBurst()
            return Unmanaged.passUnretained(event)
        }
        if profile.reverse { MouseScrollController.reverseEvent(event) }
        guard profile.smooth else { resetBurst(); return Unmanaged.passUnretained(event) }
        burstPID = pid
        func points(_ pixel: CGEventField, _ fixed: CGEventField, _ line: CGEventField) -> Double {
            WheelDistance.points(pixel: event.getDoubleValueField(pixel), fixed: event.getDoubleValueField(fixed),
                lines: Double(event.getIntegerValueField(line)), minimumStep: profile.minimumStep, speed: profile.speed)
        }
        let distance = ScrollVector(x: points(.scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventDeltaAxis2),
                                 y: points(.scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventDeltaAxis1))
        let input = series.apply(distance, context: MouseScrollController.WheelContext(event: event),
                                 time: event.timestamp, recipient: pid, profile: profile)
        if let target, !target.canPostFrames || !Target.hasFrameAccess(.read()) {
            frames?.cancel()
            // Scoped AX access does not imply that Quartz can deliver additional
            // frames. Return each physical step through the authorized tap.
            if !input.isEmpty {
                let delta = impulse.filter(input, event: event, response: profile.response)
                MouseScrollController.applyPixelDeltas(to: event, x: delta.x, y: delta.y)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let frames else { return Unmanaged.passUnretained(event) }
        if let display = options.displays.first(where: { $0.bounds.contains(event.location) }), screen != display.id {
            screen = display.id; screenChanged(display.id)
        }
        if target != nil || session != nil {
            // Return the first pixel synchronously. A grant can be revoked while
            // the remaining distance is waiting for its first display frame.
            func firstPixel(_ value: Double) -> Int32 { Int32(max(-1, min(1, value))) }
            let x = firstPixel(input.x), y = firstPixel(input.y)
            let remaining = ScrollVector(x: input.x - Double(x), y: input.y - Double(y))
            if (x != 0 || y != 0), frames.submit(remaining, template: event, recipient: pid, response: profile.response) {
                MouseScrollController.applyPixelDeltas(to: event, x: x, y: y)
            }
            return Unmanaged.passUnretained(event)
        }
        return frames.submit(input, template: event, recipient: pid, response: profile.response) ? nil : Unmanaged.passUnretained(event)
    }
}

/// Filter changes of speed within one burst when the only available event
/// is the original wheel step. There is no timer, synthesized input or tail.
private struct WheelImpulse {
    private var timestamp: CGEventTimestamp = 0
    private var context: MouseScrollController.WheelContext?
    private var previous = ScrollVector()

    mutating func filter(_ input: ScrollVector, event: CGEvent, response: Double) -> (x: Int32, y: Int32) {
        let current = MouseScrollController.WheelContext(event: event)
        let elapsed = event.timestamp > timestamp ? Double(event.timestamp - timestamp) * 1e-9 : 0
        let continuing = elapsed > 0 && elapsed < 0.15 && context?.matches(current) == true
        let weight = continuing && response.isFinite && response > 0 ? exp(-elapsed / response) : 0
        func step(_ value: Double, after last: Double) -> Double {
            guard value * last > 0 else { return value }
            return last * weight + value * (1 - weight)
        }
        previous = ScrollVector(x: step(input.x, after: previous.x), y: step(input.y, after: previous.y))
        context = current
        timestamp = event.timestamp
        func pixels(_ value: Double) -> Int32 {
            guard value != 0 else { return 0 }
            return Int32(value.sign == .minus ? min(-1, value.rounded()) : max(1, value.rounded()))
        }
        return (pixels(previous.x), pixels(previous.y))
    }
}
