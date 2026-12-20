import XCTest
@testable import Lenta

final class PastePermissionTests: XCTestCase {
    @MainActor func testAccessResetDiscardsLatePositiveFreshProbe() async throws {
        let probeStarted = expectation(description: "The pre-reset check is in flight")
        var finishProbe: CheckedContinuation<PastePermission.Snapshot?, Never>?
        let permission = PastePermission(accessibility: { false }, preflight: { false },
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
        let permission = PastePermission(accessibility: { false }, preflight: { false },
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
        let permission = PastePermission(accessibility: { false }, preflight: { false },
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
