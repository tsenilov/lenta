import Foundation
import XCTest
@testable import Lenta

@MainActor
private final class MigrationFixture: MigrationTransport {
    var objects: [StorageObject]
    var payloads: [String: Data]
    var reads: [StorageObject] = []
    var writes = 0
    var afterRead: ((StorageObject) -> Void)?

    init(_ entries: [StorageObject], payloads: [String: Data]) {
        objects = entries
        self.payloads = payloads
    }

    func migrationObjects() async throws -> [StorageObject] { objects }

    func migrationRead(_ object: StorageObject) async throws -> Data {
        reads.append(object)
        let bytes = try XCTUnwrap(payloads[object.id])
        afterRead?(object)
        return bytes
    }

    func migrationWrite(name: String, bytes: Data) async throws {
        writes += 1
        XCTFail("An unchanged destination does not require a write")
    }
}

final class VerifiedStorageMigrationTests: XCTestCase {
    @MainActor func testAlreadyMatchingVersionsReadEachObjectOncePerSide() async throws {
        let keys = (1...64).map { "record-\($0)" }
        let sourceEntries = keys.map { StorageObject(id: "src-\($0)", name: $0, version: "3") }
        let targetEntries = keys.map { StorageObject(id: "dst-\($0)", name: $0, version: "5") }
        let source = MigrationFixture(sourceEntries, payloads: makePayloads(sourceEntries))
        let target = MigrationFixture(targetEntries, payloads: makePayloads(targetEntries))

        try await VerifiedStorageMigration.copy(from: source, to: target) { _, _ in }

        XCTAssertEqual(source.reads.count, 64)
        XCTAssertEqual(target.reads.count, 64)
        XCTAssertEqual(target.writes, 0)
        XCTAssertEqual(Set(source.reads), Set(sourceEntries))
        XCTAssertEqual(Set(target.reads), Set(targetEntries))
    }

    @MainActor func testChangedTargetVersionIsReadAgainAndMismatchedBytesAreRejected() async throws {
        let sourceEntry = StorageObject(id: "source", name: "record", version: "3")
        let oldTarget = StorageObject(id: "target", name: "record", version: "5")
        let newTarget = StorageObject(id: "target", name: "record", version: "6")
        let source = MigrationFixture([sourceEntry], payloads: makePayloads([sourceEntry]))
        let target = MigrationFixture([oldTarget], payloads: makePayloads([oldTarget]))
        target.afterRead = { [weak target] object in
            guard object == oldTarget else { return }
            target?.objects = [newTarget]
            target?.payloads[newTarget.id] = Data("Record".utf8)
        }

        do {
            try await VerifiedStorageMigration.copy(from: source, to: target) { _, _ in }
            XCTFail("A changed destination must be verified again")
        } catch is LentaError {}

        XCTAssertEqual(source.reads, [sourceEntry, sourceEntry])
        XCTAssertEqual(target.reads, [oldTarget, newTarget])
        XCTAssertEqual(target.writes, 0)
    }

    private func makePayloads(_ objects: [StorageObject]) -> [String: Data] {
        Dictionary(uniqueKeysWithValues: objects.map { ($0.id, Data($0.name.utf8)) })
    }
}
