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
/// Auto-enrolment trusts the signed-in account's device roster; a malicious roster service
/// is outside this alpha's threat model. Never upload a plaintext clipboard key.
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
    static func identity(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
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
    @MainActor static func prepare(localKey: Data, pairingKey: P256.KeyAgreement.PrivateKey, provider: any AutomaticSyncProvider) async throws -> CloudVault {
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
        // Any already connected Mac can relay known clipboard keys to a newly joined Mac.
        // The original source Mac need not come online again for each later device.
        for (sender, record) in records {
            guard let envelope = record.envelopes[ownID] else { continue }
            let wrapper = try wrappingKey(privateKey: pairingKey, remote: record.publicKey, sender: sender, recipient: ownID)
            let payload = try wrapper.open(envelope)
            guard payload.count <= 150_000 else { throw HistoryError.oversizedRecord }
            let bundle = try JSONDecoder().decode([String: Data].self, from: payload)
            guard bundle.count <= 1000 else { throw HistoryError.oversizedRecord }
            for (id, key) in bundle {
                guard key.count == 32, identity(key) == id else { throw HistoryError.corruptRecord }
                raw[id] = key
            }
        }
        let previous = records[ownID], keyIDs = raw.keys.sorted()
        var own = previous ?? DeviceKey(version: 1, publicKey: publicKey, keyIDs: [], envelopes: [:])
        let bundleChanged = own.keyIDs != keyIDs
        own.keyIDs = keyIDs
        // Stop publishing envelopes for keys removed from the roster. Previous
        // downloads cannot be revoked by editing the current envelopes.
        own.envelopes = own.envelopes.filter { records[$0.key] != nil }
        records[ownID] = own
        let bundle = try JSONEncoder().encode(raw)
        for (recipient, record) in records where bundleChanged || own.envelopes[recipient] == nil {
            let wrapper = try wrappingKey(privateKey: pairingKey, remote: record.publicKey, sender: ownID, recipient: recipient)
            own.envelopes[recipient] = try wrapper.seal(bundle)
        }
        if previous == nil || bundleChanged || previous?.envelopes != own.envelopes {
            try await provider.uploadKey(name: name(publicKey), bytes: JSONEncoder().encode(own))
        }
        let vault = try CloudVault(raw: raw)
        try (provider as? GoogleDriveProvider)?.didPrepareKeys(peers: Set(records.keys).subtracting([ownID]))
        return vault
    }
    init(raw: [String: Data]) throws {
        guard let first = raw.keys.sorted().first else { throw HistoryError.corruptRecord }
        keys = try raw.mapValues { try Vault(rawKey: $0) }; primary = first
    }
    func seal(_ data: Data) throws -> Data { Data([2]) + Data(primary.utf8) + (try keys[primary]!.seal(data)) }
    func open(_ data: Data) throws -> Data {
        if data.first == 2 {
            guard data.count > 65, let id = String(data: data[1..<65], encoding: .utf8), let key = keys[id] else {
                throw LentaError.message(L10n.tr("Ожидаем первое подключение другого Mac. Запустите на нём Lenta с интернетом; обмен ключами произойдёт автоматически."))
            }
            return try key.open(Data(data.dropFirst(65)))
        }
        // 0.2.3 objects used local keys; wrapping those keys preserves existing cloud history.
        for id in keys.keys.sorted() { if let plain = try? keys[id]!.open(data) { return plain } }
        throw LentaError.message(L10n.tr("Не удалось прочитать запись. Для первого обмена запустите Lenta на остальных Mac."))
    }
}
