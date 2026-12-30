import AppKit
import Combine
import Darwin
import XCTest
@testable import Lenta

/// Opt-in hot-loop microbenchmark. Reports only main-thread CPU, never app details.
@MainActor final class ForegroundCostTests: XCTestCase {
    // Make each invocation observable, including in an optimized control closure.
    // Charge the same opaque increment to every probe and both controls.
    @_optimize(none)
    @inline(never)
    private static func recordCall(_ counter: inout Int) -> Bool {
        counter &+= 1
        return counter > 0
    }

    @inline(never)
    private func batch(_ count: Int, _ probe: (inout Int) -> Bool) -> Double? {
        var completed = 0
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for _ in 0..<count {
            if !probe(&completed) { return nil }
        }
        let end = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        guard completed == count, end > start else { return nil }
        return Double(end - start) / Double(completed)
    }

    func testStableForegroundCPU() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["LENTA_FOREGROUND_BENCHMARK"] == "1",
              let home = env["CFFIXED_USER_HOME"], home != env["HOME"],
              URL(fileURLWithPath: home).lastPathComponent.hasPrefix("lenta-foreground."),
              FileManager.default.fileExists(atPath: home) else {
            throw XCTSkip("Requires isolated foreground fixture")
        }
        let workspace = NSWorkspace.shared
        let center = workspace.notificationCenter
        var changed = false
        let observer = center.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .merge(with: center.publisher(for: NSWorkspace.didDeactivateApplicationNotification))
            .receive(on: DispatchQueue.main)
            .sink { _ in changed = true }
        defer { observer.cancel() }
        guard let app = workspace.frontmostApplication, app.isActive, !app.isTerminated,
              app.bundleIdentifier?.isEmpty == false else {
            throw XCTSkip("Requires a stable foreground application")
        }

        var gate = ClipboardSourceGate()
        let probes: [(name: String, run: (inout Int) -> Bool)] = [
            ("frontmost", { counter in workspace.frontmostApplication != nil && Self.recordCall(&counter) }),
            ("frontmost_bundle", { counter in workspace.frontmostApplication?.bundleIdentifier != nil && Self.recordCall(&counter) }),
            ("cached_flags", { counter in !app.isTerminated && app.isActive && Self.recordCall(&counter) }),
            ("source_gate", { counter in
                gate.sampleIdle(workspace.frontmostApplication?.bundleIdentifier)
                return Self.recordCall(&counter)
            })
        ]
        let control: (inout Int) -> Bool = { counter in Self.recordCall(&counter) }
        let calls = 4096
        let rounds = 8
        var samples = [String: [Double]]()
        var rawBatches = [String: [[String: Double]]]()
        // Rotate order, discard the first round and bracket every probe with controls.
        for round in 0...rounds {
            for offset in probes.indices {
                let probe = probes[(round + offset) % probes.count]
                gate = ClipboardSourceGate()
                gate.sampleIdle(workspace.frontmostApplication?.bundleIdentifier)
                guard let before = batch(calls, control),
                      let raw = batch(calls, probe.run),
                      let after = batch(calls, control),
                      gate.idleReads == (probe.name == "source_gate" ? calls + 1 : 1) else {
                    XCTFail("Incomplete batch, unstable sample, unexpected read count or unavailable CPU clock. Discard this run.")
                    return
                }
                // Yield for activation notifications, including a switch away and back.
                try await Task.sleep(for: .milliseconds(50))
                guard !changed, app.isActive, !app.isTerminated,
                      workspace.frontmostApplication == app else {
                    XCTFail("Foreground changed, discard this run")
                    return
                }
                if round > 0 {
                    rawBatches[probe.name, default: []].append([
                        "control_before": before, "raw": raw, "control_after": after
                    ])
                    let overhead = (before + after) / 2
                    samples["control", default: []].append(overhead)
                    // Preserve negative noise near the timer's resolution.
                    samples[probe.name, default: []].append(raw - overhead)
                }
            }
        }
        let medians = samples.mapValues { values in
            let sorted = values.sorted()
            let mid = sorted.count / 2
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        let fields: [String: Any] = ["calls_per_batch": calls, "rounds": rounds,
                                     "raw_batches_cpu_ns_per_call": rawBatches,
                                     "median_cpu_ns_per_call": medians, "cpu_ns_per_call": samples]
        let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        print("LENTA_FOREGROUND " + String(decoding: data, as: UTF8.self))
        fflush(stdout)
    }
}
