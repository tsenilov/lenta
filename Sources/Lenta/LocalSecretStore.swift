import Foundation
import Darwin
import LentaCore

/// Credentials stay on this Mac. No Apple account, Keychain or network is involved.
@MainActor protocol SecretStore: AnyObject {
    func get(_ account: String) throws -> Data?
    func set(_ data: Data, account: String) throws
    func remove(_ account: String) throws
}

@MainActor final class MemorySecretStore: SecretStore {
    private var values: [String: Data] = [:]
    func get(_ account: String) throws -> Data? { values[account] }
    func set(_ data: Data, account: String) throws { values[account] = data }
    func remove(_ account: String) throws { values.removeValue(forKey: account) }
}

@MainActor final class LocalSecretStore: SecretStore {
    private static let maximumEnvelopeBytes = 64_000_000
    let directory: URL
    private let cipher: Vault
    private let manager = FileManager.default
    init(directory: URL) throws {
        self.directory = directory
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try manager.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw LentaError.message(L10n.tr("Папка локального хранилища недоступна."))
        }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let lock = Darwin.open(directory.appendingPathComponent("store.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw LentaError.message(L10n.tr("Не удалось открыть локальное хранилище.")) }
        defer { Darwin.close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw LentaError.message(L10n.tr("Локальное хранилище занято.")) }
        defer { flock(lock, LOCK_UN) }
        let keyURL = directory.appendingPathComponent("master.key")
        let key: Data
        if manager.fileExists(atPath: keyURL.path) {
            guard try manager.attributesOfItem(atPath: keyURL.path)[.type] as? FileAttributeType == .typeRegular else {
                throw LentaError.message(L10n.tr("Недопустимый файл локального ключа."))
            }
            key = try BoundedFile.read(keyURL,maximumBytes:32)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        } else {
            let files = try manager.contentsOfDirectory(atPath: directory.path)
            guard files.allSatisfy({ $0 == "store.lock" }) else {
                throw LentaError.message(L10n.tr("Локальный ключ отсутствует. Существующие данные сохранены; восстановите папку Local из резервной копии."))
            }
            key = try Vault.randomKey()
            try key.write(to: keyURL, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        }
        cipher = try Vault(rawKey: key)
    }
    private func url(_ account: String) throws -> URL {
        guard !account.isEmpty, account.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw LentaError.message(L10n.tr("Недопустимое имя локального секрета."))
        }
        return directory.appendingPathComponent(account + ".secret")
    }
    func get(_ account: String) throws -> Data? {
        try reader(for: account)()
    }

    // Export only the validated location and immutable cipher for a single
    // record. The store and all mutations remain on the main actor.
    func reader(for account: String) throws -> @Sendable () throws -> Data? {
        let file = try url(account)
        let limit = Self.maximumEnvelopeBytes
        return { [cipher] in
            let manager = FileManager.default
            guard manager.fileExists(atPath: file.path) else { return nil }
            guard try manager.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular else {
                throw LentaError.message(L10n.tr("Недопустимый файл локального секрета."))
            }
            return try cipher.open(BoundedFile.read(file, maximumBytes: limit))
        }
    }
    func set(_ data: Data, account: String) throws {
        let file = try url(account)
        guard data.count <= Self.maximumEnvelopeBytes else { throw HistoryError.oversizedRecord }
        let envelope = try cipher.seal(data)
        guard envelope.count <= Self.maximumEnvelopeBytes else { throw HistoryError.oversizedRecord }
        try envelope.write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    func remove(_ account: String) throws {
        let file = try url(account)
        if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
    }
}
