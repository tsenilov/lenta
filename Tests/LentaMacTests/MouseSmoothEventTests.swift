import XCTest
import AppKit
import LentaCore
@testable import Lenta

final class MouseSmoothEventTests: XCTestCase {
    @MainActor func testLocalWheelRespectsProfileAndExclusionsWithoutStartingATap() throws {
        let suite = "org.lenta.qa.local." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = "org.example.lenta"
        defaults.set(true, forKey: "mouse.enabled")
        for reverse in [true, false] {
            defaults.set(reverse, forKey: "mouse.reverse")
            for profile in ApplicationWheelProfile.allCases {
                defaults.set([app: profile.rawValue], forKey: "mouse.applicationProfiles")
                let mouse = MouseScrollController(defaults: defaults)
                XCTAssertEqual(mouse.reversesLocalWheel(for: app), profile == .reverseOnly || (reverse && profile != .system))
            }
        }
        defaults.set([app: ApplicationWheelProfile.reverseOnly.rawValue], forKey: "mouse.applicationProfiles")
        defaults.set(app, forKey: "mouse.excluded")
        XCTAssertFalse(MouseScrollController(defaults: defaults).reversesLocalWheel(for: app))
    }

    @MainActor func testSleepingDisplaySuppressesHealthChecksAndWheelActivation() throws {
        let name = "Lenta.MouseSleep." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mouse = MouseScrollController(defaults: defaults)
        mouse.setDisplaySleeping(true)
        mouse.enabled = true
        mouse.reverse = true
        mouse.start()
        defer { mouse.stopForTermination() }
        XCTAssertTrue(mouse.hasWheelEffect)
        XCTAssertFalse(mouse.healthTimerActive)
        mouse.update()
        XCTAssertFalse(mouse.healthTimerActive)
        mouse.enabled = false
        mouse.setDisplaySleeping(false)
        XCTAssertFalse(mouse.healthTimerActive)
    }

    @MainActor func testHealthTimerStaysOffWithoutWheelEffects() throws {
        let name = "Lenta.MouseTimer.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mouse = MouseScrollController(defaults: defaults)
        mouse.reverse = false
        mouse.smooth = false
        mouse.applicationProfiles = ["example": .precise]
        mouse.enabled = true
        mouse.start()
        defer { mouse.stopForTermination() }
        XCTAssertFalse(mouse.healthTimerActive)
        mouse.applicationProfiles = ["example": .system]
        mouse.update()
        XCTAssertFalse(mouse.healthTimerActive)

        // Exercise the profile predicate without requesting any system tap.
        mouse.enabled = false
        mouse.applicationProfiles = ["example": .reverseOnly]
        XCTAssertTrue(mouse.hasWheelEffect)
        mouse.applicationProfiles = ["example": .balanced]
        XCTAssertTrue(mouse.hasWheelEffect)
        XCTAssertFalse(mouse.healthTimerActive)
    }

    @MainActor func testStableHealthChecksReuseSnapshotUntilContextOrSettingsChange() throws {
        let name = "Lenta.MouseSnapshot.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mouse = MouseScrollController(defaults: defaults)
        let app = NSRunningApplication.current
        let target = WheelInputTap.Target(application: app, pid: app.processIdentifier,
                                          bundleID: "test.canvas", canPostFrames: false)
        func snapshot(_ pid: Int32?, health: Bool = true) -> WheelInputTap.Options {
            mouse.inputOptions(target: target, healthCheck: health, frontPID: pid, applications: [])
        }
        for _ in 0..<30 {
            XCTAssertTrue(snapshot(target.pid).profile(for: target.pid).smooth)
        }
        XCTAssertEqual(mouse.inputSnapshotBuilds, 1)
        XCTAssertNil(snapshot(nil).frontPID)
        XCTAssertEqual(mouse.inputSnapshotBuilds, 2)
        _ = snapshot(nil, health: false)
        XCTAssertEqual(mouse.inputSnapshotBuilds, 3)
        mouse.applicationProfiles = [target.bundleID: .precise]
        XCTAssertFalse(snapshot(nil).profile(for: target.pid).smooth)
        mouse.excludedApps = target.bundleID
        XCTAssertTrue(snapshot(nil).excluded.contains(target.pid))
        mouse.stopForTermination()
        _ = snapshot(nil)
        XCTAssertEqual(mouse.inputSnapshotBuilds, 6)
        let granted = WheelInputTap.Target(application: app, pid: target.pid, bundleID: target.bundleID,
                                           canPostFrames: true)
        _ = mouse.inputOptions(target: granted, healthCheck: true, frontPID: nil, applications: [])
        XCTAssertEqual(mouse.inputSnapshotBuilds, 7)
        XCTAssertTrue(mouse.inputOptions(target: nil, healthCheck: true, frontPID: nil, applications: []).running.isEmpty)
        XCTAssertEqual(mouse.inputSnapshotBuilds, 8)
    }

    @MainActor func testWorkspaceChangeForcesNextHealthCheckToReadApplications() throws {
        let name = "Lenta.MouseWorkspace.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mouse = MouseScrollController(defaults: defaults)
        _ = mouse.inputOptions(target: nil)
        XCTAssertEqual(mouse.workspaceReads, 1)
        _ = mouse.inputOptions(target: nil, healthCheck: true)
        XCTAssertEqual(mouse.workspaceReads, 1)
        XCTAssertEqual(mouse.workspaceCacheHits, 1)
        mouse.invalidateWorkspaceSnapshot()
        _ = mouse.inputOptions(target: nil, healthCheck: true)
        XCTAssertEqual(mouse.workspaceCacheHits, 1)
        XCTAssertEqual(mouse.workspaceReads, 2)
        _ = mouse.inputOptions(target: nil)
        XCTAssertEqual(mouse.workspaceReads, 3)
        mouse.stopForTermination()
        _ = mouse.inputOptions(target: nil, healthCheck: true)
        XCTAssertEqual(mouse.workspaceReads, 4)
        mouse.stopForTermination()
    }

    @MainActor func testHealthChecksDetectHelperChangesWithoutActivation() throws {
        let name = "Lenta.MouseHelper.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mouse = MouseScrollController(defaults: defaults)
        let own = NSRunningApplication.current
        guard let helper = NSWorkspace.shared.runningApplications.first(where: {
            $0.processIdentifier > 0 && $0 != own && !$0.isTerminated && $0.activationPolicy == .regular
        }) else { throw XCTSkip("Needs another running application as a process identity") }
        func snapshot(_ apps: [NSRunningApplication]) -> WheelInputTap.Options {
            mouse.inputOptions(target: nil, healthCheck: true, frontPID: own.processIdentifier, applications: apps)
        }
        XCTAssertTrue(snapshot([own]).running.isEmpty)
        XCTAssertTrue(snapshot([own]).running.isEmpty)
        XCTAssertEqual(mouse.inputSnapshotBuilds, 1)
        let stable = [own, helper]
        for _ in 0..<30 {
            XCTAssertEqual(snapshot(stable).running, [helper.processIdentifier])
        }
        XCTAssertEqual(snapshot([helper, own]).applications[helper.processIdentifier], helper)
        XCTAssertEqual(mouse.inputSnapshotBuilds, 2)
        XCTAssertTrue(snapshot([own]).profiles.isEmpty)
        XCTAssertEqual(mouse.inputSnapshotBuilds, 3)
    }

    @MainActor func testSessionUsesTapDefaultOnlyWhenItMatchesTheEffectiveProfile() throws {
        let name = "Lenta.MouseInherited.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mouse = MouseScrollController(defaults: defaults)
        let own = NSRunningApplication.current
        guard let helper = NSWorkspace.shared.runningApplications.first(where: {
            $0 != own && $0.processIdentifier > 0 && !$0.isTerminated && $0.bundleIdentifier?.isEmpty == false
        }), let bundle = helper.bundleIdentifier else { throw XCTSkip("Needs another bundled process") }
        let pid = helper.processIdentifier
        func snapshot() -> WheelInputTap.Options {
            let options = mouse.inputOptions(target: nil, healthCheck: true,
                                             frontPID: own.processIdentifier, applications: [own, helper])
            XCTAssertEqual(options.running, [pid])
            XCTAssertEqual(options.applications[pid], helper)
            XCTAssertEqual(options.profile(for: pid), mouse.effectiveWheelProfile(for: bundle))
            return options
        }

        mouse.speed = 2
        XCTAssertTrue(snapshot().profiles.isEmpty)
        mouse.excludedApps = bundle.uppercased()
        let excluded = snapshot()
        XCTAssertEqual(excluded.excluded, [pid])
        XCTAssertTrue(excluded.profiles.isEmpty)
        mouse.excludedApps = ""
        mouse.acceleratesSeries = true
        XCTAssertTrue(snapshot().profile(for: pid).acceleratesSeries)
        mouse.temporarilyPrecise = true
        XCTAssertFalse(snapshot().profile(for: pid).smooth)
        mouse.temporarilyPrecise = false
        mouse.acceleratesSeries = false
        for profile in ApplicationWheelProfile.allCases {
            mouse.applicationProfiles = [bundle: profile]
            XCTAssertTrue(snapshot().excluded.isEmpty)
        }
        mouse.applicationProfiles = [:]
        XCTAssertTrue(snapshot().profiles.isEmpty)
    }

    func testIsolatedStepAt60HzWithAndWithoutSynchronousFirstPixel() {
        for (distance, duration, legacy, scoped, single) in [
            (90.72, 4.35, [73, 23], [73, 24], 91),
            (22.0, 1.75, [12, 5], [11, 5], 22),
            (24.0, 2.0, [13, 5], [13, 6], 24)
        ] {
            XCTAssertEqual(Int(distance.rounded()), single)
            for first in 0...1 {
                var motion = ScrollMotion()
                motion.add(ScrollVector(y: distance - Double(first)))
                var points = first, events = first
                var fraction = 0.0
                for _ in 0..<120 where !motion.pending.isEmpty {
                    fraction += motion.advance(seconds: 1.0 / 60, response: WheelTuning.response(forDuration: duration)).y
                    let step = Int(fraction)
                    fraction -= Double(step)
                    if step != 0 { events += 1; points += step }
                }
                XCTAssertTrue(motion.pending.isEmpty)
                XCTAssertEqual([points, events], first == 0 ? legacy : scoped)
            }
        }
    }

    @MainActor func testNewDefaultsPreserveExistingTuples() throws {
        let name = "Lenta.MouseDefaults.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var mouse: MouseScrollController? = MouseScrollController(defaults: defaults)
        XCTAssertEqual(mouse?.selectedPreset, .balanced)
        XCTAssertEqual(mouse?.duration ?? 0, 2, accuracy: 0.006)
        XCTAssertEqual(mouse?.speed, 1)
        XCTAssertEqual(mouse?.minimumStep, 24)
        XCTAssertFalse(mouse?.enabled ?? true)
        mouse = nil
        defaults.removePersistentDomain(forName: name)
        let previousResponse = WheelTuning.response(forDuration: 4.35)
        defaults.set(previousResponse, forKey: "mouse.response")
        defaults.set(2.70, forKey: "mouse.speed")
        defaults.set(33.6, forKey: "mouse.minimumStep")
        mouse = MouseScrollController(defaults: defaults)
        XCTAssertEqual(mouse?.response, previousResponse)
        XCTAssertEqual(mouse?.speed, 2.70)
        XCTAssertEqual(mouse?.minimumStep, 33.6)
        mouse = nil
        defaults.removePersistentDomain(forName: name)
        defaults.set(0.08, forKey: "mouse.response")
        defaults.set(1, forKey: "mouse.speed")
        defaults.set(32, forKey: "mouse.minimumStep")
        mouse = MouseScrollController(defaults: defaults)
        XCTAssertEqual(mouse?.speed, 1)
        XCTAssertEqual(mouse?.response, 0.08)
        XCTAssertEqual(mouse?.minimumStep, 32)
        mouse = nil
        defaults.removePersistentDomain(forName: name)
        defaults.set(0.12, forKey: "mouse.response")
        defaults.set(1.5, forKey: "mouse.speed")
        defaults.set(40, forKey: "mouse.minimumStep")
        mouse = MouseScrollController(defaults: defaults)
        XCTAssertEqual(mouse?.response, 0.12)
        XCTAssertEqual(mouse?.speed, 1.5)
        XCTAssertEqual(mouse?.minimumStep, 40)
    }

    @MainActor func testPriorProfileSurvivesUpgradeAndResetKeepsExclusions() throws {
        let name = "Lenta.MouseDefaults.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let previousResponse = WheelTuning.response(forDuration: 3.9)
        defaults.set(1, forKey: "mouse.tuningVersion")
        defaults.set(previousResponse, forKey: "mouse.response")
        defaults.set(3, forKey: "mouse.speed")
        defaults.set(35, forKey: "mouse.minimumStep")
        defaults.set(false, forKey: "mouse.reverse")
        defaults.set(false, forKey: "mouse.smooth")
        defaults.set("Com.Example.Editor", forKey: "mouse.excluded")
        let mouse = MouseScrollController(defaults: defaults)
        XCTAssertEqual(mouse.response, previousResponse)
        XCTAssertEqual(mouse.speed, 3)
        XCTAssertEqual(mouse.minimumStep, 35)
        XCTAssertFalse(mouse.reverse)
        XCTAssertFalse(mouse.smooth)
        XCTAssertTrue(mouse.excludesWheel(for: "com.example.editor"))

        mouse.response = previousResponse
        mouse.speed = 3
        mouse.minimumStep = 35
        XCTAssertEqual(MouseScrollController(defaults: defaults).speed, 3)
        defaults.set(1, forKey: "mouse.tuningVersion")
        mouse.speed = 2.9
        let customized = MouseScrollController(defaults: defaults)
        XCTAssertEqual(customized.response, previousResponse)
        XCTAssertEqual(customized.speed, 2.9)
        XCTAssertEqual(customized.minimumStep, 35)

        customized.restoreWheelDefaults()
        XCTAssertTrue(customized.reverse)
        XCTAssertTrue(customized.smooth)
        XCTAssertFalse(customized.enabled)
        XCTAssertEqual(customized.excludedApps, "Com.Example.Editor")
        XCTAssertTrue(customized.excludesWheel(for: "com.example.editor"))
        XCTAssertEqual(customized.selectedPreset, .balanced)
        customized.excludedApps = " com.example.Reader \n"
        XCTAssertFalse(customized.excludesWheel(for: "com.example.editor"))
        XCTAssertTrue(customized.excludesWheel(for: "COM.EXAMPLE.READER"))
    }

    @MainActor func testPreciseAndApplicationProfilesRespectExistingSettings() throws {
        let name = "Lenta.MouseProfiles.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let mouse = MouseScrollController(defaults: defaults)
        mouse.applyPreset(.fast)
        mouse.applicationProfiles = ["com.example.canvas": .precise, "com.example.sheet": .system, "com.example.other": .reverseOnly]
        XCTAssertTrue(mouse.effectiveWheelProfile(for: nil).acceleratesSeries)
        let precise = mouse.effectiveWheelProfile(for: "com.example.canvas")
        XCTAssertFalse(precise.smooth)
        XCTAssertTrue(precise.reverse)
        XCTAssertFalse(precise.acceleratesSeries)
        XCTAssertFalse(mouse.effectiveWheelProfile(for: "com.example.sheet").reverse)
        XCTAssertFalse(mouse.effectiveWheelProfile(for: "com.example.sheet").smooth)
        XCTAssertFalse(mouse.effectiveWheelProfile(for: "com.example.other").smooth)
        mouse.temporarilyPrecise = true
        XCTAssertFalse(mouse.effectiveWheelProfile(for: nil).smooth)
        XCTAssertFalse(mouse.effectiveWheelProfile(for: "com.example.sheet").reverse)
        XCTAssertEqual(mouse.selectedPreset, .fast)
        let reopened = MouseScrollController(defaults: defaults)
        XCTAssertFalse(reopened.temporarilyPrecise)
        XCTAssertEqual(reopened.selectedPreset, .fast)
        XCTAssertEqual(reopened.applicationProfiles, mouse.applicationProfiles)
    }

    @MainActor func testSettingsBackupsAcceptEveryVisibleWheelDuration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: .withUniqueName(), deviceID: "wheel-backup-test")
        for duration in [0.1, 4.35, 5.0] {
            model.mouse.duration = duration
            let snapshot = SettingsSnapshot(model: model)
            let restored = try SettingsSnapshot.decode(snapshot.data())
            XCTAssertEqual(restored.mouseResponse, model.mouse.response)
        }
    }

    @MainActor func testAppKitReceivesTheQuantizedReferenceCurve() throws {
        let template = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        var motion = ScrollMotion()
        motion.add(ScrollVector(y: 90.72))
        let finalFrame = Int(ceil(log(1 / (90.72 * 0.085)) / log(0.915)))
        for frame in 0..<50 {
            let delta = motion.advance(seconds: 1.0/60, response: WheelTuning.response)
            let event = try XCTUnwrap(MouseScrollController.makeSmoothEvent(from: template, x: 0, y: Int32(delta.y)))
            let native = try XCTUnwrap(NSEvent(cgEvent: event))
            let reference = frame <= finalFrame
                ? 90.72 * 0.085 * 0.23 * (pow(0.915, Double(frame)) - pow(0.77, Double(frame))) / 0.145 : 0
            XCTAssertEqual(native.scrollingDeltaY, Double(Int32(reference)), "Native frame \(frame)")
        }
    }

    @MainActor func testWindowOrModifierChangeSeparatesWheelBursts() throws {
        typealias Context = MouseScrollController.WheelContext
        let start = Context(window: 77, flags: [], location: .zero)
        XCTAssertTrue(start.matches(Context(window: 77, flags: [], location: CGPoint(x: 2, y: 1))))
        XCTAssertFalse(start.matches(Context(window: 78, flags: [], location: .zero)))
        XCTAssertFalse(start.matches(Context(window: 77, flags: .maskShift, location: .zero)))
        XCTAssertTrue(start.matches(Context(window: 77, flags: [], location: CGPoint(x: 80, y: 0))), "Pointer drift inside the same annotated window keeps the burst")
        XCTAssertFalse(Context(window: 0, flags: [], location: .zero).matches(Context(window: 0, flags: [], location: CGPoint(x: 8, y: 0))))
    }
    @MainActor func testSmoothFramePreservesWindowTargetAndUsesPreciseWheelInsteadOfGesture() throws {
        let original = try XCTUnwrap(CGEvent(scrollWheelEvent2Source:nil,units:.line,wheelCount:2,wheel1:6,wheel2:2,wheel3:0))
        original.setIntegerValueField(.eventTargetUnixProcessID,value:1234)
        original.flags = .maskShift; original.location = CGPoint(x:280,y:340)
        let frame = try XCTUnwrap(MouseScrollController.makeSmoothEvent(from:original,x:2,y:-7))
        XCTAssertEqual(frame.getIntegerValueField(.eventTargetUnixProcessID),1234)
        // WindowServer supplies these fields. Quartz can ignore attempts to set them on synthetic wheel events.
        for field: CGEventField in [.mouseEventWindowUnderMousePointer, .mouseEventWindowUnderMousePointerThatCanHandleThisEvent] {
            XCTAssertEqual(frame.getIntegerValueField(field), original.getIntegerValueField(field))
        }
        XCTAssertEqual(frame.location,original.location); XCTAssertEqual(frame.flags,original.flags)
        XCTAssertEqual(frame.getDoubleValueField(.scrollWheelEventPointDeltaAxis1),-7,accuracy:0.001)
        XCTAssertEqual(frame.getDoubleValueField(.scrollWheelEventPointDeltaAxis2),2,accuracy:0.001)
        XCTAssertEqual(frame.getIntegerValueField(.scrollWheelEventIsContinuous),1)
        XCTAssertEqual(frame.getIntegerValueField(.scrollWheelEventScrollPhase),0)
        XCTAssertEqual(frame.getIntegerValueField(.scrollWheelEventMomentumPhase),0)
        XCTAssertNotEqual(frame.getIntegerValueField(.eventSourceUserData),original.getIntegerValueField(.eventSourceUserData))
        XCTAssertEqual(original.getIntegerValueField(.scrollWheelEventDeltaAxis1),6,"Generating a frame does not mutate the captured template")
        let native = try XCTUnwrap(NSEvent(cgEvent:frame))
        XCTAssertTrue(native.hasPreciseScrollingDeltas)
        XCTAssertEqual(native.scrollingDeltaY,-7,accuracy:0.001)
    }
}
