import Foundation
import LentaCore

/// A purge discards the insertion that proved its original stream. Track only
/// IDs selected for ordinary backups after this device approved a conversion.
/// No history text, protected identifiers or network lookup is needed.
struct ConvertedArchiveIndex: Sendable {
    let key: String
    let clips: Set<UUID>

    @MainActor static func load(store: any SecretStore, account: String, device: String,
                                conversion: SimpleAccountSync.Conversion) async throws -> Self {
        let scope = [account, device, conversion.group.uuidString,
                     String(conversion.revision), String(conversion.cutoff)].joined(separator: "|")
        let key = "simple-archive-clips-" + CloudVault.identity(Data(scope.utf8))
        let read: @Sendable () throws -> Data?
        if let local = store as? LocalSecretStore {
            read = try local.reader(for: key)
        } else {
            let bytes = try store.get(key)
            read = { bytes }
        }
        let clips = try await Task.detached(priority: .utility) {
            try read().map { try JSONDecoder().decode(Set<UUID>.self, from: $0) } ?? []
        }.value
        try Task.checkCancellation()
        return Self(key: key, clips: clips)
    }

    func missingDeletions(in replica: Replica, exporting operations: [HistoryOperation]) -> Set<UUID> {
        guard !clips.isEmpty else { return [] }
        // A restored peer deletion has this Mac's stamp but is excluded
        // from export. Match individual markers because a later local
        // purge may cover only the offline edits the peer missed.
        var missing = [UUID: UUID]()
        for op in replica.operations.values {
            switch op.change {
            case .delete, .purge:
                if clips.contains(op.clipID) { missing[op.id] = op.clipID }
            default: break
            }
        }
        for op in operations {
            if missing.isEmpty { break }
            missing.removeValue(forKey: op.id)
        }
        return Set(missing.values)
    }

    /// Persist before any remote write whose outcome may be unknown.
    @MainActor func remember(_ operations: [HistoryOperation], in store: any SecretStore) async throws {
        let bytes = try await Task.detached(priority: .utility) { () throws -> Data? in
            var known = clips
            for operation in operations {
                if case .insert = operation.change { known.insert(operation.clipID) }
            }
            guard known.count != clips.count else { return nil }
            return try JSONEncoder().encode(known)
        }.value
        try Task.checkCancellation()
        guard let bytes else { return }
        if let local = store as? LocalSecretStore {
            let staged = try await local.stage(bytes, account: key)
            try Task.checkCancellation()
            try staged.publish()
        } else {
            try store.set(bytes, account: key)
        }
    }
}
