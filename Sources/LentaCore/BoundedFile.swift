import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Bounds actual bytes as well as advertised size. Intended for regular local
/// documents, not a sandbox against another process running as the same user.
public enum BoundedFile {
    static func readJournalRecord(_ url: URL, maximumBytes: Int = OperationCodec.maximumBytes) throws -> Data {
        guard (0...OperationCodec.maximumBytes).contains(maximumBytes) else { throw HistoryError.invalidOperation }
        #if canImport(Darwin)
        // A journal can contain thousands of small records. Read only the
        // type and length from the same descriptor used for the payload.
        return try autoreleasepool {
            guard url.isFileURL else { throw HistoryError.invalidOperation }
            let descriptor = try url.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { throw HistoryError.invalidOperation }
                var initial = stat()
                guard lstat(path, &initial) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                guard (initial.st_mode & S_IFMT) == S_IFREG else { throw HistoryError.corruptRecord }
                let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                if fd >= 0 { return fd }
                let failure = errno
                if failure == ELOOP { throw HistoryError.corruptRecord }
                throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
            }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? file.close() }
            var metadata = stat()
            guard fstat(descriptor, &metadata) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard (metadata.st_mode & S_IFMT) == S_IFREG else { throw HistoryError.corruptRecord }
            guard metadata.st_size <= Int64(maximumBytes) else { throw HistoryError.oversizedRecord }
            return try read(file, maximumBytes: maximumBytes)
        }
        #else
        return try read(url, maximumBytes: maximumBytes)
        #endif
    }

    public static func read(_ url: URL, maximumBytes: Int) throws -> Data {
        guard url.isFileURL, maximumBytes >= 0, maximumBytes < Int.max else { throw HistoryError.invalidOperation }
        let attributes = try FileManager.default.attributesOfItem(atPath:url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw HistoryError.corruptRecord }
        guard let size = attributes[.size] as? NSNumber, size.int64Value <= Int64(maximumBytes) else { throw HistoryError.oversizedRecord }
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        return try read(file, maximumBytes: maximumBytes)
    }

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
