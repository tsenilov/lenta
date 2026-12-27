#!/bin/sh
# Offline replay. Run scripts/replay-wheel.sh > wheel.csv on a Mac with Swift.
# The production core is interpreted together with a one-axis model of the
# delivery adapters. No AppKit, Quartz events, clock, account or TCC interaction.
set -eu
cd "$(dirname "$0")/.."
{ cat Sources/LentaCore/ScrollMotion.swift; cat <<'SWIFT'

enum Delivery: String, CaseIterable { case legacy, scopedFrames, scopedStep }
struct Tuning {
    let name: String, step: Double, gain: Double, response: Double
    init(_ name: String, _ step: Double, _ gain: Double, _ duration: Double) {
        self.name = name; self.step = step; self.gain = gain
        response = WheelTuning.response(forDuration: duration)
    }
}
// Frozen inputs for comparison with the profile definitions in MouseWheelProfiles.
let profiles = [Tuning("old", WheelTuning.minimumStep, WheelTuning.speed, WheelTuning.duration),
                Tuning("candidate", 22, 1, 1.75), Tuning("precise", 0, 1, 2),
                Tuning("balanced", 24, 1, 2), Tuning("smooth", 24, 1, 3), Tuning("fast", 24, 1, 2)]
func replay(_ profile: Tuning, _ path: Delivery, _ hz: Int, _ count: Int) {
    var motion = ScrollMotion(), fraction = 0.0, previous = 0.0
    var events = 0, total = 0, first = -1, last = 0
    let gap = hz / 20, final = (count - 1) * gap // 50 ms, same window and direction
    let precise = profile.name == "precise"
    func emit(_ delta: Int, at tick: Int) {
        guard delta != 0 else { return }
        if events == 0 { first = tick }
        last = tick; events += 1; total += delta
    }
    for tick in 0...hz*5 {
        // A display callback at the same instant precedes the next input.
        if !motion.pending.isEmpty {
            fraction += motion.advance(seconds: 1 / Double(hz), response: profile.response).y
            emit(Int(fraction), at: tick)
            fraction = motion.pending.isEmpty ? 0 : fraction - Double(Int(fraction))
        }
        if tick <= final && tick % gap == 0 {
            if precise { emit(1, at: tick); continue } // original line, no frame conversion
            let level = profile.name == "fast" ? min(3, tick / gap) : 0
            let input = WheelDistance.points(pixel: 0, fixed: 0, lines: 1,
                minimumStep: profile.step, speed: profile.gain) * (1 + Double(level) / 5)
            if path == .scopedStep {
                let weight = tick == 0 ? 0 : exp(-0.05 / profile.response)
                previous = previous * weight + input * (1 - weight)
                emit(Int(previous.rounded()), at: tick)
            } else {
                let immediate = path == .scopedFrames ? 1 : 0
                emit(immediate, at: tick)
                let starting = motion.pending.isEmpty
                motion.add(ScrollVector(y: input - Double(immediate)))
                if starting { _ = motion.advance(seconds: 1 / 60, response: profile.response) }
            }
        }
        if tick >= final && motion.pending.isEmpty { break }
    }
    precondition(motion.pending.isEmpty && events > 0 && last >= final)
    if precise { precondition(total == count && events == count && last == final) }
    if hz == 60 && count == 1 && profile.name == "old" {
        precondition(total == (path == .scopedStep ? 91 : 73))
    }
    func ms(_ ticks: Int) -> Double { (Double(ticks) * 10000 / Double(hz)).rounded() / 10 }
    print("\(profile.name),\(path.rawValue),\(hz),\(count),\(precise ? "line" : "point"),\(total),\(events),\(ms(first)),\(ms(last-final))")
}
print("profile,delivery,hz,inputs,unit,total,events,first_ms,tail_ms")
for profile in profiles {
    for path in Delivery.allCases {
        for hz in [60, 120] { for count in [1, 5] { replay(profile, path, hz, count) } }
    }
}
SWIFT
} | swift -module-cache-path "${TMPDIR:-/tmp}/lenta-wheel-cache" -
