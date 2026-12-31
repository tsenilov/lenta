import AppKit
import Combine
import Darwin
import XCTest
@testable import Lenta

/// Opt-in process measurements. Requires a disposable user profile and a named pasteboard.
@MainActor final class PollMeasurements: XCTestCase {
    private func snapshot() throws -> rusage_info_v6 {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) { buffer in
            buffer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        guard status == 0 else { throw POSIXError(.EIO) }
        return info
    }

    private func report(_ fields: [String: Any]) throws {
        let bytes = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        print("LENTA_POLL " + String(decoding: bytes, as: UTF8.self))
    }

    func testActivePoll() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let mode = env["LENTA_POLL_MODE"], ["idle", "paused", "latency"].contains(mode),
              let home = env["CFFIXED_USER_HOME"], home != env["HOME"],
              URL(fileURLWithPath: home).lastPathComponent.hasPrefix("lenta-poll.") else {
            throw XCTSkip("Requires isolated poll fixture")
        }
        let onOpen = env["LENTA_POLL_OPEN"] == "1"
        let cold = onOpen || env["LENTA_POLL_COLD"] == "1"
        let rules = env["LENTA_POLL_RULES"] == "1"
        let label = env["LENTA_POLL_LABEL"] ?? "unknown"
        let count = try XCTUnwrap(Int(env["LENTA_POLL_COUNT"] ?? "0"))
        guard (5...1200).contains(count) else { throw POSIXError(.EINVAL) }
        let board = NSPasteboard.withUniqueName()
        let suite = "org.lenta.poll." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            board.releaseGlobally()
            prefs.removePersistentDomain(forName: suite)
        }
        let allowedRules = rules ? "org.lenta.synthetic.never-active" : ""
        prefs.set(allowedRules, forKey: "excludedApps")
        prefs.set(true, forKey: "excludedApps.explicit")
        prefs.set(true, forKey: "recordingEnabled")
        let fixture = URL(fileURLWithPath: home).appendingPathComponent("poll-" + UUID().uuidString)
        let model = AppModel(testDirectory: fixture, pasteboard: board, deviceID: "poll-fixture",
                             settingsDefaults: prefs, updateChannelEnabled: false)
        // The synthetic timer measures the options builder only. Never
        // install a global event tap or touch the general pasteboard.
        model.mouse.enabled = false
        model.start()
        defer { model.beginTermination(); model.mouse.stopForTermination() }
        XCTAssertFalse(model.paused)
        XCTAssertEqual(model.excludedApps, allowedRules)
        // Control for wakeups and energy attributable to the test host itself.
        if mode == "paused" {
            model.pauseRecording(until: nil)
            XCTAssertTrue(model.paused)
        }
        try await Task.sleep(for: .seconds(5))
        var fields: [String: Any] = ["mode": mode, "rules": rules, "label": label,
                                     "low_power": ProcessInfo.processInfo.isLowPowerModeEnabled]
        if mode != "latency" {
            var timebase = mach_timebase_info_data_t()
            guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom > 0 else { throw POSIXError(.EIO) }
            let simulate = env["LENTA_MOUSE_SNAPSHOT"] == "1"
            // A live input tap retains the previous options between health checks.
            // Model that lifetime equally for cached and uncached builds.
            var liveOptions: WheelInputTap.Options?
            var snapshotSeconds: TimeInterval = 0
            var ticks = 0
            let timer = simulate ? Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let start = ProcessInfo.processInfo.systemUptime
                    liveOptions = model.mouse.inputOptions(target: nil, healthCheck: ticks > 0)
                    snapshotSeconds += ProcessInfo.processInfo.systemUptime - start
                    ticks += 1
                }
            } : nil
            timer?.tolerance = 0.5
            defer { timer?.invalidate() }
            let center = NSWorkspace.shared.notificationCenter
            var switches = 0
            let observer = center.publisher(for: NSWorkspace.didActivateApplicationNotification)
                .sink { _ in switches += 1 }
            defer { observer.cancel() }
            let initialReads = model.idleForegroundReads
            let start = ProcessInfo.processInfo.systemUptime
            let before = try snapshot()
            try await Task.sleep(for: .seconds(count))
            let after = try snapshot()
            XCTAssertEqual(liveOptions != nil, ticks > 0)
            fields["snapshot_ms"] = snapshotSeconds * 1000
            fields["snapshot_count"] = ticks
            fields["snapshot_builds"] = model.mouse.inputSnapshotBuilds
            fields["workspace_reads"] = model.mouse.workspaceReads
            fields["idle_foreground_reads"] = model.idleForegroundReads - initialReads
            fields["activation_count"] = switches
            if mode == "paused" { XCTAssertEqual(initialReads, model.idleForegroundReads) }
            fields["seconds"] = ProcessInfo.processInfo.systemUptime - start
            let cpu = (after.ri_user_time - before.ri_user_time) + (after.ri_system_time - before.ri_system_time)
            fields["cpu_ms"] = Double(cpu) * Double(timebase.numer) / Double(timebase.denom) / 1e6
            fields["energy_mJ"] = Double(after.ri_energy_nj - before.ri_energy_nj) / 1e6
            fields["interrupt_wakeups"] = after.ri_interrupt_wkups - before.ri_interrupt_wkups
            fields["pkg_idle_wakeups"] = after.ri_pkg_idle_wkups - before.ri_pkg_idle_wkups
            let bytesPerMiB = 1_048_576.0
            fields["rss_start_MiB"] = Double(before.ri_resident_size) / bytesPerMiB
            fields["rss_end_MiB"] = Double(after.ri_resident_size) / bytesPerMiB
            fields["footprint_start_MiB"] = Double(before.ri_phys_footprint) / bytesPerMiB
            fields["footprint_end_MiB"] = Double(after.ri_phys_footprint) / bytesPerMiB
            XCTAssertTrue(model.library.visible.isEmpty)
        } else {
            // No activation, keyboard events or general clipboard access. An unstable
            // foreground invalidates this run rather than being counted as latency.
            guard let source = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                  !source.isEmpty, source != Bundle.main.bundleIdentifier else {
                throw XCTSkip("Requires a stable foreground application")
            }
            var activations = 0
            let watch = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
                .sink { _ in activations += 1 }
            defer { watch.cancel() }
            func write(_ text: String) throws {
                board.clearContents()
                guard board.setString(text, forType: .string) else { throw POSIXError(.EIO) }
            }
            if rules {
                model.excludedApps = source
                try await Task.sleep(for: .seconds(1))
                try write("blocked")
                try await Task.sleep(for: .seconds(1.2))
                model.excludedApps = allowedRules
                try await Task.sleep(for: .seconds(1.2))
                XCTAssertTrue(model.library.visible.isEmpty)
            }
            var samples: [Double] = []
            var expected = Set<String>()
            for i in 0..<count {
                let key = "poll-\(i)"
                var committed: TimeInterval?
                let watchCommit = model.$revision.dropFirst().sink { _ in
                    if committed == nil, model.library.visible.first?.content?.value.text == key {
                        committed = ProcessInfo.processInfo.systemUptime
                    }
                }
                defer { watchCommit.cancel() }
                try write(key)
                let written = ProcessInfo.processInfo.systemUptime
                if onOpen { model.refreshClipboardOnOpen() }
                // Rotate the write phase. The cold run also allows the six fast
                // ticks to expire before each synthetic copy.
                try await Task.sleep(for: .milliseconds(cold ? 2371 : 1027))
                guard activations == 0, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == source else {
                    XCTFail("Foreground changed, discard this run")
                    return
                }
                expected.insert(key)
                if let committed { samples.append((committed - written) * 1000) }
            }
            let texts = model.library.visible.compactMap { $0.content?.value.text }
            XCTAssertEqual(Set(texts), expected)
            XCTAssertEqual(model.library.visible.count, count)
            XCTAssertEqual(samples.count, count)
            fields["samples_ms"] = samples
            fields["on_open"] = onOpen
            fields["cold"] = cold
            fields["misses"] = count - samples.count
            if !samples.isEmpty {
                fields["p95_ms"] = samples.sorted()[Int(ceil(Double(samples.count) * 0.95)) - 1]
            }
        }
        await model.prepareForTermination()
        try report(fields)
    }
}
