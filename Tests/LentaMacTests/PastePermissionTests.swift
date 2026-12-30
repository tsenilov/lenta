import XCTest
import ApplicationServices
import LentaCore
@testable import Lenta

final class PastePermissionTests: XCTestCase {
    @MainActor func testGlobalAccessIsLiveWithoutTargetAndIndependentOfAppGrant() throws {
        var global = false, posting = true, openings = 0
        let permission = PastePermission(scoped: true, authorize: { _, prompt in
            XCTAssertFalse(prompt)
            return true
        }, allApplications: { global }, preflight: { posting }, showSettings: { openings += 1 })
        XCTAssertFalse(permission.snapshot.accessibility)
        XCTAssertEqual(openings, 0)
        permission.openSettings()
        XCTAssertEqual(openings, 1)
        XCTAssertFalse(permission.snapshot.accessibility)
        global = true
        permission.refresh()
        XCTAssertNil(permission.target)
        XCTAssertTrue(PasteEventPoster.canPostShortcut(permission.snapshot))
        posting = false
        permission.refresh()
        XCTAssertTrue(permission.snapshot.accessibility)
        XCTAssertFalse(PasteEventPoster.canPostShortcut(permission.snapshot))
        permission.select(try XCTUnwrap(PastePermission.Target(bundleID: "test.editor", name: nil)))
        global = false
        posting = true
        permission.refresh()
        XCTAssertTrue(permission.allowed)
        XCTAssertFalse(permission.snapshot.accessibility)
        XCTAssertFalse(PasteEventPoster.canPostShortcut(permission.snapshot))
        XCTAssertEqual(openings, 1)
    }

    @MainActor func testSelectedGrantQuietsSettingsWithoutAuthorizingAnotherTarget() throws {
        var granted = true
        let permission = PastePermission(scoped: true, authorize: { id, prompt in
            XCTAssertFalse(prompt)
            return granted && id == "test.editor"
        }, allApplications: { false }, preflight: { false })
        let editor = try XCTUnwrap(PastePermission.Target(bundleID: "test.editor", name: nil))
        let other = try XCTUnwrap(PastePermission.Target(bundleID: "test.other", name: nil))
        XCTAssertFalse(permission.settingsReady)
        permission.select(editor)
        XCTAssertTrue(permission.selectedAppGranted)
        XCTAssertTrue(permission.settingsReady)
        XCTAssertTrue(permission.needsApplicationChoice)
        XCTAssertFalse(PasteEventPoster.canPostShortcut(permission.snapshot))
        XCTAssertFalse(permission.canPaste(to: other))
        granted = false
        XCTAssertFalse(permission.canPaste(to: editor))
        permission.refresh()
        XCTAssertFalse(permission.settingsReady)
        XCTAssertFalse(permission.selectedAppGranted)
        XCTAssertTrue(permission.targetDenied)
    }

    @MainActor func testApplicationChoiceFollowsGlobalAndSpecificPermissionChanges() throws {
        var global = true, posting = true, authorized = true
        let permission = PastePermission(scoped: true, authorize: { _, prompt in
            XCTAssertFalse(prompt)
            return authorized
        }, allApplications: { global }, preflight: { posting })
        permission.refresh()
        XCTAssertFalse(permission.needsApplicationChoice)
        permission.select(try XCTUnwrap(PastePermission.Target(bundleID: "test.editor", name: nil)))
        XCTAssertFalse(permission.needsApplicationChoice)
        XCTAssertFalse(permission.targetDenied)
        authorized = false
        permission.refresh()
        XCTAssertTrue(permission.targetDenied)
        XCTAssertTrue(permission.needsApplicationChoice)
        authorized = true
        posting = false
        permission.refresh()
        XCTAssertTrue(permission.needsApplicationChoice)
        global = false
        posting = true
        permission.refresh()
        XCTAssertTrue(permission.needsApplicationChoice)
        global = true
        permission.refresh()
        XCTAssertFalse(permission.needsApplicationChoice)
    }

    @MainActor func testManualPasteNoticeDistinguishesDenialFocusTimeoutAndUnconfirmedAction() {
        let denial = ManualPasteNotice.message(for: .permissionRequired, destination: "Editor")
        let timeout = ManualPasteNotice.message(for: .timedOut, destination: "Editor")
        let uncertain = ManualPasteNotice.message(for: .eventFailed, destination: "Editor")
        XCTAssertTrue(denial.contains("Editor"))
        XCTAssertNotEqual(denial, timeout)
        XCTAssertNotEqual(uncertain, timeout)
        XCTAssertFalse(uncertain.contains("⌘V"))
    }

    @MainActor func testScopedGrantOnlyAppliesToItsTargetAndNeverAppearsInDiagnostics() throws {
        let editor = try XCTUnwrap(PastePermission.Target(bundleID: "test.authorized", name: "Private Editor"))
        let browser = try XCTUnwrap(PastePermission.Target(bundleID: "test.denied", name: "Private Browser"))
        var editorAllowed = true
        let permission = PastePermission(scoped: true, authorize: { id, prompt in
            XCTAssertFalse(prompt)
            return editorAllowed && id == editor.bundleID
        }, accessibility: { XCTFail("No untargeted AX check"); return true }, preflight: { true })
        XCTAssertFalse(permission.allowed, "Event posting alone cannot authorize an unknown app")
        permission.select(editor)
        XCTAssertTrue(permission.allowed)
        XCTAssertTrue(permission.canPaste(to: editor))
        XCTAssertFalse(permission.canPaste(to: browser))
        XCTAssertFalse(permission.canPaste(to: nil))
        XCTAssertFalse(permission.diagnosticText.contains(editor.bundleID))
        XCTAssertFalse(permission.diagnosticText.contains(editor.name))
        editorAllowed = false
        XCTAssertFalse(permission.canPaste(to: editor))
        XCTAssertFalse(permission.refresh())
        permission.setTarget(nil)
        XCTAssertNil(permission.target)
    }

    @MainActor func testScopedPermissionPromptsOnlyForChosenAppAndCannotResetOtherGrants() async throws {
        let editor = try XCTUnwrap(PastePermission.Target(bundleID: "test.editor", name: nil))
        var grants = Set<String>(), prompts: [String] = []
        var opened = 0
        let permission = PastePermission(scoped: true, authorize: { id, prompt in
            if prompt { prompts.append(id); return true }
            return grants.contains(id)
        }, preflight: { false }, request: {
            XCTFail("No untargeted request"); return false
        }, showSettings: { opened += 1 }, freshProbe: {
            XCTFail("A fresh process cannot diagnose a scoped grant"); return nil
        }, resetPermission: {
            XCTFail("Other target grants must be preserved"); return -1
        })
        permission.requestAccess()
        XCTAssertTrue(prompts.isEmpty)
        permission.select(editor)
        await permission.checkAgain(force: true)
        await permission.resetAccess()
        XCTAssertTrue(prompts.isEmpty)
        permission.requestAccess()
        XCTAssertEqual(prompts, [editor.bundleID])
        XCTAssertEqual(opened, 1)
        XCTAssertFalse(permission.allowed, "An asynchronous prompt is not a grant")
        grants.insert(editor.bundleID)
        await permission.checkAgain(force: true)
        XCTAssertTrue(permission.allowed)
        XCTAssertFalse(permission.restartNeeded)
        permission.requestAccess()
        XCTAssertEqual(prompts.count, 1)
        XCTAssertEqual(opened, 1)
    }

    @MainActor func testRevocationWhileWaitingForTargetPreventsAnyCommand() async throws {
        let editor = try XCTUnwrap(PastePermission.Target(bundleID: "test.editor", name: nil))
        var allowed = true
        let permission = PastePermission(scoped: true, authorize: { _, _ in allowed }, preflight: { true })
        let delivery = PasteDelivery(trusted: { permission.canPaste(to: editor) }, frontmost: { 42 },
                                     keysHeld: { false }, activate: { _ in XCTFail() },
                                     post: { _ in XCTFail(); return true }, pause: { allowed = false })
        let result = await delivery.deliver(to: 42)
        XCTAssertEqual(result, .permissionRequired)
    }

    @MainActor func testCancelledMenuLookupCannotReportSuccessOrShowFailure() async {
        let delivery = PasteDelivery(trusted: { true }, frontmost: { 42 }, keysHeld: { false },
                                     activate: { _ in XCTFail() }, post: { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return false
        }, pause: {})
        let task = Task { await delivery.deliver(to: 42) }
        let result = await task.value
        XCTAssertEqual(result, .cancelled)
    }

    func testInvalidOrBroadTargetCannotBeSelected() {
        for id in ["", " ", "app://something", "test editor"] {
            XCTAssertNil(PastePermission.Target(bundleID: id, name: nil))
        }
        if #available(macOS 27.3, *) {
            XCTAssertNil(PastePermission.Target(bundleID: kAXTrustedCheckTargetAllApplications as String, name: nil))
        }
    }

    func testScopedAccessUsesOnlyPlainPasteCommandAndNeverAssumesKeyboardControl() {
        XCTAssertFalse(PasteEventPoster.canPostShortcut(.init(accessibility: true, eventPosting: false)))
        XCTAssertFalse(PasteEventPoster.canPostShortcut(.init(accessibility: false, eventPosting: true)))
        XCTAssertTrue(PasteEventPoster.canPostShortcut(.init(accessibility: true, eventPosting: true)))
        let matches = PasteEventPoster.matchesPasteShortcut
        XCTAssertTrue(matches("v", nil, 0))
        XCTAssertTrue(matches("V", 9, 0))
        XCTAssertTrue(matches(nil, 9, 0))
        XCTAssertFalse(matches("X", 9, 0))
        XCTAssertFalse(matches(nil, nil, 0))
        for modifier in [nil, 1, 2, 4, 8, 3] {
            XCTAssertFalse(matches("V", 9, modifier))
        }
    }

    @MainActor func testAccessResetDiscardsLatePositiveFreshProbe() async throws {
        let probeStarted = expectation(description: "The pre-reset check is in flight")
        var finishProbe: CheckedContinuation<PastePermission.Snapshot?, Never>?
        let permission = PastePermission(scoped: false, accessibility: { false }, preflight: { false },
                                         request: { false }, showSettings: {}, freshProbe: {
            await withCheckedContinuation { continuation in
                finishProbe = continuation
                probeStarted.fulfill()
            }
        }, resetPermission: { 0 })
        let check = Task { await permission.checkAgain(force: true) }
        await fulfillment(of: [probeStarted], timeout: 2)
        let previous = try XCTUnwrap(finishProbe)
        XCTAssertTrue(permission.checking)

        await permission.resetAccess()
        XCTAssertNil(permission.freshSnapshot)
        previous.resume(returning: .init(accessibility: true, eventPosting: false))
        await check.value

        XCTAssertFalse(permission.checking)
        XCTAssertNil(permission.freshSnapshot, "A response from before reset cannot restore the old grant")
        XCTAssertFalse(permission.restartNeeded)
    }

    @MainActor func testFreshAccessWithoutResetStillOffersRestart() async {
        let permission = PastePermission(scoped: false, accessibility: { false }, preflight: { false },
                                         request: { false }, showSettings: {}, freshProbe: {
            .init(accessibility: true, eventPosting: false)
        }, resetPermission: { XCTFail("Fixture unexpectedly tried to reset access"); return -1 })

        await permission.checkAgain(force: true)
        XCTAssertEqual(permission.freshSnapshot?.accessibility, true)
        XCTAssertTrue(permission.restartNeeded)
    }

    @MainActor func testProbeWaitsUntilAccessResetCompletes() async throws {
        let resetStarted = expectation(description: "The access reset is in flight")
        var finishReset: CheckedContinuation<Int32, Never>?
        var probeCount = 0
        let permission = PastePermission(scoped: false, accessibility: { false }, preflight: { false },
                                         request: { false }, showSettings: {}, freshProbe: {
            probeCount += 1
            return .init(accessibility: true, eventPosting: false)
        }, resetPermission: {
            await withCheckedContinuation { continuation in
                finishReset = continuation
                resetStarted.fulfill()
            }
        })
        let reset = Task { await permission.resetAccess() }
        await fulfillment(of: [resetStarted], timeout: 2)
        let awaitingReset = try XCTUnwrap(finishReset)

        await permission.checkAgain(force: true)
        XCTAssertEqual(probeCount, 0)
        XCTAssertFalse(permission.restartNeeded)
        awaitingReset.resume(returning: 0)
        await reset.value

        await permission.checkAgain(force: true)
        XCTAssertEqual(probeCount, 1)
        XCTAssertTrue(permission.restartNeeded)
    }
}
