import Foundation

public struct RemoteObject: Sendable, Equatable, Codable {
    public let id: String
    public let name: String
    /// Opaque version of this physical file, scoped to the current account and location.
    public let revision: String?
    public let sha256: String?
    public init(id: String, name: String, revision: String? = nil, sha256: String? = nil) {
        self.id = id; self.name = name; self.revision = revision; self.sha256 = sha256
    }
}

// Providers transport opaque ciphertext. They never interpret clipboard content.
@MainActor public protocol SyncProvider {
    var displayName: String { get }
    func list() async throws -> [RemoteObject]
    func download(_ object: RemoteObject) async throws -> Data
    func upload(name: String, ciphertext: Data) async throws
}

@MainActor public protocol RemovableSyncProvider: SyncProvider {
    func delete(_ object: RemoteObject) async throws
}

/// Process-local snapshots. A delta is valid only for the exact preceding
/// snapshot and contains only independent additions or replacements. Removals,
/// duplicate identities and discontinuities require a full reconciliation.
package struct JournalListing {
    package let objects: [RemoteObject]
    package let snapshot: UUID?
    package let base: UUID?
    package let changes: [RemoteObject]

    package init(objects: [RemoteObject], snapshot: UUID? = nil, base: UUID? = nil, changes: [RemoteObject] = []) {
        self.objects = objects
        self.snapshot = snapshot
        self.base = base
        self.changes = changes
    }
}

@MainActor package protocol IncrementalSyncProvider: SyncProvider {
    func listJournal() async throws -> JournalListing
}
