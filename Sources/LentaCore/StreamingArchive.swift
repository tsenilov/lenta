import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct ArchiveHeader: Equatable, Sendable {
    public let salt: Data
    public let rounds: UInt32
    public init(salt: Data, rounds: UInt32 = 600_000) { self.salt = salt; self.rounds = rounds }
    public func validate() throws {
        guard salt.count == 16, (100_000...2_000_000).contains(rounds) else { throw HistoryError.corruptRecord }
    }
}
public struct ArchiveManifest: Codable, Sendable {
    public var version = 1
    public var createdAt = Date()
    public var operationCount: Int
    public var catalog: Data
    public var settings: Data
    public var devices: Data
    /// Previously backed-up ordinary cards erased by a peer. Carry only the
    /// card identities, never the other device's journal or protected IDs.
    public var removedCards: Set<UUID>?
    public init(operationCount: Int, catalog: Data, settings: Data, devices: Data) {
        self.operationCount = operationCount; self.catalog = catalog; self.settings = settings; self.devices = devices
    }
    public func validate() throws {
        guard (version == 1 && removedCards == nil) || (version == 2 && removedCards?.isEmpty == false),
              (0...100_000).contains(operationCount),
              (removedCards?.count ?? 0) <= 100_000 - operationCount, catalog.count <= 1_000_000,
              settings.count <= 4_000_000, devices.count <= 1_000_000, createdAt.timeIntervalSince1970.isFinite else { throw HistoryError.oversizedRecord }
    }
}

/// Streaming, authenticated frames. Per-file salt derives a unique cipher in
/// the macOS adapter. Sequence numbers, authenticated count/footer and exact EOF
/// reject reordered, spliced and truncated inputs before a restore is committed.
public enum StreamingArchive {
    private static let magic = Data("LENTABK1".utf8)
    private static let maximumManifestFrameBytes = 9_000_000
    private struct Record: Codable { let sequence: Int; let operation: HistoryOperation }
    private static func word(_ value: UInt32) -> Data { var v = value.bigEndian; return withUnsafeBytes(of: &v) { Data($0) } }
    private static func integer(_ data: Data) -> UInt32 { data.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } }
    private static func read(_ count: Int, from input: FileHandle) throws -> Data {
        var value = Data()
        while value.count < count {
            guard let next = try input.read(upToCount: count-value.count), !next.isEmpty else { throw HistoryError.corruptRecord }
            value.append(next)
        }
        return value
    }
    private static func frame(_ value: Data, to output: FileHandle, cipher: any EnvelopeCipher,
                              maximum: Int = OperationCodec.maximumBytes) throws {
        guard value.count <= OperationCodec.maximumBytes-128 else { throw HistoryError.oversizedRecord }
        let sealed = try cipher.seal(value)
        guard !sealed.isEmpty, sealed.count <= maximum else { throw HistoryError.oversizedRecord }
        try output.write(contentsOf: word(UInt32(sealed.count))); try output.write(contentsOf: sealed)
    }
    private static func frame(from input: FileHandle, cipher: any EnvelopeCipher, maximum: Int = OperationCodec.maximumBytes) throws -> Data {
        let count = Int(integer(try read(4, from: input)))
        guard count > 0, count <= maximum else { throw HistoryError.oversizedRecord }
        return try cipher.open(read(count, from: input))
    }
    private static func header(from input: FileHandle) throws -> ArchiveHeader {
        guard try read(8, from: input) == magic else { throw HistoryError.corruptRecord }
        let salt = try read(16, from: input), rounds = integer(try read(4, from: input))
        let value = ArchiveHeader(salt: salt, rounds: rounds); try value.validate(); return value
    }
    public static func header(at url: URL) throws -> ArchiveHeader {
        let input = try FileHandle(forReadingFrom: url); defer { try? input.close() }; return try header(from: input)
    }
    public static func write(to url: URL, header: ArchiveHeader, manifest: ArchiveManifest,
                             operations: [HistoryOperation], cipher: any EnvelopeCipher,
                             progress: (Int, Int) throws -> Void = { _, _ in }) throws {
        try Task.checkCancellation(); try header.validate(); try manifest.validate()
        guard manifest.operationCount == operations.count else { throw HistoryError.invalidOperation }
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path), try manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType != .typeRegular { throw HistoryError.invalidOperation }
        let staging = url.deletingLastPathComponent().appendingPathComponent(".lenta-backup-" + UUID().uuidString)
        guard manager.createFile(atPath: staging.path, contents: nil, attributes: [.posixPermissions:0o600]) else { throw HistoryError.corruptRecord }
        defer { try? manager.removeItem(at: staging) }
        let output = try FileHandle(forWritingTo: staging); defer { try? output.close() }
        try output.write(contentsOf: magic + header.salt + word(header.rounds))
        let encoder = OperationCodec.storageEncoder()
        try frame(encoder.encode(manifest), to: output, cipher: cipher, maximum: maximumManifestFrameBytes)
        var identities: Set<UUID> = []
        try progress(0, operations.count)
        for (index, operation) in operations.enumerated() {
            try Task.checkCancellation()
            try withRecordPool {
                try OperationCodec.validate(operation)
                guard identities.insert(operation.id).inserted else { throw HistoryError.identityCollision }
                try frame(encoder.encode(Record(sequence: index, operation: operation)), to: output, cipher: cipher)
                try progress(index+1, operations.count)
            }
        }
        try Task.checkCancellation()
        try frame(Data("LENTA-DONE:\(operations.count)".utf8), to: output, cipher: cipher)
        try output.synchronize(); try output.close()
        try Task.checkCancellation()
        guard rename(staging.path, url.path) == 0 else { throw NSError(domain:NSPOSIXErrorDomain, code:Int(errno)) }
    }
    // FileHandle and Foundation may keep autoreleased buffers until the entire
    // synchronous import or export returns. Release temporary objects after each record.
    private static func withRecordPool(_ body: () throws -> Void) rethrows {
        #if canImport(Darwin)
        try autoreleasepool(invoking: body)
        #else
        try body()
        #endif
    }

    /// Visitor must write into staging storage, not mutate the live archive.
    @discardableResult public static func read(from url: URL, expectedHeader: ArchiveHeader, cipher: any EnvelopeCipher,
                                               visit: (HistoryOperation) throws -> Void) throws -> ArchiveManifest {
        try Task.checkCancellation()
        let input = try FileHandle(forReadingFrom: url); defer { try? input.close() }
        guard try header(from: input) == expectedHeader else { throw HistoryError.corruptRecord }
        let manifest = try JSONDecoder().decode(ArchiveManifest.self, from: frame(from: input, cipher: cipher, maximum: maximumManifestFrameBytes))
        try manifest.validate()
        var identities: Set<UUID> = []
        for index in 0..<manifest.operationCount {
            try Task.checkCancellation()
            try withRecordPool {
                let record = try JSONDecoder().decode(Record.self, from: frame(from: input, cipher: cipher))
                guard record.sequence == index, identities.insert(record.operation.id).inserted else { throw HistoryError.corruptRecord }
                try OperationCodec.validate(record.operation)
                try visit(record.operation)
            }
        }
        try finish(input, cipher: cipher, count: manifest.operationCount)
        return manifest
    }

    private static func finish(_ input: FileHandle, cipher: any EnvelopeCipher, count: Int) throws {
        guard try frame(from: input, cipher: cipher, maximum: 1024) == Data("LENTA-DONE:\(count)".utf8),
              (try input.read(upToCount: 1) ?? Data()).isEmpty else { throw HistoryError.corruptRecord }
        try Task.checkCancellation()
    }

    #if canImport(Darwin)
    /// Read a settings-only archive without opening a journal or accepting
    /// any operation frames. Size, header and payload share one descriptor.
    package static func readSettings(from url: URL, makeCipher: (ArchiveHeader) throws -> any EnvelopeCipher) throws -> Data {
        try BoundedFile.withRegularFile(url) { input, size in
            // Header (28), two length words (8), manifest and bounded footer.
            guard size <= Int64(28 + 8 + maximumManifestFrameBytes + 1024) else { throw HistoryError.oversizedRecord }
            try Task.checkCancellation()
            let cipher = try makeCipher(header(from: input))
            try Task.checkCancellation()
            let bytes = try frame(from: input, cipher: cipher, maximum: maximumManifestFrameBytes)
            let manifest = try JSONDecoder().decode(ArchiveManifest.self, from: bytes)
            try manifest.validate()
            guard manifest.operationCount == 0, manifest.removedCards == nil, manifest.catalog.isEmpty, manifest.devices.isEmpty,
                  !manifest.settings.isEmpty else { throw HistoryError.invalidOperation }
            try finish(input, cipher: cipher, count: 0)
            return manifest.settings
        }
    }
    #endif
}
