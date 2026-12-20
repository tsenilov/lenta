import AppKit
import CoreVideo
import QuartzCore

// Measures only native callback scheduling in this process. It installs no
// input taps, posts no input, opens no windows, and reads no user preferences.
final class Samples: @unchecked Sendable {
    private let lock = NSLock()
    private var start: UInt64 = 0
    private var values: [Double] = []
    func begin() { lock.lock(); start = DispatchTime.now().uptimeNanoseconds; values = []; lock.unlock() }
    func record() {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        if start > 0 && values.count < 12 { values.append(Double(now - start) / 1_000_000) }
        lock.unlock()
    }
    func snapshot() -> [Double] { lock.lock(); defer { lock.unlock() }; return values }
}
final class Callback: NSObject {
    let samples = Samples()
    @objc func frame(_ link: CADisplayLink) { samples.record() }
}
func median(_ values: [Double]) -> Double? {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return nil }
    return sorted[sorted.count / 2]
}
func summary(_ trials: [[Double]]) -> [String: Any] {
    let first = trials.compactMap { $0.first }
    let second = trials.compactMap { $0.count > 1 ? $0[1] : nil }
    return ["trials": trials.count, "completed": second.count,
            "first_callback_p50_ms": median(first) as Any? ?? NSNull(),
            "second_callback_p50_ms": median(second) as Any? ?? NSNull(),
            "first_callback_max_ms": first.max() as Any? ?? NSNull(),
            "second_callback_max_ms": second.max() as Any? ?? NSNull(),
            "samples_ms": trials]
}
_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)
NSApp.finishLaunching()
guard let screen = NSScreen.main else { fatalError("A GUI display is required for both clocks") }
let native = Samples()
var cv: CVDisplayLink?
guard CVDisplayLinkCreateWithActiveCGDisplays(&cv) == kCVReturnSuccess, let cv else { fatalError("CVDisplayLink unavailable") }
let context = Unmanaged.passUnretained(native).toOpaque()
guard CVDisplayLinkSetOutputCallback(cv, { _, _, _, _, _, context in
    guard let context else { return kCVReturnError }
    Unmanaged<Samples>.fromOpaque(context).takeUnretainedValue().record()
    return kCVReturnSuccess
}, context) == kCVReturnSuccess else { fatalError("CVDisplayLink callback unavailable") }
var report: [String: Any] = ["kind": "callback scheduling, not physical input latency",
    "maximum_frames_per_second": screen.maximumFramesPerSecond, "owner_input_modified": false]
for busy in [false, true] {
    var caTrials: [[Double]] = [], cvTrials: [[Double]] = []
    for _ in 0..<8 {
        let target = Callback()
        target.samples.begin()
        let ca = screen.displayLink(target: target, selector: #selector(Callback.frame(_:)))
        ca.add(to: .main, forMode: .common)
        if busy { Thread.sleep(forTimeInterval: 0.060) }
        let caDeadline = Date().addingTimeInterval(0.5)
        while target.samples.snapshot().count < 3 && Date() < caDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        ca.invalidate()
        caTrials.append(target.samples.snapshot())
        native.begin()
        guard CVDisplayLinkStart(cv) == kCVReturnSuccess else { fatalError("CVDisplayLink start failed") }
        if busy { Thread.sleep(forTimeInterval: 0.060) }
        let cvDeadline = Date().addingTimeInterval(0.5)
        while native.snapshot().count < 3 && Date() < cvDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        CVDisplayLinkStop(cv)
        cvTrials.append(native.snapshot())
    }
    report[busy ? "main_busy_60ms" : "idle"] = ["ca_created_per_burst": summary(caTrials), "cv_precreated": summary(cvTrials)]
}
let bytes = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
print(String(decoding: bytes, as: UTF8.self))
