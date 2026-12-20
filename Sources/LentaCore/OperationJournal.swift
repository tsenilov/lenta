import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum HistoryError: Error, LocalizedError, Equatable {
    case invalidOperation, unsupportedContent, oversizedRecord, corruptRecord, identityCollision, syncInProgress
    public var errorDescription: String? {
        switch self {
        case .invalidOperation: return L10n.tr("Неверный формат записи истории.")
        case .unsupportedContent: return L10n.tr("Неподдерживаемый тип содержимого.")
        case .oversizedRecord: return L10n.tr("Запись превышает допустимый размер. Изображения — до 100 МБ, текст — до 2 МБ.")
        case .corruptRecord: return L10n.tr("Запись повреждена или ключ шифрования не подходит.")
        case .identityCollision: return L10n.tr("Две разные записи имеют один идентификатор. Обмен остановлен.")
        case .syncInProgress: return L10n.tr("Обмен уже выполняется.")
        }
    }
}

public protocol EnvelopeCipher: Sendable {
    func seal(_ data: Data) throws -> Data
    func open(_ data: Data) throws -> Data
}

public enum OperationCodec {
    static let maximumPurgeIDs = 10_000
    public static let maximumBytes = 140_000_000
    public static let maximumRepresentationBytes = 100_000_000
    public static let maximumTextBytes = 2_000_000
    private static let allowedTypes: Set<String> = ["public.utf8-plain-text", "public.rtf", "public.html", "public.png", "public.tiff", "public.url", "public.jpeg", "public.heic", "com.compuserve.gif", "org.webmproject.webp", "com.adobe.pdf"]
    public static func filename(_ id: UUID) -> String { "lenta-v1-\(id.uuidString).bin" }
    public static func identity(from filename: String) -> UUID? {
        guard filename.hasPrefix("lenta-v1-"), filename.hasSuffix(".bin") else { return nil }
        return UUID(uuidString: String(filename.dropFirst(9).dropLast(4)))
    }
    public static func validate(_ operation: HistoryOperation) throws {
        guard operation.stamp.counter > 0, operation.stamp.counter < UInt64.max - 1,
              !operation.stamp.device.isEmpty, operation.stamp.device.utf8.count <= 128 else { throw HistoryError.invalidOperation }
        switch operation.change {
        case .insert(let content):
            guard content.text.utf8.count <= maximumTextBytes,
                  content.payloadBytes <= maximumRepresentationBytes,
                  content.source.utf8.count <= 4096, (content.sourceBundleID?.utf8.count ?? 0) <= 256, content.deviceName.utf8.count <= 4096,
                  content.fingerprint.utf8.count <= 256,
                  content.copiedAt.timeIntervalSince1970.isFinite else { throw HistoryError.oversizedRecord }
            guard content.items.count <= 32, (content.unresolvedImages ?? 0) >= 0, (content.unresolvedImages ?? 0) <= 10000 else { throw HistoryError.invalidOperation }
            guard content.items.reduce(0, { $0 + ($1.text?.utf8.count ?? 0) }) <= maximumTextBytes else { throw HistoryError.oversizedRecord }
            for item in content.items {
                guard Set(item.representations.keys).isSubset(of: allowedTypes) else { throw HistoryError.unsupportedContent }
                guard (item.text?.utf8.count ?? 0) <= maximumTextBytes, (item.fileName?.utf8.count ?? 0) <= 1024 else { throw HistoryError.oversizedRecord }
            }
        case .title(let string), .collection(let string):
            guard string.utf8.count <= 8192 else { throw HistoryError.oversizedRecord }
        case .touch(let date):
            guard date.timeIntervalSince1970.isFinite else { throw HistoryError.invalidOperation }
        case .purge(let ids):
            guard ids.count <= maximumPurgeIDs else { throw HistoryError.oversizedRecord }
        case .favorite, .delete: break
        }
    }
    // Escaping "/" can double Base64 payloads, depending on the attachment's bytes.
    // Both forms are valid JSON and readable by existing journals and backup readers.
    static func storageEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return encoder
    }

    public static func encode(_ operation: HistoryOperation, cipher: any EnvelopeCipher) throws -> Data {
        try validate(operation)
        let plaintext = try storageEncoder().encode(operation)
        guard plaintext.count < maximumBytes - 128 else { throw HistoryError.oversizedRecord }
        let encrypted = try cipher.seal(plaintext)
        guard encrypted.count <= maximumBytes else { throw HistoryError.oversizedRecord }
        return encrypted
    }
    public static func decode(_ bytes: Data, name: String, cipher: any EnvelopeCipher) throws -> HistoryOperation {
        guard bytes.count <= maximumBytes else { throw HistoryError.oversizedRecord }
        let operation: HistoryOperation
        do { operation = try JSONDecoder().decode(HistoryOperation.self, from: cipher.open(bytes)) }
        catch { throw HistoryError.corruptRecord }
        guard identity(from: name) == operation.id else { throw HistoryError.identityCollision }
        try validate(operation)
        return operation
    }
}

@MainActor public protocol OperationJournal {
    func load() throws -> [HistoryOperation]
    func append(_ operation: HistoryOperation) throws
}

// One immutable encrypted file per mutation. Never rewrites all clipboard history
// on each copy. A failed append leaves the in-memory state unchanged.
@MainActor public protocol CompactableJournal: OperationJournal {
    func discard(_ ids: Set<UUID>) throws
}

@MainActor public protocol AsyncOperationJournal: OperationJournal {
    func appendAsync(_ operation: HistoryOperation) async throws
    func discardAsync(_ ids: Set<UUID>) async throws
}

/// A successful load returns every operation still present in the journal.
protocol FullyEnumeratedJournal: OperationJournal {}

@MainActor public final class EncryptedFileJournal: CompactableJournal, AsyncOperationJournal, FullyEnumeratedJournal {
    public let directory: URL
    private let cipher: any EnvelopeCipher
    private let manager = FileManager.default
    private let worker = DispatchQueue(label: "Lenta.Journal", qos: .userInitiated)
    // Replace only after a complete load, so retries can still locate restored files.
    private var aliasesByID: [UUID: [URL]] = [:]

    nonisolated private static func discardFiles(_ ids: Set<UUID>, in directory: URL, aliases: [UUID: [URL]]) throws {
        let manager = FileManager.default
        for id in ids {
            let canonical = directory.appendingPathComponent(OperationCodec.filename(id))
            if manager.fileExists(atPath: canonical.path) { try manager.removeItem(at: canonical) }
            for alias in aliases[id] ?? [] where manager.fileExists(atPath: alias.path) {
                try manager.removeItem(at: alias)
            }
        }
    }

    public func appendAsync(_ operation: HistoryOperation) async throws {
        let directory = directory, cipher = cipher
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            worker.async {
                do { try Self.write(operation, directory: directory, cipher: cipher); continuation.resume() }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
    public func discardAsync(_ ids: Set<UUID>) async throws {
        let directory = directory, aliases = aliasesByID
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            worker.async {
                do {
                    try Self.discardFiles(ids, in: directory, aliases: aliases)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    // A successful install consumes the staging name in the same atomic operation.
    nonisolated static func installWithoutReplacing(_ source: URL, at destination: URL) throws -> Bool {
        #if canImport(Darwin)
        let (result, failure) = source.path.withCString { from in
            destination.path.withCString { to in
                let result = renamex_np(from, to, UInt32(RENAME_EXCL))
                return (result, errno)
            }
        }
        #else
        typealias RenameAt2 = @convention(c) (CInt, UnsafePointer<CChar>, CInt, UnsafePointer<CChar>, UInt32) -> CInt
        // Glibc's Swift module does not always expose this GNU extension.
        guard let symbol = dlsym(nil, "renameat2") else { throw POSIXError(.ENOSYS) }
        let renameAt2 = unsafeBitCast(symbol, to: RenameAt2.self)
        let renameNoReplace: UInt32 = 1 // Linux RENAME_NOREPLACE
        let (result, failure) = source.path.withCString { from in
            destination.path.withCString { to in
                let result = renameAt2(AT_FDCWD, from, AT_FDCWD, to, renameNoReplace)
                return (result, errno)
            }
        }
        #endif
        if result == 0 { return true }
        if failure == EEXIST { return false }
        throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
    }

    nonisolated private static func syncDirectory(_ directory: URL) throws {
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = close(descriptor) }
        while fsync(descriptor) != 0 {
            let failure = errno
            if failure != EINTR { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }
        }
    }

    nonisolated private static func write(_ operation: HistoryOperation, directory: URL, cipher: any EnvelopeCipher) throws {
        let manager = FileManager.default
        let filename = OperationCodec.filename(operation.id), url = directory.appendingPathComponent(filename)
        func verifyExisting() throws {
            let bytes = try BoundedFile.read(url, maximumBytes: OperationCodec.maximumBytes)
            let existing = try OperationCodec.decode(bytes, name: filename, cipher: cipher)
            guard existing == operation else { throw HistoryError.identityCollision }
        }
        if manager.fileExists(atPath: url.path) {
            try verifyExisting()
            try syncDirectory(directory)
            return
        }
        let data = try OperationCodec.encode(operation, cipher: cipher)
        let temporary = directory.appendingPathComponent(".lenta-journal-\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { try? manager.removeItem(at: temporary) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard fchmod(descriptor, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        if try !installWithoutReplacing(temporary, at: url) {
            try manager.removeItem(at: temporary)
            try verifyExisting()
        }
        try syncDirectory(directory)
    }
    public init(directory: URL, cipher: any EnvelopeCipher) throws {
        self.directory = directory; self.cipher = cipher
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }
    public func load() throws -> [HistoryOperation] {
        let result = try Self.read(directory: directory, cipher: cipher)
        aliasesByID = result.aliases
        return result.operations
    }

    /// Only used when opening a fresh journal, before any writer is attached.
    func initialRecords() async throws -> [HistoryOperation] {
        let result = try await Self.readInitial(directory: directory, cipher: cipher)
        aliasesByID = result.aliases
        return result.operations
    }

    private struct Record: Sendable {
        let url: URL
        let name: String
        let alias: URL?

        init?(_ url: URL) {
            let name = url.lastPathComponent
            guard let id = OperationCodec.identity(from: name) else { return nil }
            self.url = url
            self.name = name
            alias = name == OperationCodec.filename(id) ? nil : url
        }

        func decode(cipher: any EnvelopeCipher) throws -> HistoryOperation {
            let bytes = try BoundedFile.readJournalRecord(url)
            return try OperationCodec.decode(bytes, name: name, cipher: cipher)
        }
    }

    private struct Load: Sendable {
        var operations: [HistoryOperation] = []
        var aliases: [UUID: [URL]] = [:]

        mutating func append(_ operation: HistoryOperation, alias: URL?) {
            operations.append(operation)
            if let alias { aliases[operation.id, default: []].append(alias) }
        }
    }

    private enum PartialRecord: Sendable {
        case decoded(HistoryOperation, alias: URL?)
        case deferred(Record)

        init?(_ url: URL, cipher: any EnvelopeCipher) throws {
            guard let record = Record(url) else { return nil }
            let bytes: Data
            do {
                bytes = try BoundedFile.readJournalRecord(url, maximumBytes: 1_048_576)
            } catch HistoryError.oversizedRecord {
                self = .deferred(record)
                return
            }
            let operation = try OperationCodec.decode(bytes, name: record.name, cipher: cipher)
            self = .decoded(operation, alias: record.alias)
        }
    }

    private nonisolated static func readInitial(directory: URL, cipher: any EnvelopeCipher) async throws -> Load {
        try Task.checkCancellation()
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var result = Load()
        result.operations.reserveCapacity(files.count)
        // Group small files to amortize scheduling. Bound actual bytes read per worker
        // even if a file grows, and decode larger attachments alone after all workers join.
        let chunk = 64, batch = 4 * chunk
        for start in stride(from: 0, to: files.count, by: batch) {
            let end = min(start + batch, files.count)
            let parts = try await withThrowingTaskGroup(of: (Int, [PartialRecord]).self) { group in
                for offset in stride(from: start, to: end, by: chunk) {
                    let urls = files[offset..<min(offset + chunk, end)]
                    group.addTask {
                        let records = try urls.compactMap { url -> PartialRecord? in
                            try Task.checkCancellation()
                            return try PartialRecord(url, cipher: cipher)
                        }
                        return (offset, records)
                    }
                }
                var parts: [(Int, [PartialRecord])] = []
                for try await part in group { parts.append(part) }
                return parts
            }
            // Preserve directory order, including equal stamps and noncanonical aliases.
            for (_, records) in parts.sorted(by: { $0.0 < $1.0 }) {
                for record in records {
                    try Task.checkCancellation()
                    switch record {
                    case .decoded(let operation, let alias):
                        result.append(operation, alias: alias)
                    case .deferred(let file):
                        result.append(try file.decode(cipher: cipher), alias: file.alias)
                    }
                }
            }
        }
        return result
    }

    private nonisolated static func read(directory: URL, cipher: any EnvelopeCipher) throws -> Load {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var result = Load()
        result.operations.reserveCapacity(files.count)
        for url in files {
            if let record = Record(url) {
                result.append(try record.decode(cipher: cipher), alias: record.alias)
            }
        }
        return result
    }
    public func discard(_ ids: Set<UUID>) throws {
        try Self.discardFiles(ids, in: directory, aliases: aliasesByID)
    }
    public func append(_ operation: HistoryOperation) throws {
        try Self.write(operation, directory: directory, cipher: cipher)
    }
}

/// Explicit session-only fallback: never writes plaintext or replaces an inaccessible archive.
@MainActor public final class MemoryJournal: CompactableJournal {
    private var operations: [UUID: HistoryOperation] = [:]
    public init() {}
    public func load() throws -> [HistoryOperation] { Array(operations.values) }
    public func discard(_ ids: Set<UUID>) throws { for id in ids { operations.removeValue(forKey: id) } }
    public func append(_ operation: HistoryOperation) throws {
        try OperationCodec.validate(operation)
        if let known = operations[operation.id], known != operation { throw HistoryError.identityCollision }
        operations[operation.id] = operation
    }
}
