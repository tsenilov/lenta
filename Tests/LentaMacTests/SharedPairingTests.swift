import CryptoKit
import Foundation
import XCTest
import LentaCore
@testable import Lenta

final class SharedPairingTests: XCTestCase {
    @MainActor private func envelopes(_ cloud: AccountCloud, _ key: P256.KeyAgreement.PrivateKey) throws -> [String: String] {
        let bytes = try XCTUnwrap(cloud.keys[CloudVault.name(key.publicKey.rawRepresentation)])
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        return try XCTUnwrap(record["envelopes"] as? [String: String])
    }

    @MainActor func testSharedFolderRequiresExplicitApprovalInEachDirection() async throws {
        let cloud = AccountCloud()
        let a = P256.KeyAgreement.PrivateKey(), b = P256.KeyAgreement.PrivateKey(), c = P256.KeyAgreement.PrivateKey()
        let keyA = try Vault.randomKey(), keyB = try Vault.randomKey()
        let idA = CloudVault.identity(a.publicKey.rawRepresentation), idB = CloudVault.identity(b.publicKey.rawRepresentation)
        let idC = CloudVault.identity(c.publicKey.rawRepresentation)
        let first = try await CloudVault.prepare(localKey: keyA, pairingKey: a, provider: cloud, approvedPeers: [])
        let sealed = try first.seal(Data([1]))
        let waiting = try await CloudVault.prepare(localKey: keyB, pairingKey: b, provider: cloud, approvedPeers: [])
        XCTAssertTrue(waiting.awaitingApproval)
        XCTAssertEqual(waiting.pendingPeers, [idA])
        XCTAssertNil(try envelopes(cloud, b)[idA])
        _ = try await CloudVault.prepare(localKey: Vault.randomKey(), pairingKey: c, provider: cloud, approvedPeers: [])
        let pending = try await CloudVault.prepare(localKey: keyA, pairingKey: a, provider: cloud, approvedPeers: [])
        XCTAssertFalse(pending.awaitingApproval)
        XCTAssertEqual(pending.pendingPeers, [idB, idC])
        XCTAssertEqual(try Set(envelopes(cloud, a).keys), [idA])

        let partial = try await CloudVault.prepare(localKey: keyA, pairingKey: a, provider: cloud, approvedPeers: [idB])
        XCTAssertFalse(partial.awaitingApproval)
        XCTAssertEqual(try Set(envelopes(cloud, a).keys), [idA, idB])
        let unapproved = try await CloudVault.prepare(localKey: keyB, pairingKey: b, provider: cloud, approvedPeers: [])
        XCTAssertTrue(unapproved.awaitingApproval)
        XCTAssertThrowsError(try unapproved.open(sealed))
        XCTAssertNil(try envelopes(cloud, b)[idA])
        let joined = try await CloudVault.prepare(localKey: keyB, pairingKey: b, provider: cloud, approvedPeers: [idA])
        XCTAssertFalse(joined.awaitingApproval)
        XCTAssertEqual(try joined.open(sealed), Data([1]))
        XCTAssertEqual(joined.pendingPeers, [idC])
        XCTAssertNil(try envelopes(cloud, b)[idC])
        let ready = try await CloudVault.prepare(localKey: keyA, pairingKey: a, provider: cloud, approvedPeers: [idB])
        XCTAssertFalse(ready.awaitingApproval)
        XCTAssertEqual(ready.revisionKeyScope, joined.revisionKeyScope)
        XCTAssertNil(try envelopes(cloud, a)[idC])
        let before = cloud.keys
        _ = try await CloudVault.prepare(localKey: keyA, pairingKey: a, provider: cloud, approvedPeers: [idB])
        XCTAssertEqual(cloud.keys, before)
    }

    @MainActor func testNeitherDriveLocationFallsBackToAutomaticEnrollmentOrImportsKeysIntoAppData() async throws {
        let auth = GoogleOAuth(loadSavedCredentials: false)
        let selected = GoogleDriveProvider(auth: auth, location: DriveLocation(folderID: "folder", name: "Personal"))
        XCTAssertFalse(selected.sharedFolder)
        let device = P256.KeyAgreement.PrivateKey()
        let hidden = GoogleDriveProvider(auth: auth)
        for provider in [selected, hidden] {
            do {
                _ = try await CloudVault.prepare(localKey: Vault.randomKey(), pairingKey: device, provider: provider)
                XCTFail("Drive requires an explicit approval set")
            } catch HistoryError.invalidOperation {}
        }
        do {
            try await hidden.migrationWrite(name: CloudVault.name(device.publicKey.rawRepresentation), bytes: Data())
            XCTFail("Migration must not populate the hidden roster")
        } catch HistoryError.invalidOperation {}
    }

    @MainActor func testHiddenStorageRequiresLocalApprovalBeforeSendingAndReceiving() async throws {
        let cloud = AccountCloud(), left = MemorySecretStore(), right = MemorySecretStore()
        let a = P256.KeyAgreement.PrivateKey(), b = P256.KeyAgreement.PrivateKey()
        let idA = CloudVault.identity(a.publicKey.rawRepresentation), idB = CloudVault.identity(b.publicKey.rawRepresentation)
        let seedA = try Vault.randomKey(), seedB = try Vault.randomKey()
        try left.set(JSONEncoder().encode([idB]), account: "known-pairings")
        try right.set(JSONEncoder().encode([idA]), account: "known-pairings")
        @MainActor func prepare(_ key: P256.KeyAgreement.PrivateKey, _ seed: Data, _ store: MemorySecretStore)
            async throws -> (AppModel.PairingReview, CloudVault) {
            try await AppModel.PairingReview.prepare(account: "account", folder: nil, pairing: key,
                cloudSeed: seed, store: store, provider: cloud)
        }
        let (_, initial) = try await prepare(a, seedA, left)
        let sealed = try initial.seal(Data([42]))
        for _ in 0..<2 {
            let (onB, joining) = try await prepare(b, seedB, right)
            let (onA, existing) = try await prepare(a, seedA, left)
            XCTAssertNil(onA.folder)
            XCTAssertEqual(onA.pending, [idB])
            XCTAssertEqual(onB.pending, [idA])
            XCTAssertTrue(joining.awaitingApproval)
            XCTAssertFalse(existing.awaitingApproval)
            XCTAssertNil(try envelopes(cloud, a)[idB])
            XCTAssertNil(try envelopes(cloud, b)[idA])
            XCTAssertThrowsError(try joining.open(sealed))
        }
        let (onA, _) = try await prepare(a, seedA, left)
        try onA.approve(idB, in: left)
        _ = try await prepare(a, seedA, left)
        let (onB, waiting) = try await prepare(b, seedB, right)
        XCTAssertNotNil(try envelopes(cloud, a)[idB])
        XCTAssertNil(try envelopes(cloud, b)[idA])
        XCTAssertTrue(waiting.awaitingApproval)
        XCTAssertThrowsError(try waiting.open(sealed))
        try onB.approve(idA, in: right)
        let (_, joined) = try await prepare(b, seedB, right)
        XCTAssertFalse(joined.awaitingApproval)
        XCTAssertEqual(try joined.open(sealed), Data([42]))
        XCTAssertNotNil(try envelopes(cloud, b)[idA])
    }

    @MainActor func testHiddenApprovalsPersistSeparatelyFromExistingSelectedFolderApprovals() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalSecretStore(directory: root)
        let previousName = "approved-peers-" + CloudVault.identity(Data("a/appData/mac".utf8))
        try store.set(JSONEncoder().encode(["previous"]), account: previousName)
        let selected = AppModel.PairingReview(account: "a", folder: "appData", ownID: "mac")
        let hidden = AppModel.PairingReview(account: "a", folder: nil, ownID: "mac", pending: ["peer"])
        XCTAssertEqual(try selected.approvals(in: store), ["previous"])
        XCTAssertTrue(try hidden.approvals(in: store).isEmpty)
        try hidden.approve("peer", in: store)
        let reopened = try LocalSecretStore(directory: root)
        XCTAssertEqual(try hidden.approvals(in: reopened), ["peer"])
        XCTAssertEqual(try selected.approvals(in: reopened), ["previous"])
        for other in [AppModel.PairingReview(account: "b", folder: nil, ownID: "mac"),
                      .init(account: "a", folder: nil, ownID: "new")] {
            XCTAssertTrue(try other.approvals(in: reopened).isEmpty)
        }
    }

    @MainActor func testMovedSoloMacKeepsSyncingWithoutAcceptingUnknownDevices() async throws {
        let source = AccountCloud(), target = AccountCloud()
        let a = P256.KeyAgreement.PrivateKey(), b = P256.KeyAgreement.PrivateKey()
        let keyA = try Vault.randomKey(), keyB = try Vault.randomKey()
        let idA = CloudVault.identity(a.publicKey.rawRepresentation), idB = CloudVault.identity(b.publicKey.rawRepresentation)
        let original = try await CloudVault.prepare(localKey: keyA, pairingKey: a, provider: source)
        _ = try await CloudVault.prepare(localKey: keyB, pairingKey: b, provider: source, approvedPeers: [])
        target.keys = source.keys
        for _ in 0..<2 {
            let existing = try await CloudVault.prepare(localKey: keyA, pairingKey: a, provider: target, approvedPeers: [])
            XCTAssertFalse(existing.awaitingApproval)
            XCTAssertEqual(existing.revisionKeyScope, original.revisionKeyScope)
            XCTAssertEqual(existing.pendingPeers, [idB])
            XCTAssertNil(try envelopes(target, a)[idB])
            let newcomer = try await CloudVault.prepare(localKey: keyB, pairingKey: b, provider: target, approvedPeers: [])
            XCTAssertTrue(newcomer.awaitingApproval)
            XCTAssertNil(try envelopes(target, b)[idA])
            XCTAssertNil(try envelopes(target, b)[idB])
        }
    }

    @MainActor func testLegacySelfRecoveryDoesNotAuthorizeFutureKeys() async throws {
        let cloud = AccountCloud(), a = P256.KeyAgreement.PrivateKey(), b = P256.KeyAgreement.PrivateKey()
        let keyA = try Vault.randomKey(), keyB = try Vault.randomKey()
        let idA = CloudVault.identity(a.publicKey.rawRepresentation), idB = CloudVault.identity(b.publicKey.rawRepresentation)
        let legacy = try await CloudVault.prepare(localKey: keyA, pairingKey: a, provider: cloud)
        _ = try await CloudVault.prepare(localKey: keyB, pairingKey: b, provider: cloud)
        _ = try await CloudVault.prepare(localKey: keyA, pairingKey: a, provider: cloud)
        let old = try XCTUnwrap(envelopes(cloud, a)[idB])
        let replacement = try Vault.randomKey()
        let recovered = try await CloudVault.prepare(localKey: replacement, pairingKey: a, provider: cloud, approvedPeers: [])
        XCTAssertEqual(try recovered.open(legacy.seal(Data([2]))), Data([2]))
        XCTAssertEqual(recovered.pendingPeers, [idB])
        XCTAssertEqual(try envelopes(cloud, a)[idB], old)
        _ = try await CloudVault.prepare(localKey: replacement, pairingKey: a, provider: cloud, approvedPeers: [idB])
        XCTAssertNotEqual(try envelopes(cloud, a)[idB], old)
        let updated = try await CloudVault.prepare(localKey: keyB, pairingKey: b, provider: cloud, approvedPeers: [idA])
        XCTAssertEqual(updated.revisionKeyScope, recovered.revisionKeyScope)
    }

    @MainActor func testApprovalsAreLocalAndScopedToAccountFolderAndPairingKey() throws {
        let store = MemorySecretStore()
        let review = AppModel.PairingReview(account: "a", folder: "f", ownID: "mac", pending: ["peer"])
        try store.set(Data("f".utf8), account: "trusted-drive-folder")
        try store.set(JSONEncoder().encode(["peer"]), account: "known-pairings")
        XCTAssertTrue(try review.approvals(in: store).isEmpty)
        XCTAssertThrowsError(try review.approve("unknown", in: store))
        try review.approve("peer", in: store)
        XCTAssertEqual(try review.approvals(in: store), ["peer"])
        for other in [AppModel.PairingReview(account: "b", folder: "f", ownID: "mac"),
                      .init(account: "a", folder: "g", ownID: "mac"),
                      .init(account: "a", folder: "f", ownID: "new")] {
            XCTAssertTrue(try other.approvals(in: store).isEmpty)
        }
    }
}
