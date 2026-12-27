import Foundation
import XCTest
@testable import Lenta

@MainActor private final class RouteStore: SecretStore {
    enum Failure: Error, Equatable { case read(String), write(String), remove(String) }
    var failure: Failure?
    var records: [String: Data] = [:]

    private func check(_ step: Failure) throws {
        if failure == step {
            failure = nil
            throw step
        }
    }

    func get(_ account: String) throws -> Data? {
        try check(.read(account))
        return records[account]
    }

    func set(_ data: Data, account: String) throws {
        try check(.write(account))
        records[account] = data
    }

    func remove(_ account: String) throws {
        try check(.remove(account))
        records[account] = nil
    }
}

final class RouteRecoveryTests: XCTestCase {
    private let account = "account-A"
    private let location = "drive-location"
    private let trust = "trusted-drive-folder"
    private let source = DriveLocation(folderID: "previous", name: "Previous")
    private let destination = DriveLocation(folderID: "selected", name: "Selected")
    private let third = DriveLocation(folderID: "other", name: "Other")

    @MainActor private func store(at route: DriveLocation) throws -> RouteStore {
        let store = RouteStore()
        store.records[location] = try JSONEncoder().encode(route)
        store.records["unrelated"] = Data([42])
        return store
    }

    @MainActor private func saved(_ store: RouteStore) throws -> DriveLocation {
        try JSONDecoder().decode(DriveLocation.self, from: XCTUnwrap(store.records[location]))
    }

    @MainActor func testPrepareIsExclusiveAndCanRetryBeforeEitherPointerChanges() throws {
        let change = DriveRouteChange(account: account, source: source, destination: destination, approvedShared: true)
        let other = DriveRouteChange(account: account, source: source, destination: third, approvedShared: false)
        for step: RouteStore.Failure in [.read(DriveRouteChange.key), .write(DriveRouteChange.key)] {
            let store = try store(at: source)
            let original = store.records
            store.failure = step
            XCTAssertThrowsError(try change.prepare(in: store)) { XCTAssertEqual($0 as? RouteStore.Failure, step) }
            XCTAssertEqual(store.records, original)
            try change.prepare(in: store)
            XCTAssertThrowsError(try other.prepare(in: store))
            XCTAssertEqual(try DriveRouteChange.pending(in: store), change)
            XCTAssertEqual(try saved(store), source)
            XCTAssertNil(store.records[trust])
        }
    }

    @MainActor func testExplicitReplacementRequiresSameAccountAndExactPendingChange() throws {
        let store = try store(at: source)
        let first = DriveRouteChange(account: account, source: source, destination: destination, approvedShared: true)
        let next = DriveRouteChange(account: account, source: source, destination: third, approvedShared: false)
        let foreign = DriveRouteChange(account: "account-B", source: source, destination: third, approvedShared: false)
        try first.prepare(in: store)
        XCTAssertThrowsError(try foreign.prepare(in: store, replacing: first))
        XCTAssertThrowsError(try next.prepare(in: store, replacing: next))
        store.failure = .write(DriveRouteChange.key)
        XCTAssertThrowsError(try next.prepare(in: store, replacing: first))
        XCTAssertEqual(try DriveRouteChange.pending(in: store), first)
        try next.prepare(in: store, replacing: first)
        XCTAssertThrowsError(try first.finish(in: store, account: account, remote: destination))
        XCTAssertEqual(try next.finish(in: store, account: account, remote: third), third)
        XCTAssertNil(store.records[trust])
        XCTAssertNil(try DriveRouteChange.pending(in: store))
    }

    @MainActor func testInvalidPreparationNeverCreatesAnIntent() throws {
        let store = try store(at: source)
        let invalid = DriveLocation(folderID: "bad/id", name: "Invalid")
        for (owner, from, to) in [("", source, destination), (account, invalid, destination),
                                  (account, source, invalid), (account, source, DriveLocation.hidden)] {
            let change = DriveRouteChange(account: owner, source: from, destination: to, approvedShared: true)
            XCTAssertThrowsError(try change.prepare(in: store))
            XCTAssertNil(try DriveRouteChange.pending(in: store))
        }
    }

    @MainActor func testMissingPointerIsNotEvidenceForHiddenSourceAndWrongScopeCannotCommit() throws {
        let store = try store(at: .hidden)
        let change = DriveRouteChange(account: account, source: .hidden, destination: destination, approvedShared: true)
        try change.prepare(in: store)
        let prepared = store.records
        for owner: String? in [nil, "account-B"] {
            XCTAssertThrowsError(try change.finish(in: store, account: owner, remote: destination))
        }
        for remote: DriveLocation? in [nil, third, DriveLocation(folderID: destination.folderID, name: "")] {
            XCTAssertThrowsError(try change.finish(in: store, account: account, remote: remote))
        }
        let stale = DriveRouteChange(account: account, source: .hidden, destination: third, approvedShared: true)
        XCTAssertThrowsError(try stale.finish(in: store, account: account, remote: third))
        XCTAssertEqual(store.records, prepared)
        XCTAssertEqual(try change.finish(in: store, account: account, remote: .hidden), .hidden)
        XCTAssertNil(try DriveRouteChange.pending(in: store))
        XCTAssertNil(store.records[trust])
        XCTAssertThrowsError(try change.finish(in: store, account: account, remote: destination))
        XCTAssertEqual(try saved(store), .hidden)
    }

    @MainActor func testEachInterruptedDestinationCommitResumesFromStoredIntent() throws {
        for shared in [true, false] {
            var steps: [RouteStore.Failure] = [.read(DriveRouteChange.key), .write(location), .remove(DriveRouteChange.key)]
            if shared { steps.append(.write(trust)) }
            else { steps.append(contentsOf: [.read(trust), .remove(trust)]) }
            for step in steps {
                let store = try store(at: source)
                if !shared { store.records[trust] = Data("selected".utf8) }
                let change = DriveRouteChange(account: account, source: source, destination: destination, approvedShared: shared)
                try change.prepare(in: store)
                store.failure = step
                XCTAssertThrowsError(try change.finish(in: store, account: account, remote: destination)) {
                    XCTAssertEqual($0 as? RouteStore.Failure, step)
                }
                let pending = try XCTUnwrap(DriveRouteChange.pending(in: store))
                XCTAssertEqual(pending, change)
                XCTAssertEqual(try saved(store), step == .remove(DriveRouteChange.key) ? destination : source)
                let renamed = DriveLocation(folderID: destination.folderID, name: "Remote label")
                XCTAssertEqual(try pending.finish(in: store, account: account, remote: renamed), destination)
                XCTAssertEqual(try saved(store), destination)
                XCTAssertEqual(store.records[trust], shared ? Data("selected".utf8) : nil)
                XCTAssertEqual(store.records["unrelated"], Data([42]))
                XCTAssertNil(try DriveRouteChange.pending(in: store))
            }
        }
    }

    @MainActor func testConfirmedSourceResumesWithoutApprovingDestination() throws {
        for step: RouteStore.Failure in [.write(location), .remove(DriveRouteChange.key)] {
            let store = try store(at: source)
            store.records[trust] = Data("previous".utf8)
            let change = DriveRouteChange(account: account, source: source, destination: destination, approvedShared: true)
            try change.prepare(in: store)
            store.failure = step
            XCTAssertThrowsError(try change.finish(in: store, account: account, remote: source)) {
                XCTAssertEqual($0 as? RouteStore.Failure, step)
            }
            let pending = try XCTUnwrap(DriveRouteChange.pending(in: store))
            XCTAssertEqual(try pending.finish(in: store, account: account, remote: source), source)
            XCTAssertEqual(try saved(store), source)
            XCTAssertEqual(store.records[trust], Data("previous".utf8))
            XCTAssertNil(try DriveRouteChange.pending(in: store))
        }
    }
}
