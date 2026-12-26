import CryptoKit
import Darwin
import Foundation
import LentaCore

/// The encrypted vault-key record is the only commit point. Before publication
/// Journal is authoritative. Afterwards, Journal-v3 is authoritative. Preserve
/// the original encrypted files for recovery, including interrupted restores.
struct JournalMigration: Sendable {
    enum Checkpoint: Equatable {
        case intent, record, verified, committed
    }

    let local: URL
    let master: Vault
    private var original: URL { local.appendingPathComponent(JournalGeneration.original.rawValue, isDirectory: true) }
    private var migrated: URL { local.appendingPathComponent(JournalGeneration.migrated.rawValue, isDirectory: true) }
    private var keyFile: URL { local.appendingPathComponent("vault-key.secret") }
    private var pending: URL { local.appendingPathComponent("vault-key-migration.secret") }
    private let intentPrefix = Data("org.lenta.journal.migration/v3".utf8)

    func openAsync() async throws -> HistoryKeys {
        let job = Task.detached(priority: .userInitiated) { try open() }
        return try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
    }

    func open(checkpoint: (Checkpoint) throws -> Void = { _ in }) throws -> HistoryKeys {
        let root = try directory(local)
        defer { close(root) }
        guard flock(root, LOCK_EX | LOCK_NB) == 0 else {
            throw LentaError.message(L10n.tr("Локальное хранилище занято."))
        }
        let current = try keyRecord()
        let keys = try HistoryKeys(record: current)
        let intent = try pendingRecord()
        if let expected = keys.originalInventory {
            // A pre-upgrade process can still have the old key in memory.
            // Every normal append and purge changes the set of immutable names.
            let active = try directory(migrated)
            defer { close(active) }
            guard try inventory(records(in: original)) == expected else { throw conflict }
            if let intent {
                guard intent == current else { throw conflict }
                try finish(root)
            }
            return keys
        }
        if keys.journalKey != keys.cloudSeed {
            guard intent == nil, !exists(migrated) else { throw conflict }
            return keys
        }

        let oldCipher = try Vault(rawKey: keys.journalKey)
        if !exists(original) {
            // 0.5.46 could stop between writing its first 32-byte key and
            // creating Journal. Never infer that state from an unreadable or
            // linked directory, or when metadata suggests a populated profile.
            let initialFiles: Set<String> = ["master.key", "store.lock", "vault-key.secret"]
            let files = try FileManager.default.contentsOfDirectory(atPath: local.path)
            guard intent == nil, files.allSatisfy({ name in
                if initialFiles.contains(name) { return true }
                let suffix = String(name.dropFirst(".write-".count))
                return name.hasPrefix(".write-") && UUID(uuidString: suffix)?.uuidString == suffix
            }) else { throw conflict }
            guard mkdir(original.path, 0o700) == 0 else { throw posixError }
            try sync(root)
        }
        let names = try records(in: original)
        let digest = inventory(names)
        let next: Data
        if let intent {
            let resumed = try HistoryKeys(record: intent)
            guard resumed.originalInventory == digest, resumed.cloudSeed == keys.cloudSeed else { throw conflict }
            next = intent
        } else {
            // A stale backup of just the key must never overwrite a later journal.
            guard !exists(migrated) else { throw conflict }
            if let first = names.first {
                _ = try readOperation(first, from: original, using: oldCipher)
            }
            next = try Data([3]) + Vault.randomKey() + keys.cloudSeed + digest
            _ = try HistoryKeys(record: next)
            try publish(intentPrefix + next, to: pending, exclusive: true)
            try sync(root)
            try checkpoint(.intent)
        }
        let candidate = try HistoryKeys(record: next)
        let newCipher = try Vault(rawKey: candidate.journalKey)
        if mkdir(migrated.path, 0o700) != 0, errno != EEXIST { throw posixError }
        let destination = try directory(migrated)
        defer { close(destination) }
        guard fchmod(destination, 0o700) == 0 else { throw posixError }

        // A stopped copy may have already published some encrypted files.
        // Never replace these in place. Verify each of them on every retry.
        for name in names {
            try Task.checkCancellation()
            let url = migrated.appendingPathComponent(name)
            if !exists(url) {
                try autoreleasepool {
                    let operation = try readOperation(name, from: original, using: oldCipher)
                    let bytes = try OperationCodec.encode(operation, cipher: newCipher)
                    try PrivateFile.stage(bytes, to: url, sync: true).publish(createOnly: true)
                }
            }
            try checkpoint(.record)
        }
        try verify(names, oldCipher: oldCipher, newCipher: newCipher)
        try sync(destination)
        try sync(root)
        try checkpoint(.verified)
        try Task.checkCancellation()
        guard try records(in: original) == names, try records(in: migrated) == names,
              try keyRecord() == current,
              try pendingRecord() == next else { throw conflict }

        // Flush the new key and its directory entry before retiring the intent.
        try publish(next, to: keyFile, exclusive: false)
        try sync(root)
        try checkpoint(.committed)
        guard try keyRecord() == next else { throw HistoryError.corruptRecord }
        try finish(root)
        return candidate
    }

    // Distinct spellings of a UUID can refer to the same operation. Just
    // like HistorySession.replay, reject contradictory aliases before purging.
    private func verify(_ names: [String], oldCipher: Vault, newCipher: Vault) throws {
        var seen = [UUID: String]()
        for name in names {
            try Task.checkCancellation()
            try autoreleasepool {
                let operation = try readOperation(name, from: original, using: oldCipher)
                if let alias = seen[operation.id] {
                    guard try readOperation(alias, from: original, using: oldCipher) == operation else {
                        throw HistoryError.identityCollision
                    }
                }
                seen[operation.id] = name
                guard try readOperation(name, from: migrated, using: newCipher) == operation else {
                    throw HistoryError.identityCollision
                }
            }
        }
    }

    private func pendingRecord() throws -> Data? {
        guard let bytes = try PrivateFile.read(pending, limit: 256) else { return nil }
        let record = try master.open(bytes)
        guard record.starts(with: intentPrefix) else { throw HistoryError.corruptRecord }
        return Data(record.dropFirst(intentPrefix.count))
    }

    private func keyRecord() throws -> Data {
        guard let bytes = try PrivateFile.read(keyFile, limit: 256) else { throw HistoryError.corruptRecord }
        return try master.open(bytes)
    }

    private func publish(_ value: Data, to url: URL, exclusive: Bool) throws {
        try PrivateFile.stage(master.seal(value), to: url, sync: true).publish(createOnly: exclusive)
    }

    private func finish(_ root: Int32) throws {
        guard unlink(pending.path) == 0 else { throw posixError }
        try sync(root)
    }

    private func readOperation(_ name: String, from folder: URL, using cipher: Vault) throws -> HistoryOperation {
        let bytes = try BoundedFile.read(folder.appendingPathComponent(name),
                                         maximumBytes: OperationCodec.maximumBytes, requireSingleLink: true)
        return try OperationCodec.decode(bytes, name: name, cipher: cipher)
    }

    private func records(in folder: URL) throws -> [String] {
        let fd = try directory(folder)
        defer { close(fd) }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { OperationCodec.identity(from: $0) != nil }.sorted()
    }

    private func inventory(_ names: [String]) -> Data {
        Data(SHA256.hash(data: Data(names.joined(separator: "\n").utf8)))
    }

    private func directory(_ url: URL) throws -> Int32 {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw posixError }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid() else {
            close(fd)
            throw HistoryError.corruptRecord
        }
        return fd
    }

    private func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 || errno != ENOENT
    }

    private func sync(_ fd: Int32) throws {
        while fsync(fd) != 0 {
            if errno != EINTR { throw posixError }
        }
    }

    private var conflict: LentaError {
        .message(L10n.tr("Журналы расходятся. Сохраните копию папки Local перед восстановлением всей папки из одной резервной копии."))
    }

    private var posixError: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
