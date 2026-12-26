import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Bounds actual bytes as well as advertised size. Intended for regular local
/// documents, not a sandbox against another process running as the same user.
public enum BoundedFile {
    static func readJournalRecord(_ url: URL, maximumBytes: Int = OperationCodec.maximumBytes) throws -> Data {
        guard url.isFileURL, (0...OperationCodec.maximumBytes).contains(maximumBytes) else {
            throw HistoryError.invalidOperation
        }
        #if canImport(Darwin)
        return try autoreleasepool { try readRegularFile(url, maximumBytes: maximumBytes, requireSingleLink: true) }
        #else
        return try read(url, maximumBytes: maximumBytes, requireSingleLink: true)
        #endif
    }

    public static func read(_ url: URL, maximumBytes: Int, requireSingleLink: Bool = false) throws -> Data {
        guard url.isFileURL, maximumBytes >= 0, maximumBytes < Int.max else { throw HistoryError.invalidOperation }
        #if canImport(Darwin)
        do {
            return try readRegularFile(url, maximumBytes: maximumBytes, requireSingleLink: requireSingleLink)
        } catch let error as POSIXError where error.code == .ENOENT {
            // Optional recovery markers use Cocoa's missing-file error.
            throw CocoaError(.fileReadNoSuchFile)
        }
        #else
        let attributes = try FileManager.default.attributesOfItem(atPath:url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw HistoryError.corruptRecord }
        if requireSingleLink, (attributes[.referenceCount] as? NSNumber)?.intValue != 1 { throw HistoryError.corruptRecord }
        guard let size = attributes[.size] as? NSNumber, size.int64Value <= Int64(maximumBytes) else { throw HistoryError.oversizedRecord }
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        return try read(file, maximumBytes: maximumBytes)
        #endif
    }

    #if canImport(Darwin)
    private static func readRegularFile(_ url: URL, maximumBytes: Int, requireSingleLink: Bool) throws -> Data {
        try withRegularFile(url, requireSingleLink: requireSingleLink) { file, size in
            guard size <= Int64(maximumBytes) else { throw HistoryError.oversizedRecord }
            return try read(file, maximumBytes: maximumBytes)
        }
    }

    /// For framed records whose headers can be read independently of the payload.
    package static func withRegularFile<Result>(_ url: URL, requireSingleLink: Bool = false,
                                                _ body: (FileHandle, Int64) throws -> Result) throws -> Result {
        guard url.isFileURL else { throw HistoryError.invalidOperation }
        let (descriptor, initial) = try url.withUnsafeFileSystemRepresentation { path -> (Int32, stat) in
            guard let path else { throw HistoryError.invalidOperation }
            var initial = stat()
            guard lstat(path, &initial) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard (initial.st_mode & S_IFMT) == S_IFREG else { throw HistoryError.corruptRecord }
            // The path can change after lstat. Do not follow a replacement
            // link or wait on a special file, and validate the opened object.
            let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            if fd >= 0 { return (fd, initial) }
            let failure = errno
            if failure == ELOOP { throw HistoryError.corruptRecord }
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard (metadata.st_mode & S_IFMT) == S_IFREG,
              metadata.st_dev == initial.st_dev, metadata.st_ino == initial.st_ino,
              !requireSingleLink || metadata.st_nlink == 1 else { throw HistoryError.corruptRecord }
        return try body(file, metadata.st_size)
    }
    #endif

    private static func read(_ file: FileHandle, maximumBytes: Int) throws -> Data {
        var data = Data()
        while let part = try file.read(upToCount:min(65536,maximumBytes - data.count + 1)), !part.isEmpty {
            try Task.checkCancellation()
            guard part.count <= maximumBytes - data.count else { throw HistoryError.oversizedRecord }
            data.append(part)
        }
        return data
    }
}
