import XCTest
@testable import LentaCore

final class ScrollResponseTests: XCTestCase {
    func testDefaultWheelDistanceAndDisplayFramesMatchDefaultProfile() {
        XCTAssertEqual(WheelTuning.duration, 4.35)
        XCTAssertEqual(WheelTuning.speed, 2.7)
        XCTAssertEqual(WheelTuning.minimumStep, 33.6)
        XCTAssertEqual(1 - exp(-1 / (60 * WheelTuning.response)), 0.085, accuracy: 0.000001)
        // Closed-form reference response, including the delayed filter output
        // and the final callback whose raw step is within one point.
        let distance = WheelDistance.points(pixel: 1, fixed: 1, lines: 1)
        XCTAssertEqual(distance, 90.72, accuracy: 0.000001)
        let finalFrame = Int(ceil(log(1 / (distance * 0.085)) / log(0.915)))
        for frameRate in [60.0] {
            var motion = ScrollMotion()
            motion.add(ScrollVector(y: distance))
            for frame in 0..<50 {
                let expected = frame <= finalFrame
                    ? distance * 0.085 * 0.23 * (pow(0.915, Double(frame)) - pow(0.77, Double(frame))) / (0.915 - 0.77) : 0
                let delta = motion.advance(seconds: 1 / frameRate, response: WheelTuning.response)
                XCTAssertEqual(delta.y, expected, accuracy: 0.000001, "Frame \(frame) at \(frameRate) Hz")
                XCTAssertEqual(delta.x, 0)
            }
            XCTAssertTrue(motion.pending.isEmpty)
        }
    }

    func testRepeatedInputAddsTheReferenceResponseAndReversalStopsOldTail() {
        var motion = ScrollMotion()
        motion.add(ScrollVector(x: -105, y: 105))
        func impulse(_ age: Int) -> Double {
            guard age >= 0 else { return 0 }
            return 105 * 0.085 * 0.23 * (pow(0.915, Double(age)) - pow(0.77, Double(age))) / 0.145
        }
        for frame in 0..<16 {
            if frame == 4 { motion.add(ScrollVector(x: -105, y: 105)) }
            let expected = impulse(frame) + impulse(frame - 4)
            let delta = motion.advance(seconds: 1.0/60, response: WheelTuning.response)
            XCTAssertEqual(delta.y, expected, accuracy: 0.000001)
            XCTAssertEqual(delta.x, -delta.y, accuracy: 0.000001)
        }
        motion.add(ScrollVector(y: -105))
        let first = motion.advance(seconds: 1.0/60, response: WheelTuning.response)
        XCTAssertEqual(first.y, 0)
        // Reversing Y leaves both horizontal impulses on their original curves.
        XCTAssertEqual(first.x, -(impulse(16) + impulse(12)), accuracy: 0.000001)
        XCTAssertLessThan(motion.advance(seconds: 1.0/60, response: WheelTuning.response).y, 0)
        motion.reset()
        XCTAssertTrue(motion.advance(seconds: 1.0/60, response: WheelTuning.response).isEmpty)
    }

    func testInvalidInputAndTuningRemainFiniteAndMotionEventuallyStops() {
        var motion = ScrollMotion()
        motion.add(ScrollVector(y: .nan))
        XCTAssertTrue(motion.pending.isEmpty)
        motion.add(ScrollVector(y: .greatestFiniteMagnitude))
        for _ in 0..<400 {
            let delta = motion.advance(seconds: 1.0/120, response: .nan)
            XCTAssertTrue(delta.y.isFinite)
            XCTAssertGreaterThanOrEqual(delta.y, 0)
            XCTAssertLessThanOrEqual(abs(motion.pending.y), 8000)
        }
        XCTAssertTrue(motion.pending.isEmpty)
        XCTAssertTrue(motion.advance(seconds: .nan, response: .nan).isEmpty)
    }

    func testWheelUsesReferenceUnitsWithoutDoubleCountingOrInventingAnAxis() {
        XCTAssertEqual(WheelDistance.points(pixel: 80, fixed: 8, lines: 8), 216)
        XCTAssertEqual(WheelDistance.points(pixel: 0, fixed: -0.75, lines: -1, minimumStep: 0, speed: 1), -0.75)
        XCTAssertEqual(WheelDistance.points(pixel: 0, fixed: 0, lines: 1), 90.72, accuracy: 0.000001)
        XCTAssertEqual(WheelDistance.points(pixel: 0, fixed: 0, lines: 1, minimumStep: 0, speed: 1), 1)
        XCTAssertEqual(WheelDistance.points(pixel: 20, fixed: 0, lines: 0, speed: 2), 67.2)
        XCTAssertEqual(WheelDistance.points(pixel: 0, fixed: 0, lines: 0), 0)
        XCTAssertEqual(WheelDistance.points(pixel: .nan, fixed: .infinity, lines: 2, minimumStep: .nan, speed: .nan), 90.72, accuracy: 0.000001)
        XCTAssertEqual(WheelDistance.points(pixel: .greatestFiniteMagnitude, fixed: 0, lines: 0, speed: 4), 8000)
    }

    func testVisibleDurationRoundTripsAndSupportsBothTuningProfiles() {
        for value in [0.1, 3.9, 4.35, 5] {
            XCTAssertEqual(WheelTuning.duration(forResponse: WheelTuning.response(forDuration: value)), value, accuracy: 0.006)
        }
        XCTAssertEqual(1 - exp(-1 / (60 * WheelTuning.response(forDuration: 4.35))), 0.085, accuracy: 0.000001)
    }
    func testElapsedTimeMatchesAcrossRefreshRatesBeforeTheStoppingThreshold() {
        func response(_ periods: [Double]) -> (Double, ScrollVector) {
            var motion = ScrollMotion(); motion.add(ScrollVector(y: 420))
            var distance = 0.0
            for period in periods { distance += motion.advance(seconds: period, response: WheelTuning.response).y }
            return (distance, motion.pending)
        }
        let sixty = response(Array(repeating: 1.0 / 60, count: 12))
        let oneTwenty = response(Array(repeating: 1.0 / 120, count: 24))
        let variable = response([1.0 / 120, 3.0 / 120, 1.0 / 30, 1.0 / 60, 1.0 / 60, 1.0 / 20, 1.0 / 20])
        XCTAssertEqual(sixty.0, oneTwenty.0, accuracy: 0.000001)
        XCTAssertEqual(sixty.1.y, oneTwenty.1.y, accuracy: 0.000001)
        XCTAssertEqual(sixty.0, variable.0, accuracy: 0.000001)
        XCTAssertEqual(sixty.1.y, variable.1.y, accuracy: 0.000001)
    }
    func testExtremeElapsedTimesStayFiniteAndComplete() {
        for elapsed in [0.000001, 1.0 / 144, 0.1, 10000.0] {
            var motion = ScrollMotion(); motion.add(ScrollVector(y: 8000))
            let delta = motion.advance(seconds: elapsed, response: WheelTuning.response)
            XCTAssertTrue(delta.y.isFinite); XCTAssertTrue(motion.pending.y.isFinite)
            XCTAssertGreaterThanOrEqual(delta.y, 0)
        }
    }

    func testCompleteImpulseHasTheSameDistanceAndDurationAtEveryRefreshRate() {
        var referenceDistance: Double?
        for rate in [60.0, 90.0, 120.0, 144.0, 165.0, 240.0] {
            var motion = ScrollMotion(); motion.add(ScrollVector(y: 90.72))
            _ = motion.advance(seconds: 1.0 / 60, response: WheelTuning.response)
            var total = 0.0, callbacks = 0
            while !motion.pending.isEmpty && callbacks < 500 {
                let delta = motion.advance(seconds: 1 / rate, response: WheelTuning.response)
                XCTAssertGreaterThanOrEqual(delta.y, 0)
                total += delta.y; callbacks += 1
            }
            XCTAssertTrue(motion.pending.isEmpty)
            if let referenceDistance { XCTAssertEqual(total, referenceDistance, accuracy: 0.000001) }
            else { referenceDistance = total }
            XCTAssertGreaterThanOrEqual(Double(callbacks) / rate, 23.0 / 60 - 0.000001)
            XCTAssertLessThanOrEqual(Double(callbacks) / rate, 23.0 / 60 + 1 / rate + 0.000001)
        }
    }

}
