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
    }
    private let lock = NSRecursiveLock()
    private var options: Options
    let target: Target?
    private let authorized: (Target) -> Bool
    private let frames: WheelFramePump?
    private var impulse = WheelImpulse()
    private let screenChanged: (CGDirectDisplayID) -> Void
    private var screen: CGDirectDisplayID?
    private var loop: CFRunLoop?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var thread: Thread?
    private var closed = false

    init(options: Options, target: Target? = nil, frames: WheelFramePump?,
         authorized: @escaping (Target) -> Bool = { $0.isAuthorized },
         screenChanged: @escaping (CGDirectDisplayID) -> Void) {
        self.target = target
        self.authorized = authorized
        self.options = options; self.frames = frames; self.screenChanged = screenChanged
    }

    private func createTap() -> CFMachPort? {
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            return Unmanaged<WheelInputTap>.fromOpaque(info).takeUnretainedValue().handle(type: type, event: event)
        }
        var mask = CGEventMask(1) << CGEventType.scrollWheel.rawValue
        if #available(macOS 27.3, *) {
            guard let target, target.pid > 0, authorized(target) else { return nil }
            return CGEvent.tapCreateForPid(pid: target.pid, place: .tailAppendEventTap, options: .defaultTap,
                                            eventsOfInterest: mask, callback: callback, userInfo: pointer)
        }
        for type in [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .flagsChanged] {
            mask |= CGEventMask(1) << type.rawValue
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
        lock.lock(); options = next
        defer { lock.unlock() }
        if reset { impulse = WheelImpulse() }
        guard let tap, !closed else { return false }
        if target == nil, !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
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
            frames?.cancel()
            impulse = WheelImpulse()
            if let tap, target == nil || type == .tapDisabledByTimeout {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == MouseScrollController.marker { return Unmanaged.passUnretained(event) }
        guard type == .scrollWheel else { frames?.cancel(); return Unmanaged.passUnretained(event) }
        let annotated = event.getIntegerValueField(.eventTargetUnixProcessID)
        let pid = annotated > 0 ? Int32(exactly: annotated) : options.frontPID
        guard let pid, options.running.contains(pid),
              target == nil || (pid == target?.pid && pid == options.frontPID),
              ScrollPolicy.handles(enabled: true,
                continuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
                phase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
                momentum: event.getIntegerValueField(.scrollWheelEventMomentumPhase), synthetic: false,
                excluded: options.excluded.contains(pid),
                zoomModifier: !event.flags.intersection([.maskControl, .maskCommand]).isEmpty,
                scrollCount: event.getIntegerValueField(.scrollWheelEventScrollCount)) else {
            frames?.cancel()
            impulse = WheelImpulse()
            return Unmanaged.passUnretained(event)
        }
        if let target, !authorized(target) {
            frames?.cancel()
            impulse = WheelImpulse()
            return Unmanaged.passUnretained(event)
        }
        if options.reverse { MouseScrollController.reverseEvent(event) }
        guard options.smooth else { return Unmanaged.passUnretained(event) }
        func points(_ pixel: CGEventField, _ fixed: CGEventField, _ line: CGEventField) -> Double {
            WheelDistance.points(pixel: event.getDoubleValueField(pixel), fixed: event.getDoubleValueField(fixed),
                lines: Double(event.getIntegerValueField(line)), minimumStep: options.minimumStep, speed: options.speed)
        }
        let input = ScrollVector(x: points(.scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventDeltaAxis2),
                                 y: points(.scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventDeltaAxis1))
        if let target, !target.canPostFrames || !Target.hasFrameAccess(.read()) {
            frames?.cancel()
            // Scoped AX access does not imply that Quartz can deliver additional
            // frames. Return each physical step through the authorized tap.
            if !input.isEmpty {
                let delta = impulse.filter(input, event: event, response: options.response)
                MouseScrollController.applyPixelDeltas(to: event, x: delta.x, y: delta.y)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let frames else { return Unmanaged.passUnretained(event) }
        if let display = options.displays.first(where: { $0.bounds.contains(event.location) }), screen != display.id {
            screen = display.id; screenChanged(display.id)
        }
        if target != nil {
            // Return the first pixel synchronously. A grant can be revoked while
            // the remaining distance is waiting for its first display frame.
            func firstPixel(_ value: Double) -> Int32 { Int32(max(-1, min(1, value))) }
            let x = firstPixel(input.x), y = firstPixel(input.y)
            let remaining = ScrollVector(x: input.x - Double(x), y: input.y - Double(y))
            if (x != 0 || y != 0), frames.submit(remaining, template: event, recipient: pid, response: options.response) {
                MouseScrollController.applyPixelDeltas(to: event, x: x, y: y)
            }
            return Unmanaged.passUnretained(event)
        }
        return frames.submit(input, template: event, recipient: pid, response: options.response) ? nil : Unmanaged.passUnretained(event)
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
