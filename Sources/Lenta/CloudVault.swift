import Foundation
import CryptoKit
import LentaCore

@MainActor protocol AutomaticSyncProvider: SyncProvider {
    func synchronizeCollections(_ local: CollectionCatalog, device: String, cipher: any EnvelopeCipher) async throws -> CollectionCatalog
    func synchronizeDevices(_ current: SyncDevice) async throws -> [SyncDevice]
    func listKeys() async throws -> [RemoteObject]
    func downloadKey(_ object: RemoteObject) async throws -> Data
    func uploadKey(name: String, bytes: Data) async throws
}

/// Device private keys stay local. Google transports public keys and wrapped clipboard keys.
/// All Google Drive locations use local approvals in both directions.
/// Neither the roster nor legacy envelopes constitute approval.
struct CloudVault: RevisionScopedCipher {
    var revisionKeyScope: String {
        Self.identity(Data(keys.keys.sorted().joined(separator: ":").utf8))
    }
    static let prefix = "lenta-device-key-v1-"
    private struct DeviceKey: Codable {
        let version: Int
        let publicKey: Data
        var keyIDs: [String]
        var envelopes: [String: Data]
    }
    private let keys: [String: Vault]
    private let primary: String
    private let needsPeerApproval: Bool
    static func identity(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for byte in SHA256.hash(data: data) {
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
    static func name(_ publicKey: Data) -> String { prefix + identity(publicKey) + ".json" }
    static func validName(_ name: String) -> Bool {
        guard name.hasPrefix(prefix), name.hasSuffix(".json") else { return false }
        let id = name.dropFirst(prefix.count).dropLast(5)
        return id.count == 64 && id.allSatisfy { $0.isASCII && "0123456789abcdef".contains($0) }
    }
    private static func wrappingKey(privateKey: P256.KeyAgreement.PrivateKey, remote: Data, sender: String, recipient: String) throws -> Vault {
        let publicKey = try P256.KeyAgreement.PublicKey(rawRepresentation: remote)
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: publicKey)
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self,
            salt: Data("org.lenta.device-pairing/v1".utf8), sharedInfo: Data((sender + ":" + recipient).utf8), outputByteCount: 32)
        return try Vault(rawKey: key.withUnsafeBytes { Data($0) })
    }
    @MainActor static func prepare(localKey: Data, pairingKey: P256.KeyAgreement.PrivateKey,
                                   provider: any AutomaticSyncProvider, approvedPeers: Set<String>? = nil,
                                   allowPublishing: Bool = true) async throws -> CloudVault {
        let drive = provider as? GoogleDriveProvider
        // A missing approval decision must never enable automatic Google Drive enrollment.
        if drive != nil && approvedPeers == nil { throw HistoryError.invalidOperation }
        let publicKey = pairingKey.publicKey.rawRepresentation, ownID = identity(publicKey)
        var records: [String: DeviceKey] = [:]
        for object in try await provider.listKeys() {
            guard validName(object.name) else { continue }
            let bytes = try await provider.downloadKey(object)
            guard bytes.count <= 250_000 else { throw HistoryError.oversizedRecord }
            let record = try JSONDecoder().decode(DeviceKey.self, from: bytes)
            guard record.version == 1, record.publicKey.count == 64,
                  name(record.publicKey) == object.name, record.envelopes.count <= 1000 else { throw HistoryError.corruptRecord }
            _ = try P256.KeyAgreement.PublicKey(rawRepresentation: record.publicKey)
            records[identity(record.publicKey)] = record
        }
        guard records.count <= 1000 else { throw HistoryError.oversizedRecord }
        var raw = [identity(localKey): localKey]
        var recoveredBundle = false
        // Any already connected Mac can relay known clipboard keys to a newly joined Mac.
        // The original source Mac need not come online again for each later device.
        for (sender, record) in records {
            guard sender == ownID || approvedPeers?.contains(sender) != false else { continue }
            guard let envelope = record.envelopes[ownID] else { continue }
            let wrapper = try wrappingKey(privateKey: pairingKey, remote: record.publicKey, sender: sender, recipient: ownID)
            let payload = try wrapper.open(envelope)
            guard payload.count <= 150_000 else { throw HistoryError.oversizedRecord }
            let bundle = try JSONDecoder().decode([String: Data].self, from: payload)
            guard bundle.count <= 1000 else { throw HistoryError.oversizedRecord }
            if !bundle.isEmpty { recoveredBundle = true }
            for (id, key) in bundle {
                guard key.count == 32, identity(key) == id else { throw HistoryError.corruptRecord }
                raw[id] = key
            }
        }
        let peers = Set(records.keys).subtracting([ownID])
        // An authenticated self-envelope survives updates and moves. A new Mac
        // joining an occupied folder must not acquire this marker just by retrying.
        let waiting = approvedPeers != nil && !peers.isEmpty && !recoveredBundle
        let previous = records[ownID], keyIDs = raw.keys.sorted()
        var own = previous ?? DeviceKey(version: 1, publicKey: publicKey, keyIDs: [], envelopes: [:])
        let bundleChanged = own.keyIDs != keyIDs
        own.keyIDs = keyIDs
        // Stop publishing envelopes for keys removed from the roster. Previous
        // downloads cannot be revoked by editing the current envelopes.
        own.envelopes = own.envelopes.filter { records[$0.key] != nil }
        records[ownID] = own
        let bundle = try JSONEncoder().encode(raw)
        for (recipient, record) in records {
            if recipient == ownID && waiting { continue }
            guard recipient == ownID || approvedPeers?.contains(recipient) != false else { continue }
            if !bundleChanged, own.envelopes[recipient] != nil, approvedPeers == nil { continue }
            let wrapper = try wrappingKey(privateKey: pairingKey, remote: record.publicKey, sender: ownID, recipient: recipient)
            // Legacy envelopes are preserved unchanged for recovery. After approval a
            // recipient can still have an older bundle despite unchanged global keyIDs.
            if !bundleChanged, let existing = own.envelopes[recipient],
               let previousBundle = try? JSONDecoder().decode([String: Data].self, from: wrapper.open(existing)),
               previousBundle == raw { continue }
            own.envelopes[recipient] = try wrapper.seal(bundle)
        }
        if allowPublishing && (previous == nil || bundleChanged || previous?.envelopes != own.envelopes) {
            try await provider.uploadKey(name: name(publicKey), bytes: JSONEncoder().encode(own))
        }
        var vault = try CloudVault(raw: raw)
        if let approvedPeers {
            vault.pendingPeers = peers.subtracting(approvedPeers)
            vault.awaitingApproval = waiting
        }
        try drive?.didPrepareKeys(peers: peers.subtracting(vault.pendingPeers))
        return vault
    }
    private(set) var pendingPeers: Set<String> = []
    private(set) var awaitingApproval = false

    init(raw: [String: Data], primary: String? = nil) throws {
        guard let first = primary ?? raw.keys.min(), raw[first] != nil else { throw HistoryError.corruptRecord }
        keys = try raw.mapValues { try Vault(rawKey: $0) }
        self.primary = first
        needsPeerApproval = primary == nil
    }
    func seal(_ data: Data) throws -> Data { Data([2]) + Data(primary.utf8) + (try keys[primary]!.seal(data)) }
    func open(_ data: Data) throws -> Data {
        if data.first == 2 {
            guard data.count > 65, let id = String(data: data[1..<65], encoding: .utf8), let key = keys[id] else {
                guard needsPeerApproval else { throw HistoryError.invalidOperation }
                throw LentaError.message(L10n.tr("Подтвердите обмен ключами на обоих Mac."))
            }
            return try key.open(Data(data.dropFirst(65)))
        }
        // 0.2.3 objects used local keys; wrapping those keys preserves existing cloud history.
        guard needsPeerApproval else { throw HistoryError.corruptRecord }
        for id in keys.keys.sorted() { if let plain = try? keys[id]!.open(data) { return plain } }
        throw LentaError.message(L10n.tr("Не удалось прочитать запись. Для первого обмена запустите Lenta на остальных Mac."))
    }
}
