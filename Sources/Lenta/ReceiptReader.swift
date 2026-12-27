import Foundation
import Darwin
import LentaCore

/// Per-store cache only for immutable sync acknowledgements. Metadata is
/// checked on every use. The transport still validates each remote object.
actor ReceiptReader {
    private struct Version: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let changed, modified: Int
        let changedNS, modifiedNS: Int

        init?(_ path: String) throws {
            var info = stat()
            guard lstat(path, &info) == 0 else {
                if errno == ENOENT { return nil }
                throw PrivateFile.failure
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
                  info.st_mode & 0o7777 == 0o600 else { throw PrivateFile.failure }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            changed = info.st_ctimespec.tv_sec
            changedNS = info.st_ctimespec.tv_nsec
            modified = info.st_mtimespec.tv_sec
            modifiedNS = info.st_mtimespec.tv_nsec
        }
    }

    private let directory: URL
    private let cipher: Vault
    private var entries: [String: (Version, Data)] = [:]
    private var cost = 0
    private(set) var reads = 0

    init(directory: URL, cipher: Vault) {
        self.directory = directory
        self.cipher = cipher
    }

    func withReceipts<T: Sendable>(_ body: @Sendable ((String) throws -> Data?) throws -> T) throws -> T {
        try body(read)
    }

    private func read(_ key: String) throws -> Data? {
        guard key.hasPrefix("protected-applied-") || key.hasPrefix("protected-sent-"),
              key.utf8.count <= 96, key.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 })
        else { throw HistoryError.invalidOperation }
        let file = directory.appendingPathComponent(key + ".secret")
        guard let version = try Version(file.path) else { return nil }
        if let hit = entries[key], hit.0 == version { return hit.1 }
        guard let bytes = try PrivateFile.read(file, limit: 16_384),
              try Version(file.path) == version else { throw PrivateFile.failure }
        let value = try cipher.open(bytes)
        reads += 1
        if let old = entries.removeValue(forKey: key) { cost -= old.1.count }
        if entries.count >= 32_768 || cost + value.count > 16_777_216 {
            entries.removeAll(keepingCapacity: true)
            cost = 0
        }
        entries[key] = (version, value)
        cost += value.count
        return value
    }
}
