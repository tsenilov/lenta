import Foundation

public struct ScrollVector: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double = 0, y: Double = 0) { self.x = x; self.y = y }
    public var isEmpty: Bool { abs(x) < 0.000001 && abs(y) < 0.000001 }
}

/// Default wheel settings shared by the controller and preferences.
public enum WheelTuning {
    public static let minimumStep = 33.6
    public static let speed = 2.70
    public static let duration = 4.35
    public static let response = response(forDuration: duration)

    public static func response(forDuration duration: Double) -> Double {
        let value = duration.isFinite ? min(5, max(0.1, duration)) : self.duration
        let fraction = (1000 * (1 - sqrt(value / 5.2))).rounded() / 1000
        return -1 / (60 * log(1 - fraction))
    }

    public static func duration(forResponse response: Double) -> Double {
        guard response.isFinite, response > 0 else { return duration }
        return min(5, max(0.1, 5.2 * exp(-2 / (60 * response))))
    }
}

/// Two cascaded wheel filters, advanced by the display callback.
/// Uses elapsed time while retaining the reference transition at 60 Hz.
public struct ScrollMotion: Sendable {
    private var remaining = ScrollVector()
    private var tail = ScrollVector()
    private var referencePhase = 0.0
    private var frameFraction = 0.0 // Set on the first advance of each reference frame.
    private let smoothing = 0.23
    public var pending: ScrollVector {
        ScrollVector(x: min(8000, max(-8000, remaining.x + tail.x * (1 - smoothing * referencePhase))),
                     y: min(8000, max(-8000, remaining.y + tail.y * (1 - smoothing * referencePhase))))
    }
    public init() {}
    public mutating func reset() { remaining = ScrollVector(); tail = ScrollVector(); referencePhase = 0 }
    public mutating func add(_ input: ScrollVector) {
        guard input.x.isFinite, input.y.isFinite else { return }
        if input.x == 0 && input.y == 0 {
            reset()
            return
        }
        // Settle the already-consumed portion of the current reference frame
        // before combining another physical impulse. All weights stay positive.
        if referencePhase > 0 {
            let raw = ScrollVector(x: remaining.x * frameFraction * referencePhase,
                                   y: remaining.y * frameFraction * referencePhase)
            tail.x = tail.x * (1 - smoothing * referencePhase) + raw.x
            tail.y = tail.y * (1 - smoothing * referencePhase) + raw.y
            remaining.x -= raw.x; remaining.y -= raw.y; referencePhase = 0
        }
        if input.x != 0 && input.x * pending.x <= 0 { remaining.x = 0; tail.x = 0 }
        if input.y != 0 && input.y * pending.y <= 0 { remaining.y = 0; tail.y = 0 }
        remaining.x = min(8000, max(-8000, pending.x + input.x)) - tail.x
        remaining.y = min(8000, max(-8000, pending.y + input.y)) - tail.y
    }
    public mutating func advance(seconds: Double, response: Double) -> ScrollVector {
        guard seconds > 0, seconds.isFinite else { return ScrollVector() }
        let delay = response.isFinite && response > 0 ? min(1, max(0.005, response)) : WheelTuning.response
        let fraction = 1 - exp(-1 / (60 * delay))
        var frames = seconds * 60, output = ScrollVector()
        // Integrate positive portions of reference-frame output. Unlike a
        // fractional matrix power this cannot produce an anticipatory negative
        // step before the first reference sample. Completion bounds this loop
        // even for an arbitrarily large finite time interval.
        while frames > 0 && !pending.isEmpty {
            if referencePhase == 0 { frameFraction = fraction }
            let portion = min(frames, 1 - referencePhase)
            output.x += tail.x * smoothing * portion
            output.y += tail.y * smoothing * portion
            referencePhase += portion; frames -= portion
            if referencePhase >= 1 - 0.000000000001 {
                let raw = ScrollVector(x: remaining.x * frameFraction, y: remaining.y * frameFraction)
                tail.x = (1 - smoothing) * tail.x + raw.x
                tail.y = (1 - smoothing) * tail.y + raw.y
                remaining.x -= raw.x; remaining.y -= raw.y; referencePhase = 0
                if max(abs(raw.x), abs(raw.y)) <= 1 { reset(); break }
            }
        }
        return output
    }
}

/// Wheel representations are alternatives, never added together.
/// Fixed and line values already express wheel distance in the reference profile.
public enum WheelDistance {
    public static func points(pixel: Double, fixed: Double, lines: Double,
                              minimumStep: Double = WheelTuning.minimumStep, speed: Double = WheelTuning.speed) -> Double {
        let candidates = [pixel, fixed, lines]
        guard let value = candidates.first(where: { $0.isFinite && $0 != 0 }) else { return 0 }
        let step = minimumStep.isFinite ? min(120, max(0, minimumStep)) : WheelTuning.minimumStep
        let gain = speed.isFinite ? min(4, max(0.25, speed)) : WheelTuning.speed
        return (value < 0 ? -1 : 1) * min(8000, max(abs(value), step) * gain)
    }
}

public enum ScrollPolicy {
    public static func handles(enabled: Bool, continuous: Bool, phase: Int64, momentum: Int64,
                               synthetic: Bool, excluded: Bool, zoomModifier: Bool, scrollCount: Int64 = 0) -> Bool {
        enabled && !continuous && phase == 0 && momentum == 0 && scrollCount == 0 && !synthetic && !excluded && !zoomModifier
    }
}
