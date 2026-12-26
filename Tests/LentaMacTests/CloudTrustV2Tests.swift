import AppKit
import XCTest
@testable import Lenta

final class CloudTrustV2Tests: XCTestCase {
    @MainActor private final class Store: SecretStore {
        var data: [String: Data] = [:]
        var refuse = false
        func get(_ account: String) throws -> Data? { data[account] }
        func set(_ data: Data, account: String) throws {
            if refuse { throw CocoaError(.fileWriteOutOfSpace) }
            self.data[account] = data
        }
        func remove(_ account: String) throws { data.removeValue(forKey: account) }
    }

    @MainActor private func client(_ group: UUID, store: Store? = nil, account: String = "fixture",
                                   folder: String? = nil) throws -> CloudTrustV2 {
        let client = try CloudTrustV2(account: account, folder: folder, store: store ?? Store())
        _ = try client.switchGroup(to: group, replacing: nil)
        return client
    }

    @MainActor private func pair(_ first: CloudTrustV2, _ second: CloudTrustV2) throws {
        let firstDevice = try first.status().own
        let secondDevice = try second.status().own
        let one = try first.pairing(with: secondDevice)
        let two = try second.pairing(with: firstDevice)
        XCTAssertEqual(one.fingerprint, two.fingerprint)
        try first.approve(secondDevice, request: two.request, confirmedFingerprint: one.fingerprint)
        try second.approve(firstDevice, request: one.request, confirmedFingerprint: two.fingerprint)
    }

    @MainActor private func send(_ sender: CloudTrustV2, objectID: UUID, payload: Data = Data("fixture".utf8)) throws -> Data {
        let draft = try sender.prepare(payload, objectID: objectID, purpose: .history)
        var message: Data?
        try sender.commit(draft) { message = $0 }
        return try XCTUnwrap(message)
    }

    @MainActor func testRevocationAffectsOnlyThisSenderAndPreservesEarlierDownloads() async throws {
        let group = UUID(), id = UUID()
        let first = try client(group), second = try client(group), third = try client(group)
        try pair(first, second)
        try pair(first, third)
        try pair(second, third)
        let previous = try send(first, objectID: id)
        _ = try first.removeHere(second.status().own) { true }
        let fresh = try send(first, objectID: id, payload: Data("new".utf8))
        XCTAssertThrowsError(try second.open(fresh, objectID: id, purpose: .history))
        XCTAssertEqual(try third.open(fresh, objectID: id, purpose: .history), Data("new".utf8))
        XCTAssertEqual(try first.open(fresh, objectID: id, purpose: .history), Data("new".utf8))
        XCTAssertEqual(try second.open(previous, objectID: id, purpose: .history), Data("fixture".utf8))
        // Local removal cannot speak for an independently paired, offline writer.
        let unrelated = try send(third, objectID: id)
        XCTAssertEqual(try second.open(unrelated, objectID: id, purpose: .history), Data("fixture".utf8))
        XCTAssertThrowsError(try first.open(send(second, objectID: id), objectID: id, purpose: .history))
    }

    @MainActor func testNewGroupRequiresFreshIdentitiesAndDirectConsent() async throws {
        let old = UUID(), fresh = UUID(), id = UUID()
        let first = try client(old), second = try client(old), leftBehind = try client(old)
        try pair(first, second)
        try pair(first, leftBehind)
        try pair(second, leftBehind)
        let saved = try first.status()
        let stale = try send(first, objectID: id)
        let pending = try first.prepare(Data(), objectID: id, purpose: .history)
        let switched = try first.switchGroup(to: fresh, replacing: old)
        XCTAssertNotEqual(saved.own, switched.own)
        XCTAssertNotEqual(saved.prefix, switched.prefix)
        XCTAssertTrue(switched.trusted.isEmpty)
        XCTAssertThrowsError(try first.commit(pending) { _ in XCTFail("Stale group was released") })
        XCTAssertThrowsError(try first.switchGroup(to: old, replacing: fresh))
        _ = try second.switchGroup(to: fresh, replacing: old)
        XCTAssertThrowsError(try second.open(stale, objectID: id, purpose: .history))
        XCTAssertThrowsError(try second.open(send(first, objectID: id), objectID: id, purpose: .history))
        try pair(first, second)
        for sender in [first, second] {
            let bytes = try send(sender, objectID: id)
            XCTAssertThrowsError(try leftBehind.open(bytes, objectID: id, purpose: .history))
            XCTAssertEqual(try first.open(bytes, objectID: id, purpose: .history), Data("fixture".utf8))
            XCTAssertEqual(try second.open(bytes, objectID: id, purpose: .history), Data("fixture".utf8))
        }
    }

    @MainActor func testPairingAndRecordScopesAreIndependent() async throws {
        let group = UUID(), id = UUID()
        let first = try client(group), second = try client(group)
        let own = try first.status().own
        let other = try second.status().own
        let request = try second.pairing(with: own)
        XCTAssertThrowsError(try first.approve(other, request: request.request, confirmedFingerprint: Data()))
        for foreign in [try client(group, account: "other"), try client(group, folder: "appData"), try client(UUID())] {
            let proposal = try foreign.pairing(with: own)
            XCTAssertThrowsError(try first.approve(foreign.status().own, request: proposal.request,
                                                   confirmedFingerprint: proposal.fingerprint))
        }
        try pair(first, second)
        let message = try send(first, objectID: id)
        XCTAssertThrowsError(try second.open(message, objectID: UUID(), purpose: .history))
        XCTAssertThrowsError(try second.open(message, objectID: id, purpose: .backup))
        XCTAssertThrowsError(try second.open(message.dropLast(), objectID: id, purpose: .history))
        XCTAssertThrowsError(try second.open(Data([1, 0, 0]), objectID: id, purpose: .history))
        _ = try first.removeHere(other) { true }
        XCTAssertThrowsError(try first.approve(other, request: request.request, confirmedFingerprint: request.fingerprint))
        XCTAssertTrue(try first.status().trusted.isEmpty)
    }

    @MainActor func testFailureKeepsOldStateAndReopenedHandleRejectsOldDraft() async throws {
        let group = UUID(), id = UUID()
        let store = Store()
        let first = try client(group, store: store), second = try client(group)
        try pair(first, second)
        let prior = try first.status()
        let pending = try first.prepare(Data(), objectID: id, purpose: .history)
        let other = try second.status().own
        store.refuse = true
        XCTAssertThrowsError(try first.removeHere(other) { true })
        XCTAssertEqual(try first.status().generation, prior.generation)
        XCTAssertEqual(try first.status().trusted, [other])
        store.refuse = false
        let reopened = try CloudTrustV2(account: "fixture", folder: nil, store: store)
        try reopened.rotate()
        XCTAssertThrowsError(try first.commit(pending) { _ in XCTFail("Pending draft survived rotation") })
        let pendingAgain = try first.prepare(Data(), objectID: id, purpose: .history)
        _ = try reopened.removeHere(other) { true }
        XCTAssertThrowsError(try first.commit(pendingAgain) { _ in XCTFail("Pending draft survived revocation") })
        XCTAssertEqual(try first.status().generation, prior.generation + 2)
        XCTAssertTrue(try first.status().trusted.isEmpty)
        XCTAssertThrowsError(try second.open(send(first, objectID: id), objectID: id, purpose: .history))
    }
}

extension CloudTrustV2Tests {
    @MainActor func testTwoMacRemovalImmediatelyCoversOnlyTheOriginator() async throws {
        let group = UUID(), id = UUID()
        let first = try client(group), second = try client(group)
        try pair(first, second)
        let removed = try second.status().own
        let revoked = try first.removeHere(removed) { true }
        let status = try first.coverage(of: revoked, receipts: [])
        XCTAssertEqual(status.confirmed, [try first.status().own])
        XCTAssertTrue(status.pending.isEmpty)
        XCTAssertThrowsError(try second.open(send(first, objectID: id), objectID: id, purpose: .history))
        XCTAssertThrowsError(try second.acknowledge(revoked, confirmedTarget: removed) { true })
    }

    @MainActor func testConcurrentRemovalsMergeWithOfflineAndNewWriters() async throws {
        let group = UUID(), id = UUID()
        let a = try client(group), b = try client(group), c = try client(group), d = try client(group)
        let all = [a, b, c, d]
        for i in all.indices {
            for j in all.indices where j < i { try pair(all[i], all[j]) }
        }
        let cID = try c.status().own, dID = try d.status().own
        let banC = try a.removeHere(cID) { true }
        let banD = try b.removeHere(dID) { true }
        XCTAssertEqual(try a.coverage(of: banC, receipts: []).pending.count, 2)
        XCTAssertThrowsError(try b.acknowledge(banC, confirmedTarget: dID) { true })
        XCTAssertThrowsError(try b.acknowledge(banC, confirmedTarget: cID) { false })
        let fromB = try b.acknowledge(banC, confirmedTarget: cID) { true }
        let fromA = try a.acknowledge(banD, confirmedTarget: dID) { true }
        XCTAssertEqual(try a.coverage(of: banC, receipts: [fromB, fromB]).pending, [dID])
        XCTAssertEqual(try b.coverage(of: banD, receipts: [fromA]).pending, [cID])
        XCTAssertThrowsError(try a.coverage(of: banC, receipts: [fromA]))
        let generation = try a.status().generation
        _ = try a.acknowledge(banD, confirmedTarget: dID) { true }
        XCTAssertEqual(try a.status().generation, generation)
        let later = try client(group)
        try pair(a, later)
        XCTAssertThrowsError(try later.pairing(with: cID))
        XCTAssertThrowsError(try later.pairing(with: dID))
        XCTAssertEqual(try a.coverage(of: banC, receipts: [fromB]).pending.count, 2)
        let fromLater = try later.acknowledge(banC, confirmedTarget: cID) { true }
        XCTAssertEqual(try a.coverage(of: banC, receipts: [fromB, fromLater]).pending, [dID])
        for sender in [a, b, later] {
            let bytes = try send(sender, objectID: id)
            XCTAssertThrowsError(try c.open(bytes, objectID: id, purpose: .history))
            XCTAssertThrowsError(try d.open(bytes, objectID: id, purpose: .history))
        }
    }

    @MainActor func testAcknowledgementIsBoundToOneRemovalAndCommittedState() async throws {
        let group = UUID(), store = Store()
        let a = try client(group), b = try client(group, store: store), c = try client(group)
        try pair(a, b)
        try pair(a, c)
        let target = try c.status().own
        let event = try a.removeHere(target) { true }
        store.refuse = true
        XCTAssertThrowsError(try b.acknowledge(event, confirmedTarget: target) { true })
        XCTAssertEqual(try a.coverage(of: event, receipts: []).pending, [try b.status().own])
        store.refuse = false
        let ack = try b.acknowledge(event, confirmedTarget: target) { true }
        XCTAssertTrue(try a.coverage(of: event, receipts: [ack]).pending.isEmpty)
        let retry = try a.removeHere(target) { true }
        XCTAssertEqual(try retry.encoded, try event.encoded)
        XCTAssertTrue(try a.coverage(of: retry, receipts: [ack]).pending.isEmpty)
        XCTAssertThrowsError(try b.pairing(with: target))
    }
}

extension CloudTrustV2Tests {
    @MainActor func testNativeProfileReopensWithSignedRemovalAndFencedDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let group = UUID(), id = UUID()
        let homeRoot = root.appendingPathComponent("home")
        let workRoot = root.appendingPathComponent("work")
        let retiredRoot = root.appendingPathComponent("retired")

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var initialized = Set<URL>()
        func reopen(_ path: URL) throws -> CloudTrustV2 {
            let model = AppModel(testDirectory: path, pasteboard: board, deviceID: path.lastPathComponent,
                                 updateChannelEnabled: false)
            XCTAssertFalse(model.temporaryStorage)
            XCTAssertNil(model.fatalError)
            if initialized.insert(path).inserted { try model.createCollection("Synthetic marker", select: false) }
            XCTAssertEqual(model.collections, ["Synthetic marker"])
            let store = try LocalSecretStore(directory: path.appendingPathComponent("Local"))
            _ = try store.historyKeys()
            return try CloudTrustV2(account: "fixture", folder: nil, store: store)
        }

        let removal: CloudTrustV2.Removal
        let draft: CloudTrustV2.Draft
        let firstUpload: Data
        let retiredDevice: CloudTrustV2.Device
        let afterRemoval: CloudTrustV2.Receipt
        let initialGeneration: UInt64
        do {
            let home = try reopen(homeRoot), work = try reopen(workRoot), retired = try reopen(retiredRoot)
            for client in [home, work, retired] { _ = try client.switchGroup(to: group, replacing: nil) }
            try pair(home, work)
            try pair(work, retired)
            try pair(home, retired)
            retiredDevice = try retired.status().own
            firstUpload = try send(work, objectID: id)
            XCTAssertEqual(try retired.open(firstUpload, objectID: id, purpose: .history), Data("fixture".utf8))
            draft = try work.prepare(Data("pending".utf8), objectID: id, purpose: .history)
            initialGeneration = try work.status().generation
            removal = try home.removeHere(retiredDevice) { true }
            XCTAssertThrowsError(try work.acknowledge(removal, confirmedTarget: retiredDevice) { false })
            XCTAssertEqual(try work.status().generation, initialGeneration)
            XCTAssertEqual(try home.coverage(of: removal, receipts: []).pending, [try work.status().own])
            afterRemoval = try work.acknowledge(removal, confirmedTarget: retiredDevice) { true }
        }
        let home = try reopen(homeRoot), work = try reopen(workRoot), retired = try reopen(retiredRoot)
        XCTAssertEqual(try work.status().generation, initialGeneration + 1)
        XCTAssertFalse(try work.status().trusted.contains(retiredDevice))
        XCTAssertThrowsError(try work.commit(draft) { _ in XCTFail("Stale draft released") })
        XCTAssertTrue(try home.coverage(of: removal, receipts: [afterRemoval]).pending.isEmpty)
        let current = try send(work, objectID: id, payload: Data("second".utf8))
        XCTAssertEqual(try home.open(current, objectID: id, purpose: .history), Data("second".utf8))
        XCTAssertThrowsError(try retired.open(current, objectID: id, purpose: .history))
        XCTAssertThrowsError(try work.pairing(with: retiredDevice))
        XCTAssertEqual(try retired.open(firstUpload, objectID: id, purpose: .history), Data("fixture".utf8))
    }
}

extension CloudTrustV2Tests {
    @MainActor func testLateRetryPreservesFirstSignedSourceListAfterSecondRemoval() async throws {
        let group = UUID(), store = Store()
        let a = try client(group, store: store), b = try client(group), c = try client(group), d = try client(group)
        try pair(a, b)
        try pair(a, c)
        try pair(a, d)
        let cID = try c.status().own, dID = try d.status().own
        let first = try a.removeHere(cID) { true }
        let fromB = try b.acknowledge(first, confirmedTarget: cID) { true }
        XCTAssertEqual(try a.coverage(of: first, receipts: [fromB]).pending, [dID])
        let second = try a.removeHere(dID) { true }
        let reopened = try CloudTrustV2(account: "fixture", folder: nil, store: store)
        let generation = try reopened.status().generation
        let retried = try reopened.removeHere(cID) { true }
        XCTAssertEqual(try retried.encoded, try first.encoded)
        XCTAssertEqual(try reopened.status().generation, generation)
        XCTAssertEqual(try reopened.coverage(of: retried, receipts: [fromB, fromB]).pending, [dID])
        XCTAssertThrowsError(try reopened.coverage(of: second, receipts: [fromB]))
        let later = try client(group)
        try pair(reopened, later)
        let lateID = try later.status().own
        _ = try reopened.removeHere(lateID) { true }
        XCTAssertEqual(try reopened.coverage(of: retried, receipts: [fromB]).pending, [dID, lateID])
    }
}
