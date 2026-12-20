import Foundation
import LentaCore

/// Immutable per-device revisions avoid relying on clocks or overwriting another Mac's file.
@MainActor enum PreferenceSync {
    static let checkpoint = "shared-preferences-v1"

    private struct Accepted: Codable, Equatable {
        let scope: String
        let revision: UInt64
        let authors: [String]
        let value: SharedPreferences
    }

    /// The common starting point lets simultaneous writers merge independent edits.
    private struct Snapshot: Codable, Equatable {
        let previous: SharedPreferences?
        let value: SharedPreferences
        // Highest incorporated revision per Mac, without retaining removed app IDs.
        // Older profiles lack this information and are treated conservatively.
        let seen: [String: UInt64]?
    }

    // Concurrent authors need not have seen each other's choices. Only an
    // exclusion present in an author's previous profile can be removed.
    private struct ExclusionMerge {
        private var added = Set<String>(), removed = Set<String>()

        mutating func include(_ current: String, previous: String?) {
            let ids = SharedPreferences.ids(current)
            added.formUnion(ids)
            if let previous { removed.formUnion(SharedPreferences.ids(previous).subtracting(ids)) }
        }

        var value: String { added.subtracting(removed).sorted().joined(separator: "\n") }
    }

    private static func header(_ name: String) -> Data {
        SettingsSyncKey.marker + Data(name.utf8) + Data([0])
    }

    private static func decode(_ bytes: Data, name: String, cipher: any EnvelopeCipher) throws -> Snapshot {
        try SettingsSyncKey.validateTransport(bytes)
        let plaintext = try cipher.open(Data(bytes.dropFirst(SettingsSyncKey.marker.count)))
        let expected = header(name)
        guard plaintext.starts(with: expected) else { throw HistoryError.identityCollision }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: plaintext.dropFirst(expected.count))
        try snapshot.value.validate()
        try snapshot.previous?.validate()
        return snapshot
    }

    static func exchange(model: AppModel, store: any SecretStore, scope: String,
                         transport: any SettingsSyncTransport, cipher: any EnvelopeCipher,
                         active: @escaping @MainActor () -> Bool) async throws {
        func check() throws {
            guard active(), !Task.isCancelled else { throw CancellationError() }
        }
        try check()
        let saved = try store.get(checkpoint).map { try JSONDecoder().decode(Accepted.self, from: $0) }
        let base = saved?.scope == scope ? saved : nil
        let initial = SharedPreferences(model: model)
        let files = try await transport.settingsSyncObjects()
        try check()
        guard files.count <= 1000 else { throw HistoryError.oversizedRecord }
        let keys = try files.map { file -> SettingsSyncKey in
            guard let key = SettingsSyncKey(name: file.name), key.revision > 0 else { throw HistoryError.invalidOperation }
            return key
        }
        let revision = keys.max()?.revision ?? 0
        let authors = Set(keys.filter { $0.revision == revision }.map(\.device)).sorted()
        if let base {
            guard revision > base.revision || (revision == base.revision && Set(authors).isSuperset(of: base.authors))
            else { throw HistoryError.corruptRecord }
        }

        // Stable author order breaks same-field ties on every Mac. An ambiguous
        // create can leave two physical files; authenticate and compare both.
        var remote: SharedPreferences?
        var seen = [String: UInt64]()
        var original = ExclusionMerge(), migrated = ExclusionMerge()
        for author in authors {
            let name = SettingsSyncKey(device: author, revision: revision).name
            var snapshot: Snapshot?
            for file in files where file.name == name {
                let bytes = try await transport.readSettingsSync(file)
                try check()
                let copy = try decode(bytes, name: name, cipher: cipher)
                if let snapshot, snapshot != copy { throw HistoryError.identityCollision }
                snapshot = copy
            }
            guard let snapshot else { throw HistoryError.corruptRecord }
            for (device, counter) in snapshot.seen ?? [:] {
                let ancestor = SettingsSyncKey(device: device, revision: counter)
                guard counter > 0, counter < revision, SettingsSyncKey(name: ancestor.name) == ancestor else {
                    throw HistoryError.corruptRecord
                }
                seen[device] = max(seen[device] ?? 0, counter)
            }
            seen[author] = revision
            guard seen.count <= 1000 else { throw HistoryError.oversizedRecord }
            if authors.count > 1 {
                // Compare the original revision against its checkpoint, but
                // strip presets before sorting or merging individual lists.
                original.include(snapshot.value.excludedApps, previous: snapshot.previous?.excludedApps)
                migrated.include(snapshot.value.userExclusions, previous: snapshot.previous?.userExclusions)
            }
            if let accumulated = remote, let prior = snapshot.previous {
                remote = accumulated.mergingChanges(from: snapshot.value, since: prior)
            } else {
                remote = snapshot.value
            }
        }
        if authors.count > 1 { remote?.excludedApps = original.value }
        try remote?.validate()
        if let base, revision == base.revision, base.authors == authors {
            // Older clients dropped unknown fields when saving their checkpoint.
            var accepted = base.value
            if accepted.explicitExclusions == nil { accepted.explicitExclusions = remote?.explicitExclusions }
            guard accepted == remote else { throw HistoryError.identityCollision }
        }
        let receivedValue = remote
        if let value = remote {
            remote?.excludedApps = authors.count > 1 ? migrated.value : value.userExclusions
            remote?.explicitExclusions = true
        }

        // Joining takes Drive's settings, preserving edits made during the download.
        // Never silently remove locally excluded apps on first contact.
        let current = SharedPreferences(model: model)
        var baseline = base?.value ?? initial
        // Removing the old implicit defaults locally is not a user deletion
        // of a matching app that a peer explicitly chose in a newer revision.
        let localBaseline = baseline.userExclusions
        if localBaseline != baseline.excludedApps {
            // An older client may also have lost the marker for an explicit
            // remote list. Its local migration must not delete that list.
            baseline.excludedApps = localBaseline
        } else if let base, base.revision == revision, base.authors == authors, let remote {
            baseline = remote
        }
        var next = remote?.mergingChanges(from: current, since: baseline) ?? current
        if let remote {
            try remote.validate()
            if base == nil {
                next.excludedApps = SharedPreferences.mergeIDs(remote: remote.excludedApps,
                                                               local: current.excludedApps, base: "")
            } else if let base, base.authors.contains(where: { (seen[$0] ?? 0) < base.revision }) {
                // A peer may have published several revisions before seeing our
                // concurrent upload. Its omissions do not establish removal.
                next.excludedApps = SharedPreferences.mergeIDs(remote: next.excludedApps,
                                                               local: current.excludedApps, base: "")
            }
        }
        try next.validate()
        if current != next { try next.apply(to: model) }

        // Record the received base even if the following upload fails. Otherwise
        // a retry could mistake downloaded values for offline edits of our own.
        if let receivedValue {
            let received = Accepted(scope: scope, revision: revision, authors: authors, value: receivedValue)
            if saved != received { try store.set(JSONEncoder().encode(received), account: checkpoint) }
            if next == receivedValue { return }
        }
        guard revision < UInt64.max else { throw HistoryError.invalidOperation }
        let key = SettingsSyncKey(device: CloudVault.identity(Data(model.deviceID.utf8)), revision: revision + 1)
        let payload = Snapshot(previous: remote, value: next, seen: seen)
        let bytes = SettingsSyncKey.marker + (try cipher.seal(header(key.name) + JSONEncoder().encode(payload)))
        try SettingsSyncKey.validateTransport(bytes)
        try check()
        try await transport.writeSettingsSync(name: key.name, ciphertext: bytes, isEnabled: active)
        try check()
        let accepted = Accepted(scope: scope, revision: key.revision, authors: [key.device], value: next)
        try store.set(JSONEncoder().encode(accepted), account: checkpoint)
    }
}
