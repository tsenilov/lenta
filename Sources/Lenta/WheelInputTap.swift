import ApplicationServices
import Foundation
import LentaCore

/// The input run loop never waits for AppKit or the main actor. Policy and
/// process identities arrive as immutable snapshots from the controller.
final class WheelInputTap: @unchecked Sendable {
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
    private let frames: WheelFramePump
    private let screenChanged: (CGDirectDisplayID) -> Void
    private var screen: CGDirectDisplayID?
    private var loop: CFRunLoop?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var thread: Thread?
    private var closed = false

    init(options: Options, frames: WheelFramePump, screenChanged: @escaping (CGDirectDisplayID) -> Void) {
        self.options = options; self.frames = frames; self.screenChanged = screenChanged
    }
    @discardableResult func start() -> Bool {
        let ready = DispatchSemaphore(value: 0)
        let worker = Thread { [weak self] in
            guard let self else { ready.signal(); return }
            let mask = [CGEventType.scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown, .flagsChanged]
                .reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
            let pointer = Unmanaged.passUnretained(self).toOpaque()
            let tap = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap,
                options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, info in
                    guard let info else { return Unmanaged.passUnretained(event) }
                    return Unmanaged<WheelInputTap>.fromOpaque(info).takeUnretainedValue().handle(type: type, event: event)
                }, userInfo: pointer)
            self.lock.lock()
            self.loop = CFRunLoopGetCurrent(); self.tap = tap
            if let tap { self.source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) }
            let source = self.source
            self.lock.unlock()
            if let source { CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes) }
            ready.signal()
            if let tap, source != nil {
                CGEvent.tapEnable(tap: tap, enable: true)
                CFRunLoopRun()
                CFMachPortInvalidate(tap)
            }
        }
        worker.name = "Lenta wheel input"; worker.qualityOfService = .userInteractive
        thread = worker; worker.start(); ready.wait()
        lock.lock(); defer { lock.unlock() }
        return tap != nil && source != nil
    }
    func update(_ next: Options) {
        lock.lock(); options = next
        if let tap, !closed, !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
        lock.unlock()
    }
    func shutdown() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true; frames.cancel()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let loop { CFRunLoopStop(loop); CFRunLoopWakeUp(loop) }
        lock.unlock(); thread = nil
    }
    /// Also exercised directly by synthetic tests: no session-wide injection.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return Unmanaged.passUnretained(event) }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            frames.cancel()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == MouseScrollController.marker { return Unmanaged.passUnretained(event) }
        guard type == .scrollWheel else { frames.cancel(); return Unmanaged.passUnretained(event) }
        let target = event.getIntegerValueField(.eventTargetUnixProcessID)
        let pid = target > 0 && target <= Int64(Int32.max) ? Int32(target) : options.frontPID
        guard let pid, options.running.contains(pid),
              ScrollPolicy.handles(enabled: true,
                continuous: event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
                phase: event.getIntegerValueField(.scrollWheelEventScrollPhase),
                momentum: event.getIntegerValueField(.scrollWheelEventMomentumPhase), synthetic: false,
                excluded: options.excluded.contains(pid),
                zoomModifier: !event.flags.intersection([.maskControl, .maskCommand]).isEmpty,
                scrollCount: event.getIntegerValueField(.scrollWheelEventScrollCount)) else {
            frames.cancel(); return Unmanaged.passUnretained(event)
        }
        if options.reverse { MouseScrollController.reverseEvent(event) }
        guard options.smooth else { return Unmanaged.passUnretained(event) }
        func points(_ pixel: CGEventField, _ fixed: CGEventField, _ line: CGEventField) -> Double {
            WheelDistance.points(pixel: event.getDoubleValueField(pixel), fixed: event.getDoubleValueField(fixed),
                lines: Double(event.getIntegerValueField(line)), minimumStep: options.minimumStep, speed: options.speed)
        }
        let input = ScrollVector(x: points(.scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventDeltaAxis2),
                                 y: points(.scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventDeltaAxis1))
        if let display = options.displays.first(where: { $0.bounds.contains(event.location) }), screen != display.id {
            screen = display.id; screenChanged(display.id)
        }
        return frames.submit(input, template: event, recipient: pid, response: options.response) ? nil : Unmanaged.passUnretained(event)
    }
}
