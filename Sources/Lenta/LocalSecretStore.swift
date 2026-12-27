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

enum JournalGeneration: String, Sendable {
    case original = "Journal"
    case migrated = "Journal-v3"

    // A previous client inspects restore-pending before decoding its key.
    // Keep restore intents for the migrated journal out of its namespace.
    var restoreAccount: String { self == .original ? "restore-pending" : "restore-pending-v3" }
}

/// One authenticated record prevents partial initialization or a missing seed
/// from silently turning a new profile into a legacy one.
struct HistoryKeys: Sendable {
    let journalKey: Data
    let cloudSeed: Data

    let originalInventory: Data?
    var generation: JournalGeneration { originalInventory == nil ? .original : .migrated }
    var journalName: String { generation.rawValue }

    init(record: Data) throws {
        if record.count == 32 {
            // Only JournalMigration may open a legacy journal with this key.
            originalInventory = nil
            journalKey = record
            cloudSeed = record
            return
        }
        switch (record.first, record.count) {
        case (2, 65): originalInventory = nil
        case (3, 97): originalInventory = Data(record.suffix(32))
        default: throw HistoryError.corruptRecord
        }
        journalKey = Data(record.dropFirst().prefix(32))
        cloudSeed = Data(record.dropFirst(33).prefix(32))
        guard journalKey != cloudSeed else { throw HistoryError.corruptRecord }
    }
}

@MainActor final class LocalSecretStore: SecretStore {
    private static let maximumEnvelopeBytes = 64_000_000
    let directory: URL
    private let cipher: Vault
    let receiptReader: ReceiptReader
    init(directory: URL) throws {
        self.directory = directory
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let root = Darwin.open(directory.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard root >= 0 else { throw LentaError.message(L10n.tr("Папка локального хранилища недоступна.")) }
        defer { Darwin.close(root) }
        var info = stat()
        guard fstat(root, &info) == 0, info.st_uid == geteuid(), fchmod(root, 0o700) == 0 else {
            throw LentaError.message(L10n.tr("Папка локального хранилища недоступна."))
        }
        let lock = openat(root, "store.lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard lock >= 0 else { throw LentaError.message(L10n.tr("Не удалось открыть локальное хранилище.")) }
        defer { Darwin.close(lock) }
        try PrivateFile.secure(lock)
        guard flock(lock, LOCK_EX) == 0 else { throw LentaError.message(L10n.tr("Локальное хранилище занято.")) }
        defer { flock(lock, LOCK_UN) }
        let keyURL = directory.appendingPathComponent("master.key")
        let key: Data
        if let saved = try PrivateFile.read(keyURL, limit: 32) {
            key = saved
        } else {
            let files = try manager.contentsOfDirectory(atPath: directory.path)
            guard files.allSatisfy({ $0 == "store.lock" }) else {
                throw LentaError.message(L10n.tr("Локальный ключ отсутствует. Существующие данные сохранены; восстановите папку Local из резервной копии."))
            }
            key = try Vault.randomKey()
            try PrivateFile.write(key, to: keyURL, createOnly: true)
        }
        cipher = try Vault(rawKey: key)
        receiptReader = ReceiptReader(directory: directory, cipher: cipher)
        PrivateFile.clearAbandonedOCR(in: directory, root: root)
    }
    func historyKeys() throws -> HistoryKeys {
        let account = "vault-key"
        if let record = try get(account) { return try HistoryKeys(record: record) }

        // Listing also detects an empty journal or dangling link. An unreadable
        // directory is never evidence that this is a fresh profile.
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        // Preferences can be provisioned before the first journal opens.
        let bootstrap = ["master.key", "store.lock", "drive-location.secret", "devices.secret", "collections.secret"]
        guard names.allSatisfy({ bootstrap.contains($0) || $0.hasPrefix(".write-") }) else {
            throw LentaError.message(L10n.tr("Ключ истории отсутствует. Архив сохранён и не заменён."))
        }
        let record = try Data([2]) + Vault.randomKey() + Vault.randomKey()
        let keys = try HistoryKeys(record: record)
        // Sync the staged file and publish exclusively. A competing initializer
        // cannot replace the winning pair. A retry reads the committed record.
        try PrivateFile.write(cipher.seal(record), to: url(account), createOnly: true)
        return keys
    }

    func prepareJournal() throws -> JournalMigration {
        let keys = try historyKeys()
        let other: JournalGeneration = keys.generation == .original ? .migrated : .original
        guard try get(other.restoreAccount) == nil else { throw HistoryError.corruptRecord }
        try ArchiveRestoreTransaction.recover(local: directory, store: self, generation: keys.generation)
        return JournalMigration(local: directory, master: cipher)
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
            guard let bytes = try PrivateFile.read(file, limit: limit) else { return nil }
            return try cipher.open(bytes)
        }
    }
    /// The worker seals and writes its private temporary file. Only the owning
    /// actor can make it visible after checking the current index generation.
    func stage(_ data: Data, account: String) async throws -> StagedSecret {
        let target = try url(account)
        let limit = Self.maximumEnvelopeBytes
        return try await Task.detached(priority: .utility) { [cipher] in
            guard data.count <= limit else { throw HistoryError.oversizedRecord }
            let envelope = try cipher.seal(data)
            guard envelope.count <= limit else { throw HistoryError.oversizedRecord }
            return try PrivateFile.stage(envelope, to: target)
        }.value
    }

    func set(_ data: Data, account: String) throws {
        let file = try url(account)
        guard data.count <= Self.maximumEnvelopeBytes else { throw HistoryError.oversizedRecord }
        let envelope = try cipher.seal(data)
        guard envelope.count <= Self.maximumEnvelopeBytes else { throw HistoryError.oversizedRecord }
        try PrivateFile.write(envelope, to: file)
    }
    func remove(_ account: String) throws {
        let file = try url(account)
        guard unlink(file.path) == 0 || errno == ENOENT else { throw PrivateFile.failure }
    }
}

// Validate the opened object before reading or adjusting permissions. This
// prevents accidental links and permission leaks, not same-user malware.
enum PrivateFile {
    static var failure: LentaError { .message(L10n.tr("Недопустимый файл локального секрета.")) }

    static func secure(_ fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else { throw failure }
        if info.st_mode & 0o7777 != 0o600 && fchmod(fd, 0o600) != 0 { throw failure }
    }

    static func read(_ url: URL, limit: Int) throws -> Data? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw failure
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        try secure(fd)
        var data = Data()
        while let part = try handle.read(upToCount: min(65536, limit - data.count + 1)), !part.isEmpty {
            try Task.checkCancellation()
            guard part.count <= limit - data.count else { throw HistoryError.oversizedRecord }
            data.append(part)
        }
        return data
    }

    @MainActor static func write(_ data: Data, to url: URL, createOnly: Bool = false) throws {
        let staged = try stage(data, to: url, sync: createOnly)
        try staged.publish(createOnly: createOnly)
    }

    private static let ocrPrefix = ".ocr-write-"

    // A staged OCR save holds an exclusive lock from creation until publication
    // or discard. Never reclaim a live save, user files or ordinary key writes.
    static func clearAbandonedOCR(in directory: URL, root: Int32) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix(ocrPrefix) {
            let suffix = String(name.dropFirst(ocrPrefix.count))
            guard UUID(uuidString: suffix)?.uuidString == suffix else { continue }
            let fd = openat(root, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | O_EXLOCK)
            guard fd >= 0 else { continue }
            defer { Darwin.close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
                  info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o7777 == 0o600 else { continue }
            _ = unlinkat(root, name, 0)
        }
    }

    static func stage(_ data: Data, to url: URL, sync: Bool = false) throws -> StagedSecret {
        let ocr = url.lastPathComponent == "ocr-index.secret"
        let tmp = url.deletingLastPathComponent().appendingPathComponent((ocr ? ocrPrefix : ".write-") + UUID().uuidString)
        let flags = O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW
        let fd = Darwin.open(tmp.path, ocr ? flags | O_EXLOCK | O_NONBLOCK : flags, 0o600)
        guard fd >= 0 else { throw failure }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var prepared = false
        defer {
            if !prepared { try? handle.close(); _ = unlink(tmp.path) }
        }
        try secure(fd)
        try handle.write(contentsOf: data)
        if sync { try handle.synchronize() }
        if !ocr { try handle.close() }
        prepared = true
        return StagedSecret(temp: tmp, destination: url, lock: ocr ? handle : nil)
    }
}

/// A unique one-shot file. Dropping an obsolete save cannot replace a newer snapshot.
final class StagedSecret: Sendable {
    private let temp: URL
    private let destination: URL

    private let lock: FileHandle?

    fileprivate init(temp: URL, destination: URL, lock: FileHandle?) {
        self.lock = lock
        self.temp = temp
        self.destination = destination
    }

    deinit { _ = unlink(temp.path) }

    func publish(createOnly: Bool = false) throws {
        guard renamex_np(temp.path, destination.path, createOnly ? UInt32(RENAME_EXCL) : 0) == 0 else {
            throw PrivateFile.failure
        }
        try lock?.close()
    }
}
