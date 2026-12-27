import CryptoKit
import Foundation
import LentaCore

/// Simple sync makes the Google authorization the boundary for access to a
/// separate cloud key. It never uploads the local journal key or a legacy/V2 key.
@MainActor final class SimpleAccountSync {
    enum Mode: Equatable { case simple, legacy, waitingForProtected }

    private static let keyPrefix = "lenta-simple-key-v1-"
    private nonisolated static let policyPrefix = "lenta-simple-mode-v1-"
    struct Policy: Codable, Equatable {
        let revision: UInt64
        let group: UUID
        let protected: Bool
        var name: String { SimpleAccountSync.policyPrefix + String(revision) + "-" + group.uuidString + (protected ? "-P" : "-S") }
    }

    struct Conversion: Codable, Equatable {
        let group: UUID
        let revision: UInt64
        let cutoff: UInt64
    }
    private let drive: GoogleDriveProvider
    private let store: any SecretStore
    private let scope: String
    private let enabled: @MainActor () -> Bool
    private var keyCache: [String: (RemoteObject, Data)] = [:]
    private var resolution: Mode?

    init(drive: GoogleDriveProvider, store: any SecretStore, enabled: @escaping @MainActor () -> Bool) throws {
        guard drive.location.folderID == nil, let account = drive.protectedAccount else { throw HistoryError.invalidOperation }
        self.drive = drive
        self.store = store
        self.enabled = enabled
        scope = CloudVault.identity(Data(account.utf8))
    }

    private var keyName: String { "simple-cloud-key-" + scope }
    private var upgradeName: String { "simple-protected-selection-" + scope }
    private var conversionName: String { "simple-conversion-" + scope }

    private func check() throws {
        try Task.checkCancellation()
        guard enabled() else { throw CancellationError() }
    }

    private func keyObjects() async throws -> [RemoteObject] {
        try await drive.simpleObjects(prefix: Self.keyPrefix, limit: 512, maximumBytes: 32, enabled: enabled)
    }

    private func policies() async throws -> (latest: Policy?, revision: UInt64, conflicted: Bool) {
        let objects = try await drive.simpleObjects(prefix: Self.policyPrefix, limit: 128, maximumBytes: 512, enabled: enabled)
        var revision: UInt64 = 0
        var highest: [RemoteObject] = []
        for object in objects {
            let digits = object.name.dropFirst(Self.policyPrefix.count).prefix { $0 != "-" }
            guard let sequence = UInt64(digits), sequence > 0, String(sequence) == digits else { throw HistoryError.corruptRecord }
            if sequence > revision { revision = sequence; highest.removeAll() }
            if sequence == revision { highest.append(object) }
        }
        var latest: Policy?
        var conflicted = false
        for object in highest {
            let bytes = try await drive.simpleRead(object, limit: 512, enabled: enabled)
            let event = try JSONDecoder().decode(Policy.self, from: bytes)
            guard event.revision == revision, event.name == object.name else { throw HistoryError.corruptRecord }
            if let latest, latest != event { conflicted = true }
            latest = event
        }
        try check()
        return (conflicted ? nil : latest, revision, conflicted)
    }

    func mode() async throws -> Mode {
        let state = try await policies()
        if state.conflicted || state.latest?.protected == true { return .waitingForProtected }
        if state.latest != nil { resolution = .simple; return .simple }
        if let resolution { return resolution }
        if try await drive.hasProtectedObjects(enabled: enabled) { return .waitingForProtected }
        if try store.get(keyName) != nil { resolution = .simple; return .simple }
        if try await !keyObjects().isEmpty { resolution = .simple; return .simple }
        let legacy = try await !drive.listKeys().isEmpty
        try check()
        let result: Mode = legacy ? .legacy : .simple
        // A legacy-only Mac should see a migration performed by another Mac.
        if result == .simple { resolution = result }
        return result
    }

    func conversion(for group: UUID) throws -> Conversion? {
        guard let data = try store.get(conversionName) else { return nil }
        let decision = try JSONDecoder().decode(Conversion.self, from: data)
        return decision.group == group ? decision : nil
    }

    func recordedConversion() throws -> Conversion? {
        try store.get(conversionName).map { try JSONDecoder().decode(Conversion.self, from: $0) }
    }

    func recordConversion(_ decision: Conversion) throws {
        try check()
        if try conversion(for: decision.group)?.revision == decision.revision { return }
        try store.set(JSONEncoder().encode(decision), account: conversionName)
    }

    func conversionIsCurrent(_ decision: Conversion) async throws -> Bool {
        let state = try await policies()
        return !state.conflicted && state.latest?.protected == false && state.latest?.group == decision.group &&
            state.latest?.revision == decision.revision
    }

    func stopConversion() throws {
        if try store.get(conversionName) != nil { try store.remove(conversionName) }
    }

    func ordinaryStorageExists() async throws -> Bool {
        if try store.get(keyName) != nil { return true }
        return try await !keyObjects().isEmpty
    }

    func selectSimple() async throws {
        guard try await mode() != .waitingForProtected else { throw HistoryError.invalidOperation }
        _ = try localKey()
        resolution = .simple
    }

    func selectedUpgrade() throws -> UUID? {
        guard let data = try store.get(upgradeName) else { return nil }
        return try JSONDecoder().decode(UUID.self, from: data)
    }

    func recordUpgrade(_ group: UUID) throws {
        try check()
        if let existing = try selectedUpgrade() {
            guard existing == group else { throw HistoryError.identityCollision }
            return
        }
        try store.set(JSONEncoder().encode(group), account: upgradeName)
    }

    func completeUpgrade() throws { try store.remove(upgradeName) }

    @discardableResult
    func announceMode(group: UUID, protected: Bool) async throws -> Policy {
        let state = try await policies()
        if let latest = state.latest, latest.group == group, latest.protected == protected { return latest }
        guard state.revision < UInt64.max else { throw HistoryError.invalidOperation }
        let event = Policy(revision: state.revision + 1, group: group, protected: protected)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try await drive.simpleAppend(name: event.name, bytes: encoder.encode(event), enabled: enabled)
        guard try await policies().latest == event else { throw HistoryError.invalidOperation }
        return event
    }

    private func localKey() throws -> Data {
        try check()
        if let key = try store.get(keyName) {
            guard key.count == 32 else { throw HistoryError.corruptRecord }
            return key
        }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try store.set(key, account: keyName)
        return key
    }

    func cipher(publish: Bool = true) async throws -> CloudVault {
        let own = try localKey()
        let ownID = CloudVault.identity(own)
        let objects = try await keyObjects()
        var keys: [String: Data] = [:]
        var cache: [String: (RemoteObject, Data)] = [:]
        for object in objects {
            let id = String(object.name.dropFirst(Self.keyPrefix.count))
            guard object.name == Self.keyPrefix + id, id.utf8.count == 64, object.sha256 == id
            else { throw HistoryError.corruptRecord }
            if keys[id] != nil { continue }
            let key: Data
            if let cached = keyCache[object.id], cached.0 == object { key = cached.1 }
            else { key = try await drive.simpleRead(object, limit: 32, enabled: enabled) }
            guard key.count == 32, CloudVault.identity(key) == id else { throw HistoryError.corruptRecord }
            keys[id] = key
            cache[object.id] = (object, key)
        }
        try check()
        keyCache = cache
        if publish && keys[ownID] == nil {
            try await drive.simpleAppend(name: Self.keyPrefix + ownID, bytes: own, enabled: enabled)
            // A successful POST alone is insufficient to encrypt a journal other
            // devices cannot yet read. The control file is immutable and idempotent.
            let published = try await keyObjects()
            guard published.contains(where: { $0.name == Self.keyPrefix + ownID && $0.sha256 == ownID })
            else { throw HistoryError.invalidOperation }
        }
        try check()
        keys[ownID] = own
        return try CloudVault(raw: keys, primary: ownID)
    }
}
