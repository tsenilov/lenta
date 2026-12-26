import Foundation
import XCTest
@testable import Lenta

@MainActor final class CloudPublicationGateTests: XCTestCase {
    private typealias Gate = CloudPublicationGate
    private let folder = String(repeating: "a", count: 64)
    private let otherFolder = String(repeating: "b", count: 64)

    private func profile() throws -> LocalSecretStore {
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: local) }
        return try LocalSecretStore(directory: local)
    }

    private func prepared(_ epoch: UInt64 = 1, scope: String? = nil, id: String = "fixture",
                          name: String = "object", digit: String = "1") -> Gate.Intent {
        Gate.Intent(id: id, name: name, sha256: String(repeating: digit, count: 64),
                    generation: epoch, scope: scope ?? folder)
    }

    private func reopened(_ store: LocalSecretStore, account: String = "test") throws -> Gate {
        try Gate(store: LocalSecretStore(directory: store.directory), account: account)
    }

    func testClosingLegacyDrainsInFlightAndPermanentlyRejectsSleepingRetries() async throws {
        let store = try profile()
        let sending = try reopened(store)
        let revoking = try reopened(store)
        let ticket = try sending.beginLegacyWrite()
        XCTAssertThrowsError(try revoking.beginLegacyWrite())
        let fence = try revoking.blockLegacyWrites()
        XCTAssertThrowsError(try sending.beginLegacyWrite())
        XCTAssertThrowsError(try revoking.acknowledge(fence))
        let afterRestart = try reopened(store)
        XCTAssertEqual(try afterRestart.blockLegacyWrites(), fence)
        XCTAssertThrowsError(try afterRestart.acknowledge(fence))
        try sending.finish(ticket, statusCode: 204)
        try afterRestart.acknowledge(fence)
        try revoking.acknowledge(fence)
        XCTAssertThrowsError(try sending.beginLegacyWrite())
        XCTAssertThrowsError(try reopened(store).beginLegacyWrite())
        XCTAssertThrowsError(try sending.finish(ticket, statusCode: 204))
        let independent = try reopened(store, account: "other")
        let allowed = try independent.beginLegacyWrite()
        try independent.finish(allowed, statusCode: 201)
    }

    func testTimeoutCancellationAndLostAcknowledgmentNeverAuthorizeCutover() async throws {
        for code in [nil, 202, 302, 308, 408, 409, 425, 429, 500, 503] as [Int?] {
            let store = try profile()
            let gate = try reopened(store)
            let ticket = try gate.beginLegacyWrite()
            if let code { try gate.finish(ticket, statusCode: code) }
            else { try gate.markUnknown(ticket) }
            let restarted = try reopened(store)
            XCTAssertTrue(try restarted.hasPendingWrite())
            let later = try restarted.beginLegacyWrite()
            try restarted.finish(later, statusCode: 201)
            XCTAssertTrue(try self.reopened(store).hasPendingWrite())
            let fence = try restarted.blockLegacyWrites()
            XCTAssertThrowsError(try restarted.beginLegacyWrite())
            XCTAssertThrowsError(try restarted.acknowledge(fence))
            XCTAssertThrowsError(try restarted.reconcile(prepared(0)))
            XCTAssertThrowsError(try gate.finish(ticket, statusCode: 200))
            XCTAssertThrowsError(try gate.acknowledge(fence))
        }
    }

    func testVerifiedLegacyReceiptCannotSettleEarlierAnonymousTimeout() async throws {
        let store = try profile()
        let gate = try reopened(store)
        try gate.finish(gate.beginLegacyWrite(), statusCode: 503)
        let fixed = prepared(0)
        let next = try gate.beginLegacyWrite(fixed)
        try gate.finish(next, statusCode: 201)
        try gate.reconcile(fixed)
        XCTAssertNil(try gate.pendingIntent())
        let restarted = try reopened(store)
        XCTAssertTrue(try restarted.hasPendingWrite())
        let fence = try restarted.blockLegacyWrites()
        XCTAssertThrowsError(try restarted.acknowledge(fence))
    }

    func testRestartWhileCutoverCanResumeWithoutReopeningOldGeneration() async throws {
        let store = try profile()
        let gate = try reopened(store)
        try gate.acknowledge(gate.blockLegacyWrites())
        let fence = try gate.blockWrites(through: 1, scope: folder)
        let restarted = try reopened(store)
        try restarted.acknowledge(restarted.blockLegacyWrites())
        XCTAssertThrowsError(try restarted.beginLegacyWrite())
        XCTAssertThrowsError(try restarted.beginWrite(prepared()))
        XCTAssertThrowsError(try restarted.beginWrite(prepared(2)))
        XCTAssertEqual(try restarted.blockWrites(through: 1, scope: folder), fence)
        try restarted.acknowledge(fence)
        XCTAssertThrowsError(try gate.beginWrite(prepared()))
        let next = try restarted.beginWrite(prepared(2))
        try restarted.finish(next, statusCode: 201)
        try restarted.reconcile(prepared(2))
    }

    func testLostMarkerDoesNotCreateSecondWriter() async throws {
        let store = try profile()
        let gate = try reopened(store)
        let ticket = try gate.beginLegacyWrite()
        let marker = "cloud-publication-v1-" + CloudVault.identity(Data("test".utf8)) + ".lock"
        try FileManager.default.removeItem(at: store.directory.appendingPathComponent(marker))
        XCTAssertThrowsError(try reopened(store))
        XCTAssertThrowsError(try gate.beginLegacyWrite())
        try gate.markUnknown(ticket)
    }

    func testKnownRejectionAllowsRetryOnlyBeforeCutover() async throws {
        let gate = try reopened(profile())
        for status in [400, 401, 403, 404, 412, 413] {
            XCTAssertTrue(Gate.definitivelyRejected(statusCode: status))
            let ticket = try gate.beginLegacyWrite()
            try gate.finish(ticket, statusCode: status)
            XCTAssertFalse(try gate.hasPendingWrite())
        }
        let ticket = try gate.beginLegacyWrite()
        let cutoff = try gate.blockLegacyWrites()
        try gate.finish(ticket, statusCode: 401)
        XCTAssertThrowsError(try gate.beginLegacyWrite())
        try gate.acknowledge(cutoff)
        XCTAssertThrowsError(try gate.beginLegacyWrite())
    }

    func testReconcileRequiresExactReceiptAndNoRunningRequest() async throws {
        let store = try profile()
        let gate = try reopened(store)
        try gate.acknowledge(gate.blockLegacyWrites())
        let intent = prepared()
        let ticket = try gate.beginWrite(intent)
        let peer = try reopened(store)
        XCTAssertThrowsError(try peer.reconcile(intent))
        let fence = try peer.blockWrites(through: 1, scope: folder)
        XCTAssertThrowsError(try peer.acknowledge(fence))
        try gate.markUnknown(ticket)
        let restarted = try reopened(store)
        XCTAssertEqual(try restarted.pendingIntent(), intent)
        for different in [prepared(id: "other"), prepared(name: "different"), prepared(digit: "2"),
                          prepared(scope: otherFolder), prepared(2)] {
            XCTAssertThrowsError(try restarted.reconcile(different))
        }
        XCTAssertThrowsError(try restarted.beginWrite(intent))
        XCTAssertThrowsError(try restarted.acknowledge(fence))
        try restarted.reconcile(intent)
        try restarted.reconcile(intent)
        try restarted.acknowledge(fence)
        XCTAssertThrowsError(try restarted.beginWrite(intent))
        XCTAssertThrowsError(try gate.beginWrite(prepared(3)))
        let allowed = try gate.beginWrite(prepared(2))
        try gate.finish(allowed, statusCode: 201)
        XCTAssertThrowsError(try gate.beginWrite(prepared(2)))
        XCTAssertTrue(try restarted.hasPendingWrite())
        try restarted.reconcile(prepared(2))
        XCTAssertFalse(try gate.hasPendingWrite())
    }

    func testNoProviderCanUseStaleEpochOrBorrowAnotherFolderOrAccountFence() async throws {
        let store = try profile()
        let gate = try reopened(store)
        let second = try reopened(store, account: "other")
        XCTAssertThrowsError(try gate.beginWrite(prepared()))
        let legacy = try gate.blockLegacyWrites()
        XCTAssertThrowsError(try second.acknowledge(legacy))
        try gate.acknowledge(legacy)
        let first = try gate.blockWrites(through: 4, scope: folder)
        XCTAssertThrowsError(try gate.blockWrites(through: 1, scope: otherFolder))
        try gate.acknowledge(first)
        let secondFence = try gate.blockWrites(through: 5, scope: folder)
        XCTAssertThrowsError(try gate.acknowledge(first))
        try gate.acknowledge(secondFence)
        let restarted = try reopened(store)
        XCTAssertThrowsError(try restarted.blockWrites(through: 3, scope: folder))
        XCTAssertThrowsError(try restarted.beginWrite(prepared(5)))
        let allowed = try restarted.beginWrite(prepared(6))
        try restarted.finish(allowed, statusCode: 200)
        try restarted.reconcile(prepared(6))
        let other = prepared(scope: otherFolder)
        let otherTicket = try restarted.beginWrite(other)
        try restarted.finish(otherTicket, statusCode: 200)
        try restarted.reconcile(other)
        XCTAssertThrowsError(try second.beginWrite(other))
    }

    func testResumableUploadRechecksEveryChunkAndSurvivesProcessExit() async throws {
        let store = try profile()
        let gate = try reopened(store)
        try gate.acknowledge(gate.blockLegacyWrites())
        let intent = prepared()
        let start = try gate.beginWrite(intent)
        try gate.finish(start, statusCode: 200, resumableIncomplete: true)
        XCTAssertThrowsError(try gate.beginWrite(prepared(name: "unrelated")))
        let firstChunk = try gate.beginWrite(intent)
        try gate.finish(firstChunk, statusCode: 308, resumableIncomplete: true)
        do {
            // Simulate process loss after dispatch but before any completion.
            let final = try gate.beginWrite(intent)
            XCTAssertThrowsError(try gate.reconcile(intent))
            withExtendedLifetime(final) {}
        }
        let recovered = try reopened(store)
        XCTAssertThrowsError(try recovered.beginWrite(intent))
        let fence = try recovered.blockWrites(through: 1, scope: folder)
        XCTAssertThrowsError(try recovered.acknowledge(fence))
        try recovered.reconcile(intent)
        try recovered.acknowledge(fence)
        XCTAssertThrowsError(try gate.beginWrite(intent))
    }

    func testStorageLossOrUnreadableStateCannotRestoreLegacyAccess() async throws {
        XCTAssertThrowsError(try Gate(store: MemorySecretStore(), account: "test"))
        for remove in [false, true] {
            let store = try profile()
            let gate = try reopened(store)
            try gate.acknowledge(gate.blockLegacyWrites())
            let account = "cloud-publication-v1-" + CloudVault.identity(Data("test".utf8))
            if remove { try store.remove(account) }
            else { try store.set(Data([0]), account: account) }
            XCTAssertThrowsError(try gate.beginLegacyWrite())
            XCTAssertThrowsError(try self.reopened(store).beginLegacyWrite())
        }
    }

    func testAbandonmentRequiresAnExactPartialAndInvalidatesTheNextQueuedChunk() async throws {
        for code in [200, 308] {
            let store = try profile(), intent = prepared()
            let gate = try reopened(store)
            try gate.acknowledge(gate.blockLegacyWrites())
            let ticket = try gate.beginWrite(intent)
            XCTAssertThrowsError(try gate.abandonConfirmedPartial(intent))
            try gate.finish(ticket, statusCode: code, resumableIncomplete: true)
            let recovered = try reopened(store)
            for mismatch in [prepared(0), prepared(2), prepared(scope: otherFolder), prepared(id: "other"),
                             prepared(name: "other"), prepared(digit: "2")] {
                XCTAssertThrowsError(try recovered.abandonConfirmedPartial(mismatch))
            }
            XCTAssertEqual(try recovered.pendingIntent(), intent)
            try recovered.abandonConfirmedPartial(intent)
            XCTAssertFalse(try gate.hasPendingWrite())
            XCTAssertThrowsError(try gate.beginWrite(intent, continuingPartial: true))
            XCTAssertThrowsError(try gate.abandonConfirmedPartial(intent))
        }
    }

    func testFullOrUnknownFinalPutCannotBeAbandonedAfterRestart() async throws {
        for code in [nil, 200, 201, 308, 409, 503] as [Int?] {
            let store = try profile(), intent = prepared()
            let gate = try reopened(store)
            try gate.acknowledge(gate.blockLegacyWrites())
            try gate.finish(gate.beginWrite(intent), statusCode: 200, resumableIncomplete: true)
            let ticket = try gate.beginWrite(intent, continuingPartial: true)
            if let code { try gate.finish(ticket, statusCode: code) }
            else { try gate.markUnknown(ticket) }
            let restarted = try reopened(store)
            XCTAssertThrowsError(try restarted.abandonConfirmedPartial(intent))
            XCTAssertEqual(try restarted.pendingIntent(), intent)
            XCTAssertThrowsError(try restarted.acknowledge(restarted.blockWrites(through: 1, scope: folder)))
        }
    }
}
