import Darwin
import Foundation
import LentaCore

extension Clip {
    var storageBytes: Int {
        guard let value = content?.value else { return 0 }
        return max(value.payloadBytes, value.text.utf8.count)
    }
}

enum HistoryStorage {
    struct Listing {
        struct Row: Identifiable {
            let id: UUID
            let bytes: Int
        }

        let rows: [Row]
        let totals: [ClipKind: Int]

        init(_ clips: [Clip]) {
            var totals = [ClipKind: Int]()
            var rows = [Row]()
            rows.reserveCapacity(clips.count)
            for clip in clips {
                guard !clip.deleted, let kind = clip.content?.value.kind else { continue }
                let bytes = clip.storageBytes
                totals[kind, default: 0] += bytes
                rows.append(Row(id: clip.id, bytes: bytes))
            }
            rows.sort { $0.bytes > $1.bytes }
            self.rows = rows
            self.totals = totals
        }
    }

    static func eligible(_ clip: Clip, device: String, pinned: (UUID) -> Bool) -> Bool {
        !clip.deleted && clip.content?.stamp.device == device && !clip.isFavorite &&
            (clip.collection?.value.isEmpty ?? true) && !pinned(clip.id)
    }

    /// The budget applies only to unsaved local history. Expired items are already accounted for.
    static func overflow(_ remaining: [Clip], limit: Int) -> [UUID] {
        guard limit > 0 else { return [] }
        var excess = remaining.reduce(-limit) { $0 + $1.storageBytes }
        guard excess > 0 else { return [] }
        var ids = [UUID]()
        for clip in remaining.sorted(by: {
            $0.lastUsed == $1.lastUsed ? $0.id.uuidString < $1.id.uuidString : $0.lastUsed < $1.lastUsed
        }) where clip.storageBytes > 0 {
            ids.append(clip.id)
            excess -= clip.storageBytes
            if excess <= 0 { break }
        }
        return ids
    }
}

struct TrashItem: Identifiable, Codable, Sendable {
    let id: UUID
    let originalID: UUID?
    let deletedAt: Date
    let title: String
    let bytes: Int
    var expires: Date { deletedAt.addingTimeInterval(7 * 86400) }
}

/// Local only. Each file has a small independently sealed header so listing trash never
/// loads attachments. Expiration uses the filename even if an envelope is damaged.
actor LocalTrash {
    struct Record: Codable, Sendable {
        let header: TrashItem
        let restoredID: UUID
        let pinned: Bool
        let clip: Clip
    }
    private struct DirectoryVersion: Equatable {
        let device: dev_t
        let inode: ino_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init?(_ directory: URL) {
            var attributes = stat()
            guard Darwin.lstat(directory.path, &attributes) == 0,
                  (attributes.st_mode & S_IFMT) == S_IFDIR else { return nil }
            device = attributes.st_dev
            inode = attributes.st_ino
            modifiedSeconds = attributes.st_mtimespec.tv_sec
            modifiedNanoseconds = attributes.st_mtimespec.tv_nsec
            changedSeconds = attributes.st_ctimespec.tv_sec
            changedNanoseconds = attributes.st_ctimespec.tv_nsec
        }
    }
    let directory: URL
    private let files = FileManager.default
    private var automaticExpiry: (version: DirectoryVersion, next: Date?)?
    init(directory: URL) { self.directory = directory }

    private func prepare() throws {
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try files.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw HistoryError.corruptRecord
        }
        var location = directory, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try location.setResourceValues(values)
    }

    private func url(_ item: TrashItem) -> URL {
        directory.appendingPathComponent("\(Int(item.deletedAt.timeIntervalSince1970))-\(item.id.uuidString).trash")
    }

    func save(_ clip: Clip, pinned: Bool, cipher: Vault, now: Date = Date()) throws -> TrashItem {
        try prepare()
        let visible = clip.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = visible.isEmpty ? (clip.content?.value.kind == .image ? L10n.tr("Изображение") : L10n.tr("Текст")) : visible
        let item = TrashItem(id: UUID(), originalID: clip.id, deletedAt: now, title: String(decoding: title.utf8.prefix(240), as: UTF8.self), bytes: clip.storageBytes)
        let encoder = PropertyListEncoder()
        let header = try cipher.seal(encoder.encode(item))
        guard header.count <= Int(UInt16.max) else { throw HistoryError.oversizedRecord }
        var data = Data([UInt8(header.count >> 8), UInt8(header.count & 255)])
        data.append(header)
        let record = Record(header: item, restoredID: UUID(), pinned: pinned, clip: clip)
        data.append(try cipher.seal(encoder.encode(record)))
        guard data.count <= OperationCodec.maximumBytes else { throw HistoryError.oversizedRecord }
        try data.write(to: url(item), options: .atomic)
        return item
    }

    func remove(_ item: TrashItem) throws {
        try prepare()
        try unlinkRecord(url(item))
    }

    // Trash files may have been replaced since the list was displayed. Never
    // recursively delete a directory that happens to have a record's name.
    private func unlinkRecord(_ path: URL) throws {
        guard Darwin.unlink(path.path) != 0 else { return }
        let failure = errno
        if failure != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }
    }

    func load(_ item: TrashItem, cipher: Vault, now: Date = Date()) throws -> Record {
        try prepare()
        guard now < item.expires else { try remove(item); throw HistoryError.invalidOperation }
        let data = try BoundedFile.read(url(item), maximumBytes: OperationCodec.maximumBytes, requireSingleLink: true)
        guard data.count > 2 else { throw HistoryError.corruptRecord }
        let start = 2 + Int(data[0]) * 256 + Int(data[1])
        guard start < data.count else { throw HistoryError.corruptRecord }
        let record = try PropertyListDecoder().decode(Record.self, from: cipher.open(Data(data.dropFirst(start))))
        guard record.header.id == item.id, record.header.deletedAt == item.deletedAt,
              record.clip.id == item.originalID else { throw HistoryError.corruptRecord }
        return record
    }

    func scan(now: Date, cipher: Vault? = nil) throws -> (items: [TrashItem], expired: Bool) {
        if cipher == nil, let automaticExpiry, DirectoryVersion(directory) == automaticExpiry.version,
           automaticExpiry.next.map({ now < $0 }) ?? true { return ([], false) }
        guard files.fileExists(atPath: directory.path) else {
            automaticExpiry = nil
            return ([], false)
        }
        var expired = false
        var nextExpiry: Date?
        try prepare()
        let version = cipher == nil ? DirectoryVersion(directory) : nil
        var items = [TrashItem]()
        for path in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where path.pathExtension == "trash" {
            let name = path.deletingPathExtension().lastPathComponent.split(separator: "-", maxSplits: 1)
            guard name.count == 2, let time = Int(name[0]), time >= 0,
                  Int(exactly: Double(time)) == time, let id = UUID(uuidString: String(name[1])),
                  path.lastPathComponent == "\(time)-\(id.uuidString).trash" else { continue }
            let date = Date(timeIntervalSince1970: Double(time))
            // Filenames have only whole seconds. Allow the last fractional
            // second unless we can read the exact deletion time below.
            let deadline = date.addingTimeInterval(7 * 86400 + 1)
            let pastDeadline = now >= deadline
            if !pastDeadline && cipher == nil {
                nextExpiry = min(nextExpiry ?? deadline, deadline)
                continue
            }
            guard try files.attributesOfItem(atPath: path.path)[.type] as? FileAttributeType == .typeRegular else { continue }
            if pastDeadline {
                try unlinkRecord(path)
                expired = true
                continue
            }
            guard let cipher else { continue }
            if let header = try? readHeader(path, cipher: cipher), header.id == id, url(header).lastPathComponent == path.lastPathComponent {
                if now >= header.expires {
                    try unlinkRecord(path)
                    expired = true
                } else {
                    items.append(header)
                }
            } else {
                // A damaged record can still be explicitly discarded.
                items.append(TrashItem(id: id, originalID: nil, deletedAt: date, title: L10n.tr("Запись повреждена или ключ шифрования не подходит."), bytes: 0))
            }
        }
        // A listing always reloads sealed headers. Reuse an automatic scan
        // only if the directory stayed unchanged, including any deletions.
        if cipher == nil {
            if let version, version == DirectoryVersion(directory) {
                automaticExpiry = (version, nextExpiry)
            } else {
                automaticExpiry = nil
            }
        }
        return (items.sorted { $0.deletedAt > $1.deletedAt }, expired)
    }

    private func readHeader(_ path: URL, cipher: Vault) throws -> TrashItem {
        try BoundedFile.withRegularFile(path, requireSingleLink: true) { handle, size in
            guard let prefix = try handle.read(upToCount: 2), prefix.count == 2 else { throw HistoryError.corruptRecord }
            let length = Int(prefix[0]) * 256 + Int(prefix[1])
            guard length > 0, Int64(length + 2) <= size,
                  let header = try handle.read(upToCount: length), header.count == length else { throw HistoryError.corruptRecord }
            return try PropertyListDecoder().decode(TrashItem.self, from: cipher.open(header))
        }
    }
}

extension LibraryOrganization {
    var duplicateProtections: Set<UUID> { deliveredIDs.union(pinnedIDs) }
}

extension HistoryStorage {
    struct DuplicateGroup: Identifiable, Sendable {
        struct Record: Sendable {
            let id: UUID
            let content: Stamp
            let touched: Stamp?
            let title: Stamp?
            let favorite: Stamp?
            let collection: Stamp?

            init?(_ clip: Clip) {
                guard !clip.deleted, let stamp = clip.content?.stamp else { return nil }
                id = clip.id
                content = stamp
                touched = clip.touched?.stamp
                title = clip.title?.stamp
                favorite = clip.favorite?.stamp
                collection = clip.collection?.stamp
            }

            func matches(_ clip: Clip) -> Bool {
                !clip.deleted && clip.id == id && clip.content?.stamp == content && clip.touched?.stamp == touched &&
                    clip.title?.stamp == title && clip.favorite?.stamp == favorite && clip.collection?.stamp == collection
            }
        }

        let keeper: Record
        let copies: [Record]
        let count: Int
        var id: UUID { keeper.id }

        private init(keeper: Record, copies: [Record], count: Int) {
            self.keeper = keeper
            self.copies = copies
            self.count = count
        }

        private static func identical(_ a: Clip, _ b: Clip) -> Bool {
            guard let x = a.content?.value, let y = b.content?.value else { return false }
            return x.kind == y.kind && x.fingerprint == y.fingerprint && x.text.utf8.elementsEqual(y.text.utf8) &&
                x.fileName == y.fileName && x.unresolvedImages == y.unresolvedImages &&
                x.representations == y.representations && x.rtfd == y.rtfd && x.additionalItems == y.additionalItems
        }

        /// Hashes only narrow the search. Skip ambiguous buckets rather than
        /// coalescing cards with different attachments, file names or formats.
        static func scan(_ history: [Clip], device: String, protectedIDs: Set<UUID>) async throws -> [Self] {
            var buckets = [String: [Clip]]()
            for clip in history {
                try Task.checkCancellation()
                guard !clip.deleted, clip.content?.stamp.device == device,
                      let key = clip.content?.value.fingerprint, !key.isEmpty else { continue }
                buckets[key, default: []].append(clip)
            }
            var result = [Self]()
            func protected(_ clip: Clip) -> Bool {
                !HistoryStorage.eligible(clip, device: device, pinned: protectedIDs.contains) || !(clip.title?.value.isEmpty ?? true)
            }
            for group in buckets.values where group.count > 1 {
                try Task.checkCancellation()
                let ordered = try group.sorted {
                    try Task.checkCancellation()
                    if protected($0) != protected($1) { return protected($0) }
                    if $0.lastUsed != $1.lastUsed { return $0.lastUsed > $1.lastUsed }
                    return $0.id.uuidString < $1.id.uuidString
                }
                guard let first = ordered.first, let keeper = Record(first),
                      try ordered.dropFirst().allSatisfy({ clip in
                          try Task.checkCancellation()
                          return identical(first, clip)
                      }) else { continue }
                let copies = ordered.dropFirst().compactMap { protected($0) ? nil : Record($0) }
                result.append(Self(keeper: keeper, copies: copies, count: group.count))
            }
            return result.sorted { $0.count == $1.count ? $0.id.uuidString < $1.id.uuidString : $0.count > $1.count }
        }
    }
}
