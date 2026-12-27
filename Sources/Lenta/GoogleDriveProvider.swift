import Foundation
import LentaCore

struct SettingsSyncKey: Comparable {
    static let prefix = "lenta-prefs-v1-"
    static let limit = 1_000_000
    static let marker = Data("LENTA-PREFS-1\n".utf8)
    let device: String
    let revision: UInt64

    init(device: String, revision: UInt64) {
        self.device = device
        self.revision = revision
    }

    var name: String { "\(Self.prefix)\(device)-\(revision).bin" }

    init?(name: String) {
        guard name.utf8.count <= Self.prefix.count + 64 + 1 + 20 + 4,
              name.hasPrefix(Self.prefix), name.hasSuffix(".bin") else { return nil }
        let parts = name.dropFirst(Self.prefix.count).dropLast(4).split(separator: "-")
        guard parts.count == 2, parts[0].utf8.count == 64,
              parts[0].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let revision = UInt64(parts[1]) else { return nil }
        self.init(device: String(parts[0]), revision: revision)
        guard self.name == name else { return nil }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.revision, lhs.device) < (rhs.revision, rhs.device)
    }

    static func validateTransport(_ bytes: Data) throws {
        guard bytes.count <= limit else { throw HistoryError.oversizedRecord }
        guard bytes.count > marker.count + 28, bytes.starts(with: marker) else { throw HistoryError.corruptRecord }
    }
}

@MainActor protocol SettingsSyncTransport {
    func settingsSyncObjects() async throws -> [StorageObject]
    func readSettingsSync(_ object: StorageObject) async throws -> Data
    func writeSettingsSync(name: String, ciphertext: Data, isEnabled: @escaping @MainActor () -> Bool) async throws
}

@MainActor final class GoogleDriveProvider: AutomaticSyncProvider, IncrementalSyncProvider, RemovableSyncProvider, SettingsBackupTransport, SettingsSyncTransport, MigrationTransport, ArchiveCloudTransport {
    let displayName = "Google Drive"
    private let auth: GoogleOAuth
    let location: DriveLocation
    private let http: BoundedHTTP
    private let tokenOverride: (() async throws -> String)?
    private let simpleContentAccess: (@MainActor () -> Bool)?
    private static let simpleContentPrefix = "lenta-simple-data-"

    convenience init(auth: GoogleOAuth, location: DriveLocation = .hidden, session: URLSession = .shared,
                     tokenOverride: (() async throws -> String)? = nil) {
        let http = session === URLSession.shared ? BoundedHTTP.shared : BoundedHTTP(configuration: session.configuration)
        self.init(auth: auth, location: location, http: http, tokenOverride: tokenOverride, simpleContentAccess: nil)
    }

    private init(auth: GoogleOAuth, location: DriveLocation, http: BoundedHTTP,
                 tokenOverride: (() async throws -> String)?, simpleContentAccess: (@MainActor () -> Bool)?) {
        self.auth = auth
        self.location = location
        self.http = http
        self.tokenOverride = tokenOverride
        self.simpleContentAccess = simpleContentAccess
        pollChanges = simpleContentAccess != nil
    }

    func simpleContentProvider(isEnabled: @escaping @MainActor () -> Bool) throws -> GoogleDriveProvider {
        guard location.folderID == nil, simpleContentAccess == nil else { throw HistoryError.invalidOperation }
        return GoogleDriveProvider(auth: auth, location: location, http: http, tokenOverride: tokenOverride,
                                   simpleContentAccess: isEnabled)
    }

    private func contentName(_ logicalName: String) -> String {
        simpleContentAccess == nil ? logicalName : Self.simpleContentPrefix + logicalName
    }

    private func logicalContentFile(_ remote: DriveFile) -> DriveFile? {
        guard simpleContentAccess != nil else { return remote }
        guard remote.name.hasPrefix(Self.simpleContentPrefix) else { return nil }
        var file = remote
        file.name.removeFirst(Self.simpleContentPrefix.count)
        return file
    }
    private struct DriveFile: Decodable {
        var id: String; var name: String; var description: String?; var modifiedTime: String?
        var version: String?; var sha256Checksum: String?
        var parents: [String]?; var trashed: Bool?
        var spaces: [String]?
        var size: String?
        var validVersion: String? {
            guard let version, let number = Int64(version), number > 0, String(number) == version else { return nil }
            return version
        }
    }
    // Each provider has one immutable location. Never reuse decoded operations or
    // a previous comparison result: HistorySession opens every copy with its current cipher.
    private struct JournalRevision: Equatable {
        let name: String
        let version: Int64
        let digest: String
        let generation: UUID
    }
    private static let journalSlots = 8
    private static let journalSlotBytes = 4_000_000
    private var journalCopies: [String: (revision: JournalRevision, bytes: Data?)] = [:]
    private struct CachedCollection {
        let name: String
        let version: String
        let ciphertext: Data
    }
    private static let collectionCiphertextLimit = 1_000_000
    // Each cached ciphertext is strictly smaller than the download limit.
    private static let collectionCacheCapacity = 8
    private var collectionCache: [String: CachedCollection] = [:]
    private var deviceCache: [String:(modified:String,device:SyncDevice)] = [:]
    private struct Page: Decodable {
        var files: [DriveFile]
        var nextPageToken: String?
        var incompleteSearch: Bool?

        func nextToken(seen: inout Set<String>) throws -> String? {
            try Task.checkCancellation()
            guard let nextPageToken else { return nil }
            guard !nextPageToken.isEmpty, nextPageToken.utf8.count <= 4096,
                  seen.count < 30000, seen.insert(nextPageToken).inserted else {
                throw HistoryError.invalidOperation
            }
            return nextPageToken
        }
    }

    private struct ChangePage: Decodable {
        struct Item: Decodable {
            let removed: Bool?
            let fileId: String?
            let file: DriveFile?
        }
        let changes: [Item]
        let nextPageToken: String?
        let newStartPageToken: String?
    }
    // The changes feed is staged separately. Apply it in place only after
    // validating the last page, so a single edit need not copy both inventories.
    private final class JournalIndex {
        var snapshot = UUID()
        var positions: [UUID: Int] = [:]
        var hasUnversioned = false
        var cursor: String
        var files: [String: DriveFile]
        var objects: [RemoteObject] = []
        let checked = ContinuousClock.now

        init(cursor: String, files: [DriveFile]) {
            self.cursor = cursor
            self.files = Dictionary(uniqueKeysWithValues: files.lazy.map { ($0.id, $0) })
        }

        var unique: Bool { positions.count == objects.count }
    }
    private var journalIndex: JournalIndex?
    private var cacheGeneration: UUID?
    private var accountScope: String?
    private var pollChanges = false
    private var keyCache: [String: (object: RemoteObject, bytes: Data)] = [:]
    private var listedKeys: [RemoteObject]?
    private(set) var sharedFolder = false
    private(set) var pairedDeviceIDs: Set<String> = []

    private func refreshAccount() {
        guard cacheGeneration != auth.generation else { return }
        cacheGeneration = auth.generation
        accountScope = auth.revisionScope
        journalIndex = nil
        journalCopies.removeAll()
        collectionCache.removeAll()
        deviceCache.removeAll()
        keyCache.removeAll()
        listedKeys = nil
        pairedDeviceIDs.removeAll()
        sharedFolder = false
        pollChanges = simpleContentAccess != nil
    }

    // Only the automatic sync workflow has a long-lived provider. One-off
    // listings (including migration checks) always enumerate physical files.
    func didPrepareKeys(peers: Set<String>) throws {
        guard cacheGeneration == auth.generation else { throw CancellationError() }
        pairedDeviceIDs = peers
        pollChanges = true
    }

    private func remoteObject(_ file: DriveFile) -> RemoteObject {
        let version = file.validVersion.map { value -> String in
            // Without a verified account and a content hash, never reuse the
            // comparison across launches, even for an identical file handle.
            let scope = file.sha256Checksum?.utf8.count == 64 ? accountScope : nil
            return (scope ?? auth.generation.uuidString) + "/" + (location.folderID ?? "") + "/" + value
        }
        // An unversioned journal entry reported by changes.list cannot be
        // compared to its previous contents. Force a fresh media check.
        let fallback = pollChanges && file.name.hasPrefix("lenta-v1-") && version == nil ? UUID().uuidString : nil
        return RemoteObject(id: file.id, name: file.name, revision: version ?? fallback, sha256: file.sha256Checksum)
    }

    private static let journalFields = "id,name,version,sha256Checksum"

    private func fullJournal() async throws -> [DriveFile] {
        var files: [DriveFile] = [], token: String?
        var seenTokens = Set<String>(), seenFiles = Set<String>()
        let prefix = contentName("lenta-v1-")
        repeat {
            var query = ["spaces": "appDataFolder", "q": "trashed = false and name contains '\(prefix)'",
                "fields": "incompleteSearch,nextPageToken,files(\(Self.journalFields))", "pageSize": "1000"]
            if let token { query["pageToken"] = token }
            let page = try JSONDecoder().decode(Page.self, from: await request(path: "files", query: query))
            guard page.incompleteSearch != true else { throw HistoryError.corruptRecord }
            for remote in page.files {
                guard let file = logicalContentFile(remote), OperationCodec.identity(from: file.name) != nil else { continue }
                // Refuse ambiguous page boundaries before any cleanup.
                guard !file.id.isEmpty, file.id.utf8.count <= 256, seenFiles.insert(file.id).inserted else {
                    throw HistoryError.invalidOperation
                }
                files.append(file)
            }
            token = try page.nextToken(seen: &seenTokens)
        } while token != nil
        return files
    }

    // Stage all pages and publish the cursor and inventory together. A lost
    // page, an expired cursor or a malformed removal must never imply deletion.
    private func changes(since index: JournalIndex) async throws -> JournalListing {
        let base = index.snapshot
        var cursor = index.cursor
        var seen = Set<String>()
        var updates: [String: DriveFile] = [:]
        var removals = Set<String>()
        while true {
            guard !cursor.isEmpty, cursor.utf8.count <= 4096,
                  seen.count < 30000, seen.insert(cursor).inserted else { throw HistoryError.invalidOperation }
            let query = ["spaces": location.folderID == nil ? "appDataFolder" : "drive",
                         "pageToken": cursor, "pageSize": "1000", "includeRemoved": "true",
                         "fields": "nextPageToken,newStartPageToken,changes(removed,fileId,file(\(Self.journalFields),trashed,parents))"]
            let page = try JSONDecoder().decode(ChangePage.self, from: await request(path: "changes", query: query))
            for change in page.changes {
                guard let id = change.fileId, !id.isEmpty, id.utf8.count <= 256 else { throw HistoryError.invalidOperation }
                if change.removed != true {
                    guard let remote = change.file, remote.id == id else { throw HistoryError.invalidOperation }
                    let inFolder = location.folderID.map { remote.parents?.contains($0) == true } ?? true
                    if inFolder, let file = logicalContentFile(remote), file.trashed != true, OperationCodec.identity(from: file.name) != nil {
                        updates[id] = file
                        removals.remove(id)
                        continue
                    }
                }
                updates.removeValue(forKey: id)
                if index.files[id] != nil { removals.insert(id) }
            }
            if let next = page.nextPageToken { cursor = next; continue }
            guard let cursor = page.newStartPageToken, !cursor.isEmpty, cursor.utf8.count <= 4096 else {
                throw HistoryError.invalidOperation
            }
            try Task.checkCancellation()
            guard cacheGeneration == auth.generation, journalIndex === index, base == index.snapshot else {
                throw CancellationError()
            }
            index.cursor = cursor
            index.snapshot = UUID()
            if removals.isEmpty && updates.isEmpty {
                return JournalListing(objects: index.objects, snapshot: index.snapshot, base: index.unique ? base : nil)
            }
            // A rename or a second physical copy can affect an existing group.
            // Rebuild those inventories, retaining duplicate verification rules.
            var changed: [RemoteObject] = []
            var rebuild = !index.unique || index.hasUnversioned || !removals.isEmpty
            for id in removals { index.files.removeValue(forKey: id) }
            for file in updates.values {
                let previous = index.files.updateValue(file, forKey: file.id)
                guard !rebuild, let id = OperationCodec.identity(from: file.name),
                      previous == nil || previous?.name == file.name else { rebuild = true; continue }
                let object = remoteObject(file)
                if let position = index.positions[id] {
                    guard index.objects[position].id == file.id else { rebuild = true; continue }
                    index.objects[position] = object
                } else {
                    index.positions[id] = index.objects.count
                    index.objects.append(object)
                }
                if file.validVersion == nil { index.hasUnversioned = true }
                changed.append(object)
            }
            if rebuild {
                let files = Array(index.files.values)
                return prepareJournal(files, index: index)
            }
            return JournalListing(objects: index.objects, snapshot: index.snapshot, base: base, changes: changed)
        }
    }

    func list() async throws -> [RemoteObject] {
        try await listJournal().objects
    }

    func listJournal() async throws -> JournalListing {
        refreshAccount()
        let generation = auth.generation
        if let previous = journalIndex, previous.checked.duration(to: .now) < .seconds(900) {
            do {
                let updated = try await changes(since: previous)
                try Task.checkCancellation()
                guard generation == auth.generation else { throw CancellationError() }
                return updated
            } catch let failure as GoogleDriveFailure where [400, 410].contains(failure.statusCode) {
                journalIndex = nil
            } catch {
                journalIndex = nil
                throw error
            }
        }
        // Capture the cursor *before* listing so writes during pagination are
        // replayed idempotently by file ID on the next pass.
        var cursor: String?
        if pollChanges {
            struct Start: Decodable { let startPageToken: String }
            let data = try await request(path: "changes/startPageToken", query: ["fields": "startPageToken"])
            let start = try JSONDecoder().decode(Start.self, from: data).startPageToken
            guard !start.isEmpty, start.utf8.count <= 4096 else { throw HistoryError.invalidOperation }
            cursor = start
        }
        let files = try await fullJournal()
        try Task.checkCancellation()
        guard generation == auth.generation else { throw CancellationError() }
        journalIndex = cursor.map { JournalIndex(cursor: $0, files: files) }
        return prepareJournal(files, index: journalIndex)
    }

    private func prepareJournal(_ files: [DriveFile], index: JournalIndex?) -> JournalListing {
        let generation = auth.generation
        var first = Dictionary<UUID, Int>(minimumCapacity: files.count)
        var duplicates: [UUID: [DriveFile]] = [:]
        var unversioned = false
        for (position, file) in files.enumerated() {
            guard let id = OperationCodec.identity(from: file.name) else { continue }
            if let original = first[id] { duplicates[id, default: [files[original]]].append(file) }
            else { first[id] = position }
            if file.validVersion == nil { unversioned = true }
        }
        // Only repeated operation UUIDs need media on every poll. Rebuild the
        // small inventory after the final page, dropping disappeared revisions.
        var next: [String: (revision: JournalRevision, bytes: Data?)] = [:]
        for group in duplicates.values.sorted(by: { $0[0].name < $1[0].name })
            where group.count <= Self.journalSlots - next.count {
            guard Set(group.map(\.id)).count == group.count else { continue }
            for file in group {
                guard !file.id.isEmpty, file.id.utf8.count <= 256, let text = file.version,
                      let version = Int64(text), version > 0, String(version) == text,
                      let digest = file.sha256Checksum, digest.utf8.count == 64 else { continue }
                let revision = JournalRevision(name: file.name, version: version, digest: digest, generation: generation)
                let old = journalCopies[file.id]
                next[file.id] = (revision, old?.revision == revision ? old?.bytes : nil)
            }
        }
        journalCopies = next
        let objects = files.map(remoteObject)
        index?.positions = first
        index?.hasUnversioned = unversioned
        index?.objects = objects
        return JournalListing(objects: objects, snapshot: index?.snapshot)
    }

    func synchronizeCollections(_ local: CollectionCatalog, device: String, cipher: any EnvelopeCipher) async throws -> CollectionCatalog {
        refreshAccount()
        var merged = local, own: DriveFile?, token: String?, ownCatalog: CollectionCatalog?, count = 0
        let prefix = contentName("lenta-collections-v1-")
        let ownName = prefix + CloudVault.identity(Data(device.utf8)) + ".bin"
        var seenTokens = Set<String>()
        var listedIDs = Set<String>()
        repeat {
            var query = ["spaces": "appDataFolder", "q": "trashed = false and name contains '\(prefix)'",
                "fields": "nextPageToken,files(id,name,version)", "pageSize": "1000"]
            if let token { query["pageToken"] = token }
            let page = try JSONDecoder().decode(Page.self, from: await request(path: "files", query: query))
            count += page.files.count
            guard count <= 1000 else { throw HistoryError.oversizedRecord }
            for file in page.files where Self.hasDigestName(file.name, prefix: prefix, suffix: ".bin") ||
                Self.hasDigestName(file.name, prefix: prefix, suffix: ".json") {
                listedIDs.insert(file.id)
                let bytes: Data
                if let cached = collectionCache[file.id], cached.name == file.name, cached.version == file.version {
                    bytes = cached.ciphertext
                } else {
                    collectionCache.removeValue(forKey: file.id)
                    bytes = try await request(path: "files/\(file.id)", query: ["alt": "media"], maximumBytes: Self.collectionCiphertextLimit)
                    guard bytes.count < Self.collectionCiphertextLimit else { throw HistoryError.oversizedRecord }
                }
                let plaintext = try cipher.open(bytes)
                let remoteCatalog = try JSONDecoder().decode(CollectionCatalog.self, from: plaintext)
                try merged.merge(remoteCatalog)
                if collectionCache.count < Self.collectionCacheCapacity, let version = file.version,
                   Int64(version) != nil, file.id.utf8.count + file.name.utf8.count + version.utf8.count <= 4096 {
                    collectionCache[file.id] = CachedCollection(name: file.name, version: version, ciphertext: bytes)
                }
                if file.name == ownName { own = file; ownCatalog = remoteCatalog }
            }
            token = try page.nextToken(seen: &seenTokens)
        } while token != nil
        collectionCache = collectionCache.filter { listedIDs.contains($0.key) }
        if own != nil && ownCatalog == merged { return merged }
        let plaintext = try JSONEncoder().encode(merged)
        let bytes = try cipher.seal(plaintext)
        guard bytes.count < Self.collectionCiphertextLimit else { throw HistoryError.oversizedRecord }
        if let own {
            collectionCache.removeValue(forKey: own.id)
            defer { collectionCache.removeValue(forKey: own.id) }
            _ = try await request(path: "files/\(own.id)", query: ["uploadType": "media"], method: "PATCH", body: bytes, contentType: "application/json", upload: true)
        } else { try await uploadObject(name: ownName, bytes: bytes) }
        return merged
    }

    func synchronizeDevices(_ current: SyncDevice) async throws -> [SyncDevice] {
        refreshAccount()
        guard current.valid else { throw LentaError.message(L10n.tr("Укажите имя Mac: от 1 до 80 символов.")) }
        var objects: [DriveFile] = [], token: String?
        var seenTokens = Set<String>()
        repeat {
            var query = ["spaces": "appDataFolder", "q": "trashed = false and name contains 'lenta-device-v1-'",
                "fields": "nextPageToken,files(id,name,modifiedTime,version)", "pageSize": "1000"]
            if let token { query["pageToken"] = token }
            let page = try JSONDecoder().decode(Page.self, from: await request(path: "files", query: query))
            objects += page.files; token = try page.nextToken(seen: &seenTokens)
            guard objects.count <= 1000 else { throw LentaError.message(L10n.tr("Слишком много устройств.")) }
        } while token != nil
        var peers: [String: (device: SyncDevice, fileID: String)] = [:]
        var foundCurrent = false, publishedCurrent = current
        for object in objects where Self.hasDigestName(object.name, prefix: SyncDevice.prefix, suffix: ".json") {
            let device: SyncDevice
            if let modified = object.version ?? object.modifiedTime, let cached = deviceCache[object.id], cached.modified == modified, cached.device.filename == object.name { device = cached.device }
            else {
                let bytes = try await request(path:"files/\(object.id)",query:["alt":"media"],maximumBytes:4096)
                guard bytes.count <= 4096, let decoded = try? JSONDecoder().decode(SyncDevice.self,from:bytes), decoded.valid, decoded.filename == object.name else { continue }
                device = decoded
                if let modified = object.version ?? object.modifiedTime { deviceCache[object.id] = (modified,device) }
            }
            if device.id == current.id {
                foundCurrent = true
                if device.name != current.name || (current.lastSeen?.timeIntervalSince(device.lastSeen ?? .distantPast) ?? 0) >= 300 {
                    _ = try await request(path: "files/\(object.id)", query: ["uploadType": "media"], method: "PATCH",
                        body: JSONEncoder().encode(current), contentType: "application/json", upload: true)
                } else { publishedCurrent = device }
            } else {
                if let previous = peers[device.id] {
                    switch (device.lastSeen, previous.device.lastSeen) {
                    case (let incoming?, let stored?) where incoming != stored:
                        if incoming < stored { continue }
                    case (nil, .some):
                        continue
                    case (.some, nil):
                        break
                    default:
                        // Equal or missing heartbeats need a stable choice across Drive list orders.
                        if object.id >= previous.fileID { continue }
                    }
                }
                peers[device.id] = (device, object.id)
            }
        }
        let active = Set(objects.map(\.id)); deviceCache = deviceCache.filter { active.contains($0.key) }
        if !foundCurrent { try await uploadObject(name: current.filename, bytes: JSONEncoder().encode(current)) }
        return peers.values.map(\.device) + [publishedCurrent]
    }

    func listKeys() async throws -> [RemoteObject] {
        refreshAccount()
        var objects: [RemoteObject] = [], token: String?
        var seenTokens = Set<String>()
        repeat {
            var query = ["spaces": "appDataFolder", "q": "trashed = false and name contains 'lenta-device-key-v1-'",
                "fields": "incompleteSearch,nextPageToken,files(id,name,version,sha256Checksum)", "pageSize": "1000"]
            if let token { query["pageToken"] = token }
            let page = try JSONDecoder().decode(Page.self, from: await request(path: "files", query: query))
            guard page.incompleteSearch != true else { throw HistoryError.corruptRecord }
            objects += page.files.filter { CloudVault.validName($0.name) }.map(remoteObject)
            token = try page.nextToken(seen: &seenTokens)
            guard objects.count <= 1000 else { throw LentaError.message(L10n.tr("Слишком много ключей синхронизации.")) }
        } while token != nil
        let active = Set(objects.map(\.id))
        keyCache = keyCache.filter { active.contains($0.key) }
        listedKeys = objects.sorted { $0.id < $1.id }
        return objects
    }
    func downloadKey(_ object: RemoteObject) async throws -> Data {
        guard CloudVault.validName(object.name) else { throw HistoryError.corruptRecord }
        guard cacheGeneration == auth.generation else { throw CancellationError() }
        if let cached = keyCache[object.id], cached.object == object { return cached.bytes }
        keyCache.removeValue(forKey: object.id)
        let bytes = try await request(path: "files/\(object.id)", query: ["alt": "media"], maximumBytes: 250_000)
        if let digest = object.sha256, CloudVault.identity(bytes) != digest { throw HistoryError.corruptRecord }
        if object.revision != nil, keyCache.count < 16 { keyCache[object.id] = (object, bytes) }
        return bytes
    }
    func uploadKey(name: String, bytes: Data) async throws {
        guard CloudVault.validName(name), bytes.count <= 250_000 else { throw HistoryError.corruptRecord }
        guard cacheGeneration == nil || cacheGeneration == auth.generation else { throw CancellationError() }
        // A device may have been removed while we were unwrapping its keys.
        // Rebuild envelopes on the next pass if the roster moved under us.
        let previous = listedKeys
        let current = try await listKeys()
        guard previous == nil || previous == listedKeys else { throw CancellationError() }
        if location.folderID != nil {
            let wasShared = sharedFolder
            _ = try await describeSelectedFolder()
            guard sharedFolder == wasShared else { throw CancellationError() }
        }
        if let existing = current.first(where: { $0.name == name }) {
            keyCache.removeValue(forKey: existing.id)
            _ = try await request(path: "files/\(existing.id)", query: ["uploadType": "media"], method: "PATCH",
                body: bytes, contentType: "application/json", upload: true)
        } else { try await uploadObject(name: name, bytes: bytes, retryTransient: false) }
    }

    func delete(_ object: RemoteObject) async throws {
        guard OperationCodec.identity(from: object.name) != nil else { throw HistoryError.invalidOperation }
        guard cacheGeneration == nil || cacheGeneration == auth.generation else { throw CancellationError() }
        journalIndex = nil
        journalCopies.removeValue(forKey: object.id)
        _ = try await request(path: "files/\(object.id)", query: [:], method: "DELETE")
    }
    func download(_ object: RemoteObject) async throws -> Data {
        try Task.checkCancellation()
        guard cacheGeneration == nil || cacheGeneration == auth.generation else { throw CancellationError() }
        guard simpleContentAccess?() != false else { throw CancellationError() }
        let entry = journalCopies[object.id]
        guard let revision = entry?.revision, revision.name == object.name, revision.generation == auth.generation else {
            let bytes = try await request(path: "files/\(object.id)", query: ["alt": "media"])
            if let digest = object.sha256, await ArchiveCloud.hash(bytes) != digest {
                journalIndex = nil
                throw HistoryError.corruptRecord
            }
            guard cacheGeneration == nil || cacheGeneration == auth.generation else { throw CancellationError() }
            return bytes
        }
        if let bytes = entry?.bytes { return bytes }
        let bytes = try await request(path: "files/\(object.id)", query: ["alt": "media"])
        try Task.checkCancellation()
        // A media response can race a replacement after list(). Bind cached
        // ciphertext to the actual listed bytes, including across actor suspension.
        let digest = await ArchiveCloud.hash(bytes)
        try Task.checkCancellation()
        guard auth.generation == revision.generation else { throw CancellationError() }
        guard digest == revision.digest else {
            journalIndex = nil
            journalCopies.removeValue(forKey: object.id)
            throw HistoryError.corruptRecord
        }
        if bytes.count <= Self.journalSlotBytes, journalCopies[object.id]?.revision == revision {
            journalCopies[object.id]?.bytes = bytes
        }
        return bytes
    }

    func upload(name: String, ciphertext: Data) async throws {
        guard Self.validName(name), ciphertext.count <= OperationCodec.maximumBytes else {
            throw LentaError.message(L10n.tr("Запись слишком велика или имеет неверный формат."))
        }
        guard cacheGeneration == nil || cacheGeneration == auth.generation else { throw CancellationError() }
        // Reconcile successful and ambiguous creates with a full list on the
        // next poll. The change feed can lag the upload response.
        journalIndex = nil
        try await uploadObject(name: contentName(name), bytes: ciphertext, retryTransient: false)
    }
    private func uploadObject(name: String, bytes: Data, description: String? = nil, retryTransient: Bool = true,
                              protectedPublication: ProtectedDriveTransport.Publication? = nil,
                              simpleChannel: Bool = false,
                              isEnabled: (@MainActor () -> Bool)? = nil) async throws {
        guard location.valid else { throw HistoryError.invalidOperation }
        let boundary = "lenta-" + UUID().uuidString
        var properties: [String: Any] = ["name": name, "parents": [location.folderID ?? "appDataFolder"], "mimeType": "application/octet-stream"]
        if let description { properties["description"] = description }
        if let protectedPublication { properties["id"] = protectedPublication.intent.id }
        let metadata = try JSONSerialization.data(withJSONObject: properties)
        if bytes.count > 5_000_000 {
            let generation = auth.generation
            try await DriveResumableUpload.send(metadata: metadata, bytes: bytes) { request in
                let part = request.httpMethod == "PUT"
                return try await self.send(request, limit: 1_000_000, retryTransient: !part && retryTransient,
                                           uploadGeneration: generation, protectedPublication: protectedPublication,
                                           simpleChannel: simpleChannel, isEnabled: isEnabled)
            }
            return
        }
        var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body += metadata
        body += Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        body += bytes
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        _ = try await request(path: "files", query: ["uploadType": "multipart", "fields": "id"],
            method: "POST", body: body, contentType: "multipart/related; boundary=\(boundary)", upload: true, retryTransient: retryTransient,
            protectedPublication: protectedPublication, simpleChannel: simpleChannel, isEnabled: isEnabled)
    }

    func settingsSyncObjects() async throws -> [StorageObject] {
        let generation = auth.generation
        return try await preferenceFiles(prefix: SettingsSyncKey.prefix, isEnabled: { self.auth.generation == generation })
    }

    private func preferenceFiles(prefix: String, isEnabled: @escaping @MainActor () -> Bool) async throws -> [StorageObject] {
        let rows = try await files(prefix: contentName(prefix), fields: "id,name,version", limit: 1000, isEnabled: isEnabled)
        var seen = Set<String>()
        return try rows.compactMap { remote in
            guard seen.insert(remote.id).inserted else { throw HistoryError.identityCollision }
            guard let row = logicalContentFile(remote), row.name.hasPrefix(prefix), SettingsSyncKey(name: row.name) != nil else { return nil }
            guard Self.validDriveID(row.id), let version = row.version, UInt64(version) != nil else {
                throw HistoryError.invalidOperation
            }
            return StorageObject(id: row.id, name: row.name, version: version)
        }
    }

    private static func validDriveID<S: StringProtocol>(_ id: S) -> Bool {
        (1...512).contains(id.utf8.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private static func hasDigestName(_ name: String, prefix: String, suffix: String) -> Bool {
        guard name.utf8.count == prefix.utf8.count + 64 + suffix.utf8.count,
              name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
        return name.utf8.dropFirst(prefix.utf8.count).dropLast(suffix.utf8.count)
            .allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func readSettingsSync(_ object: StorageObject) async throws -> Data {
        guard SettingsSyncKey(name: object.name) != nil, Self.validDriveID(object.id) else {
            throw HistoryError.invalidOperation
        }
        let bytes = try await request(path: "files/\(object.id)", query: ["alt": "media"], maximumBytes: SettingsSyncKey.limit)
        try SettingsSyncKey.validateTransport(bytes)
        return bytes
    }

    func writeSettingsSync(name: String, ciphertext: Data, isEnabled: @escaping @MainActor () -> Bool) async throws {
        guard let key = SettingsSyncKey(name: name) else { throw HistoryError.invalidOperation }
        try SettingsSyncKey.validateTransport(ciphertext)
        let generation = auth.generation
        let active: @MainActor () -> Bool = { self.auth.generation == generation && isEnabled() }
        // Never replay an ambiguous create. The next sync reconciles by revision.
        try await uploadObject(name: contentName(name), bytes: ciphertext, retryTransient: false, isEnabled: active)
        do {
            let prefix = SettingsSyncKey.prefix + key.device + "-"
            let rows = try await preferenceFiles(prefix: prefix, isEnabled: active)
            // Lagging, duplicate or concurrent listings are not evidence that an older copy is obsolete.
            guard rows.contains(where: { $0.name == name }), Set(rows.map(\.name)).count == rows.count else { return }
            let ordered = rows.compactMap { row in SettingsSyncKey(name: row.name).map { ($0, row.id) } }
                .sorted { $0.0 > $1.0 }
            guard ordered.first?.0 == key else { return }
            for (_, id) in ordered.dropFirst(2) {
                _ = try await request(path: "files/\(id)", query: [:], method: "DELETE", retryTransient: false, isEnabled: active)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The snapshot committed. A later successful publication can retry cleanup.
        }
    }

    @discardableResult
    func saveSettingsBackup(name: String, bytes: Data, devicePrefix: String, deviceName: String) async throws -> SettingsBackupOutcome {
        guard (devicePrefix.hasPrefix("lenta-settings-v1-") || devicePrefix.hasPrefix("lenta-settings-v2-")), devicePrefix.hasSuffix("-"), Self.migrationName(name),
              Self.settingsTimestamp(name, prefix: devicePrefix) != nil,
              bytes.count <= CloudSettingsBackup.limit, deviceName.count <= 80 else { throw HistoryError.invalidOperation }
        try CloudSettingsBackup.validateTransport(bytes, name: name)
        try await uploadObject(name: contentName(name), bytes: bytes, description: deviceName, retryTransient: false)
        do {
            // The bounded, paginated reader must finish before the first deletion.
            let rows = try await files(prefix: contentName(devicePrefix), fields: "id,name")
            var seen = Set<String>()
            var backups: [(id: String, timestamp: Double)] = []
            var currentVisible = false
            for remote in rows {
                guard let row = logicalContentFile(remote) else { continue }
                guard seen.insert(row.id).inserted else { throw HistoryError.invalidOperation }
                // A corrected clock can make this upload older than every previous file.
                // If Drive lists two possible matches, defer pruning until a later upload.
                if row.name == name {
                    guard !currentVisible else { return .savedWithCleanupWarning }
                    currentVisible = true
                    continue
                }
                if let stamp = Self.settingsTimestamp(row.name, prefix: devicePrefix) {
                    backups.append((row.id, stamp))
                }
            }
            backups.sort { $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp > $1.timestamp }
            for backup in backups.dropFirst(currentVisible ? 6 : 7) {
                _ = try await request(path: "files/\(backup.id)", query: [:], method: "DELETE", retryTransient: false)
            }
            return .saved
        } catch {
            return .savedWithCleanupWarning
        }
    }

    private static func settingsTimestamp(_ name: String, prefix: String) -> Double? {
        guard name.hasPrefix(prefix), name.hasSuffix(".json") else { return nil }
        let digits = name.dropFirst(prefix.count).dropLast(5)
        guard (10...16).contains(digits.utf8.count), digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let stamp = Double(digits) else { return nil }
        return stamp > 1_000_000_000_000 ? stamp / 1000 : stamp
    }

    func archiveObjects(prefix: String) async throws -> [RemoteObject] {
        guard prefix.hasPrefix("lenta-archive-v1-"), prefix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { throw HistoryError.invalidOperation }
        return try await files(prefix: contentName(prefix)).compactMap(logicalContentFile)
            .filter { $0.name.hasPrefix(prefix) && CloudArchiveIndex.validName($0.name) }
            .map { RemoteObject(id: $0.id, name: $0.name) }
    }
    func archiveRead(_ object: RemoteObject) async throws -> Data {
        guard CloudArchiveIndex.validName(object.name) else { throw HistoryError.invalidOperation }
        let manifest = object.name.hasSuffix(".json")
        let limit = manifest ? CloudArchiveIndex.maximumManifestBytes : ArchiveCloud.partSize
        let sizeError: Error = manifest ? ArchiveCloudReadError.oversizedManifest : HistoryError.oversizedRecord
        return try await request(path: "files/\(object.id)", query: ["alt": "media"],
                                 maximumBytes: limit, oversizedSuccessError: sizeError)
    }
    func archiveWrite(name: String, bytes: Data) async throws {
        guard CloudArchiveIndex.validName(name), !bytes.isEmpty, bytes.count <= ArchiveCloud.partSize else { throw HistoryError.invalidOperation }
        try await uploadObject(name: contentName(name), bytes: bytes)
    }
    func archiveRemove(_ object: RemoteObject) async throws {
        guard CloudArchiveIndex.validName(object.name) else { throw HistoryError.invalidOperation }
        _ = try await request(path:"files/\(object.id)",query:[:],method:"DELETE")
    }

    private static func validName(_ name: String) -> Bool {
        guard name.hasPrefix("lenta-v1-"), name.hasSuffix(".bin") else { return false }
        return UUID(uuidString: String(name.dropFirst(9).dropLast(4))) != nil
    }

    func settingsBackups() async throws -> [SettingsBackupRecord] {
        try await files(prefix: contentName("lenta-settings-v")).compactMap(logicalContentFile)
            .filter { $0.name.hasPrefix("lenta-settings-v") && Self.migrationName($0.name) }.compactMap { file in
            let stamp = file.name.dropLast(5).components(separatedBy: "-").last.flatMap(Double.init)
            guard let stamp else { return nil }
            return SettingsBackupRecord(id: file.id, name: file.name, date: Date(timeIntervalSince1970: stamp > 1_000_000_000_000 ? stamp / 1000 : stamp), device: file.description ?? "Mac")
        }.sorted { $0.date > $1.date }
    }
    func downloadSettingsBackup(_ record: SettingsBackupRecord) async throws -> Data {
        guard record.name.hasPrefix("lenta-settings-v"), Self.migrationName(record.name) else { throw HistoryError.invalidOperation }
        let data = try await request(path: "files/\(record.id)", query: ["alt": "media"],maximumBytes: CloudSettingsBackup.limit)
        try CloudSettingsBackup.validateTransport(data, name: record.name)
        return data
    }

    private func authorizationToken() async throws -> String {
        if let tokenOverride { return try await tokenOverride() }
        return location.folderID == nil ? try await auth.accessToken() : try await auth.folderAccessToken()
    }
    func describeSelectedFolder() async throws -> DriveLocation {
        refreshAccount()
        guard let id = location.folderID, location.valid else { throw HistoryError.invalidOperation }
        let data = try await request(path: "files/\(id)", query: ["fields": "id,name,mimeType,shared,driveId,capabilities(canAddChildren)"])
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["mimeType"] as? String == "application/vnd.google-apps.folder", object["id"] as? String == id,
              let capabilities = object["capabilities"] as? [String: Any], capabilities["canAddChildren"] as? Bool == true,
              let name = object["name"] as? String else { throw LentaError.message(L10n.tr("Выберите папку Google Drive, в которую можно добавлять файлы.")) }
        // An omitted sharing flag is insufficient evidence of private storage.
        sharedFolder = (object["shared"] as? Bool) != false || object["driveId"] != nil
        let value = DriveLocation(folderID: id, name: name); guard value.valid else { throw HistoryError.invalidOperation }; return value
    }
    private func files(prefix: String, fields: String = "id,name,description", limit: Int = 30000,
                       isEnabled: (@MainActor () -> Bool)? = nil) async throws -> [DriveFile] {
        var files: [DriveFile] = [], token: String?
        var seenTokens = Set<String>()
        repeat {
            var query = ["spaces": "appDataFolder", "q": "trashed = false and name contains '\(prefix)'", "fields": "incompleteSearch,nextPageToken,files(\(fields))", "pageSize": "1000"]
            if let token { query["pageToken"] = token }
            let page = try JSONDecoder().decode(Page.self, from: await request(path: "files", query: query, isEnabled: isEnabled))
            guard page.incompleteSearch != true else { throw HistoryError.corruptRecord }
            files += page.files
            token = try page.nextToken(seen: &seenTokens)
            guard files.count <= limit else { throw HistoryError.oversizedRecord }
        } while token != nil
        return files
    }
    static func migrationName(_ name: String) -> Bool {
        if validName(name) || SettingsSyncKey(name: name) != nil || CloudVault.validName(name) || CloudArchiveIndex.validName(name) { return true }
        let pattern = "^lenta-(collections|device)-v1-[a-f0-9]{64}\\.(json|bin)$|^lenta-settings-v[12]-[a-f0-9]{64}-[0-9]{10,16}\\.json$"
        return name.range(of: pattern, options: .regularExpression) != nil
    }
    func migrationObjects() async throws -> [StorageObject] {
        let records = try await files(prefix: "lenta-", fields: "id,name,version")
        return try records.filter { Self.migrationName($0.name) }.map { file in
            guard let version = file.version, let number = Int64(version), number >= 0 else { throw HistoryError.invalidOperation }
            return StorageObject(id: file.id, name: file.name, version: version)
        }
    }
    func migrationRead(_ object: StorageObject) async throws -> Data {
        if SettingsSyncKey(name: object.name) != nil { return try await readSettingsSync(object) }
        guard Self.migrationName(object.name) else { throw HistoryError.invalidOperation }
        return try await request(path: "files/\(object.id)", query: ["alt": "media"])
    }
    func migrationWrite(name: String, bytes: Data) async throws {
        // Older clients can still auto-enroll from appData. Never import a roster here.
        guard location.folderID != nil || !CloudVault.validName(name) else { throw HistoryError.invalidOperation }
        guard Self.migrationName(name) else { throw HistoryError.invalidOperation }
        if SettingsSyncKey(name: name) != nil {
            try SettingsSyncKey.validateTransport(bytes)
            return try await uploadObject(name: name, bytes: bytes, retryTransient: false)
        }
        let description = name.hasPrefix("lenta-settings-v1-") ? (try? SettingsSnapshot.decode(bytes).deviceName) : nil
        try await uploadObject(name: name, bytes: bytes, description: description)
    }
    private static let routingName = "lenta-storage-v1.json"

    private func routingFile() async throws -> DriveFile? {
        guard location.folderID == nil else { throw HistoryError.invalidOperation }
        let records = try await files(prefix: Self.routingName).filter { $0.name == Self.routingName }
        guard records.count <= 1 else { throw LentaError.message(L10n.tr("Найдено несколько настроек хранилища. Обмен остановлен.")) }
        return records.first
    }

    private func readRouting(_ object: DriveFile) async throws -> DriveLocation {
        let data = try await request(path: "files/\(object.id)", query: ["alt": "media"], maximumBytes: 4096)
        guard data.count <= 4096 else { throw HistoryError.oversizedRecord }
        let value = try JSONDecoder().decode(DriveLocation.self, from: data)
        guard value.valid else { throw HistoryError.invalidOperation }
        return value
    }

    func routing() async throws -> DriveLocation {
        try await recordedRoute() ?? .hidden
    }

    func recordedRoute() async throws -> DriveLocation? {
        guard let object = try await routingFile() else { return nil }
        return try await readRouting(object)
    }
    func saveRouting(_ value: DriveLocation, expected: DriveLocation? = nil) async throws {
        guard location.folderID == nil, value.valid else { throw HistoryError.invalidOperation }
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= 4096 else { throw HistoryError.oversizedRecord }
        if let file = try await routingFile() {
            if let expected, try await readRouting(file).folderID != expected.folderID { throw DriveRouteChange.interrupted }
            _ = try await request(path: "files/\(file.id)", query: ["uploadType": "media"], method: "PATCH", body: bytes, contentType: "application/json", upload: true)
            return
        }
        guard expected?.folderID == nil else { throw DriveRouteChange.interrupted }
        // Drive does not enforce unique names. A lost response may already have
        // committed the POST; never replay it or PATCH a newly discovered pointer.
        do {
            try await uploadObject(name: Self.routingName, bytes: bytes, retryTransient: false)
        } catch {
            try Task.checkCancellation()
            if let failure = error as? GoogleDriveFailure {
                guard failure.retryable else { throw failure }
            } else if let failure = error as? URLError {
                guard failure.code != .cancelled else { throw failure }
            } else { throw error }
            // Absence defaults to .hidden for ordinary reads, but is not proof
            // that even an explicit .hidden write succeeded.
            guard let file = try await routingFile() else { throw error }
            guard try await readRouting(file) == value else { throw HistoryError.invalidOperation }
        }
    }

    private func request(path: String, query: [String: String], method: String = "GET", body: Data? = nil,
                         contentType: String? = nil, upload: Bool = false, retryTransient: Bool = true,
                         maximumBytes: Int = OperationCodec.maximumBytes,
                         oversizedSuccessError: Error = HistoryError.oversizedRecord,
                         protectedPublication: ProtectedDriveTransport.Publication? = nil,
                         simpleChannel: Bool = false,
                         isEnabled: (@MainActor () -> Bool)? = nil) async throws -> Data {
        let filePrefix = "files/"
        if path.hasPrefix(filePrefix) && !Self.validDriveID(path.dropFirst(filePrefix.count)) {
            throw HistoryError.invalidOperation
        }
        var query = query
        if path == "files", method == "GET", query["spaces"] == "appDataFolder", let folder = location.folderID {
            guard location.valid else { throw HistoryError.invalidOperation }
            query["spaces"] = "drive"; query["q"] = (query["q"] ?? "trashed = false") + " and '\(folder)' in parents"
        }
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "www.googleapis.com"
        endpoint.path = (upload ? "/upload/drive/v3/" : "/drive/v3/") + path
        endpoint.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = endpoint.url else { throw HistoryError.invalidOperation }
        var request = URLRequest(url: url)
        request.httpMethod = method; request.httpBody = body
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        let limit = path == "files" ? 8_000_000 : (query["alt"] == "media" ? maximumBytes : 1_000_000)
        return try await send(request, limit: limit, retryTransient: retryTransient,
                              oversizedSuccessError: oversizedSuccessError,
                              protectedPublication: protectedPublication, simpleChannel: simpleChannel, isEnabled: isEnabled).0
    }

    private func send(_ template: URLRequest, limit: Int, retryTransient: Bool,
                      oversizedSuccessError: Error = HistoryError.oversizedRecord,
                      uploadGeneration: UUID? = nil, protectedPublication: ProtectedDriveTransport.Publication? = nil,
                      simpleChannel: Bool = false,
                      isEnabled: (@MainActor () -> Bool)? = nil) async throws -> (Data, HTTPURLResponse) {
        let generation = uploadGeneration ?? auth.generation
        let ordinary = simpleChannel || simpleContentAccess != nil
        guard !ordinary || (location.folderID == nil && protectedPublication == nil) else { throw HistoryError.invalidOperation }
        let mutating = !["GET", "HEAD"].contains(template.httpMethod ?? "GET")
        let guarded = mutating && (tokenOverride == nil || protectedPublication != nil)
        let account = guarded ? auth.revisionScope : nil
        func checkAccount() throws {
            if guarded, account == nil || auth.revisionScope != account { throw CancellationError() }
            try Task.checkCancellation()
            guard auth.generation == generation, isEnabled?() != false, simpleContentAccess?() != false
            else { throw CancellationError() }
        }
        // Retry transient server/quota failures. Retrying an ambiguous POST can produce a
        // duplicate immutable object; operation UUIDs make replay idempotent.
        var attempt = 0
        var refreshedAuthorization = false
        let scope: GoogleOAuth.RecoveryScope = location.folderID == nil ? .account : .folder
        while true {
            try checkAccount()
            var request = template
            request.timeoutInterval = 45
            let token = try await authorizationToken()
            try checkAccount()
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let gate = guarded ? try (ordinary ? auth.simplePublicationGate() : auth.publicationGate()) : nil
            let ticket: CloudPublicationGate.Ticket?
            if let protectedPublication {
                let intent = protectedPublication.intent
                if intent.generation == 0 {
                    guard location.folderID == nil, request.httpMethod == "POST",
                          ProtectedPairing.recognizes(intent) else { throw HistoryError.invalidOperation }
                    ticket = try gate?.beginLegacyWrite(intent)
                } else {
                    ticket = try gate?.beginWrite(intent, continuingPartial: request.httpMethod == "PUT")
                }
                protectedPublication.rejected = false
                protectedPublication.dispatched = true
            } else {
                ticket = try gate?.beginLegacyWrite()
            }
            let data: Data
            let reply: HTTPURLResponse
            do {
                let strict = uploadGeneration != nil || protectedPublication != nil || ordinary
                let result = try await http.data(for: request, maximumBytes: limit,
                    sameOriginOnly: strict, allowRedirects: !strict, oversizedSuccessError: oversizedSuccessError)
                guard let response = result.1 as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                (data, reply) = (result.0, response)
            } catch {
                if let ticket { try gate?.markUnknown(ticket) }
                if protectedPublication != nil { throw ProtectedDriveTransport.Failure.unconfirmed }
                throw error
            }
            let http = reply
            if let ticket {
                let incomplete = uploadGeneration != nil && DriveResumableUpload.isIntermediate(request, http)
                try gate?.finish(ticket, statusCode: http.statusCode, resumableIncomplete: incomplete)
                if let protectedPublication {
                    protectedPublication.rejected = CloudPublicationGate.definitivelyRejected(statusCode: http.statusCode)
                    guard (200...201).contains(http.statusCode) || incomplete || protectedPublication.rejected else {
                        throw ProtectedDriveTransport.Failure.unconfirmed
                    }
                }
            }
            try checkAccount()
            // Only the upload protocol can decide whether a PUT needs a status query.
            if uploadGeneration != nil, request.httpMethod == "PUT", http.statusCode != 401 {
                return (data, http)
            }
            if (200..<300).contains(http.statusCode) {
                guard data.count <= OperationCodec.maximumBytes else { throw LentaError.message(L10n.tr("Входящая запись превышает лимит alpha-версии.")) }
                return (data, http)
            }
            let failure = GoogleDriveFailure(statusCode: http.statusCode, body: data)
            if failure.requiresReauthorization, tokenOverride == nil, protectedPublication == nil {
                if !refreshedAuthorization {
                    refreshedAuthorization = true
                    _ = try await auth.refreshAfterUnauthorized(token, scope: scope)
                    continue
                }
                auth.markRecoveryRequired(scope: scope, rejectedToken: token)
            }
            if retryTransient, failure.retryable, attempt < 3 {
                let seconds = GoogleDriveFailure.retryDelay(retryAfter: http.value(forHTTPHeaderField: "Retry-After"), attempt: attempt)
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                continue
            }
            throw failure
        }
    }
}

extension GoogleDriveProvider {
    var protectedAccount: String? { auth.revisionScope }
    var protectedGeneration: UUID { auth.generation }

    func protectedGate() throws -> CloudPublicationGate { try auth.publicationGate() }

    func reserveProtectedID(enabled: @escaping @MainActor () -> Bool) async throws -> String {
        try await reserveProtectedIDs(count: 1, enabled: enabled)[0]
    }

    func reserveProtectedIDs(count: Int, enabled: @escaping @MainActor () -> Bool) async throws -> [String] {
        guard (1...20).contains(count) else { throw HistoryError.invalidOperation }
        struct Generated: Decodable { let ids: [String]; let space: String }
        let space = location.folderID == nil ? "appDataFolder" : "drive"
        let bytes = try await request(path: "files/generateIds", query: ["count": String(count), "space": space,
                                      "type": "files", "fields": "ids,space"], retryTransient: false, isEnabled: enabled)
        let result = try JSONDecoder().decode(Generated.self, from: bytes)
        guard result.space == space, result.ids.count == count,
              result.ids.allSatisfy({ Self.validDriveID($0) }), Set(result.ids).count == count else {
            throw HistoryError.corruptRecord
        }
        return result.ids
    }

    private static let protectedFields = "id,name,trashed,parents,spaces,version,sha256Checksum,size"

    private func checkedProtectedFile(_ file: DriveFile, limit: Int) throws -> RemoteObject {
        let space = location.folderID == nil ? "appDataFolder" : "drive"
        guard file.trashed == false, file.spaces == [space], Self.validDriveID(file.id),
              location.folderID.map({ file.parents == [$0] }) ?? true,
              let version = file.validVersion, let sha = file.sha256Checksum,
              Self.hasDigestName(sha, prefix: "", suffix: ""), let value = file.size,
              let size = Int(value), size > 0, String(size) == value else { throw HistoryError.corruptRecord }
        guard size <= limit else { throw HistoryError.oversizedRecord }
        return RemoteObject(id: file.id, name: file.name, revision: version, sha256: sha)
    }

    func protectedObjects(prefix: String, limit: Int, maximumBytes: Int,
                          requireExplicitCompletion: Bool = false,
                          enabled: @escaping @MainActor () -> Bool) async throws -> [RemoteObject] {
        guard location.valid, prefix.hasPrefix("lenta-v2-"), prefix.count <= 100,
              Self.validDriveID(prefix), limit <= 30_000 else { throw HistoryError.invalidOperation }
        var result: [RemoteObject] = []
        var tokens = Set<String>(), ids = Set<String>(), names = Set<String>()
        var token: String?
        repeat {
            guard tokens.count < 64 else { throw HistoryError.oversizedRecord }
            var query = ["spaces": "appDataFolder", "q": "trashed = false and name contains '\(prefix)'",
                         "fields": "incompleteSearch,nextPageToken,files(\(Self.protectedFields))", "pageSize": "1000"]
            if let token { query["pageToken"] = token }
            let bytes = try await request(path: "files", query: query, isEnabled: enabled)
            let page = try JSONDecoder().decode(Page.self, from: bytes)
            guard page.incompleteSearch != true, !requireExplicitCompletion || page.incompleteSearch == false,
                  page.files.count <= 1000, result.count + page.files.count <= limit else { throw HistoryError.oversizedRecord }
            for row in page.files {
                guard row.name.hasPrefix(prefix), row.name.utf8.count <= 250, names.insert(row.name).inserted,
                      ids.insert(row.id).inserted else { throw HistoryError.identityCollision }
                result.append(try checkedProtectedFile(row, limit: maximumBytes))
            }
            token = try page.nextToken(seen: &tokens)
        } while token != nil
        return result
    }

    func protectedRead(_ object: RemoteObject, limit: Int, simpleChannel: Bool = false,
                       enabled: @escaping @MainActor () -> Bool) async throws -> Data {
        guard location.valid, Self.validDriveID(object.id), let digest = object.sha256 else {
            throw HistoryError.invalidOperation
        }
        let bytes = try await request(path: "files/\(object.id)", query: ["alt": "media"],
                                      maximumBytes: limit, simpleChannel: simpleChannel, isEnabled: enabled)
        guard CloudVault.identity(bytes) == digest else { throw HistoryError.corruptRecord }
        return bytes
    }

    private func acceptsProtectedIntent(_ intent: CloudPublicationGate.Intent) -> Bool {
        guard Self.validDriveID(intent.id) else { return false }
        if ProtectedPairing.recognizes(intent) { return location.folderID == nil }
        return intent.generation > 0 && intent.name.hasPrefix("lenta-v2-\(intent.scope)-")
    }

    func protectedUpload(_ publication: ProtectedDriveTransport.Publication, data: Data,
                         enabled: @escaping @MainActor () -> Bool) async throws {
        let intent = publication.intent
        guard acceptsProtectedIntent(intent), CloudVault.identity(data) == intent.sha256 else { throw HistoryError.invalidOperation }
        try await uploadObject(name: intent.name, bytes: data, retryTransient: false,
                               protectedPublication: publication, isEnabled: enabled)
    }

    func protectedVerify(_ intent: CloudPublicationGate.Intent, limit: Int, recovering: Bool,
                         enabled: @escaping @MainActor () -> Bool) async throws -> Bool {
        guard acceptsProtectedIntent(intent) else {
            throw HistoryError.invalidOperation
        }
        let metadata: Data
        do {
            metadata = try await request(path: "files/\(intent.id)", query: ["fields": Self.protectedFields],
                                         retryTransient: false, isEnabled: enabled)
        } catch let failure as GoogleDriveFailure where recovering && failure.statusCode == 404 {
            // Never infer failure of a submitted object from absence. A
            // confirmed partial upload has not submitted a complete file.
            guard enabled() else { throw CancellationError() }
            let gate = try auth.publicationGate()
            if try gate.hasPendingWrite() {
                do { try gate.abandonConfirmedPartial(intent) }
                catch CloudPublicationGate.Failure.unknownOutcome { throw failure }
            }
            return false
        }
        let file = try JSONDecoder().decode(DriveFile.self, from: metadata)
        let object = try checkedProtectedFile(file, limit: limit)
        guard object.id == intent.id, object.name == intent.name, object.sha256 == intent.sha256 else {
            throw HistoryError.identityCollision
        }
        _ = try await protectedRead(object, limit: limit, enabled: enabled)
        guard enabled() else { throw CancellationError() }
        try auth.publicationGate().reconcile(intent)
        return true
    }
}

// Control files belong only to the hidden app-data space. Never copy them with
// a folder migration or issue one of these requests against a shared folder.
extension GoogleDriveProvider {
    private static func simpleName(_ name: String) -> Bool {
        (name.hasPrefix("lenta-simple-key-v1-") || name.hasPrefix("lenta-simple-mode-v1-") ||
         name.hasPrefix(SimpleDriveDevices.prefix)) && name.utf8.count <= 250 &&
        name.allSatisfy { $0 == "." || ($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")) }
    }

    private func simpleGuard(_ enabled: @escaping @MainActor () -> Bool) throws -> @MainActor () -> Bool {
        guard location.valid, location.folderID == nil, let account = auth.revisionScope else {
            throw HistoryError.invalidOperation
        }
        let generation = auth.generation
        return { [auth] in
            !Task.isCancelled && auth.generation == generation && auth.revisionScope == account && enabled()
        }
    }

    private func simpleFiles(prefix: String, limit: Int, maximumBytes: Int, includeDescription: Bool,
                             enabled: @escaping @MainActor () -> Bool) async throws -> [(RemoteObject, String?)] {
        guard Self.simpleName(prefix), (1...1024).contains(limit),
              (1...4096).contains(maximumBytes) else { throw HistoryError.invalidOperation }
        let active = try simpleGuard(enabled)
        var rows: [(RemoteObject, String?)] = []
        var ids = Set<String>(), seen = Set<String>(), token: String?
        let fields = Self.protectedFields + (includeDescription ? ",description" : "")
        repeat {
            guard active() else { throw CancellationError() }
            guard seen.count < 16 else { throw HistoryError.oversizedRecord }
            var query = ["spaces": "appDataFolder", "q": "trashed = false and name contains '\(prefix)'",
                         "fields": "incompleteSearch,nextPageToken,files(\(fields))", "pageSize": String(min(1000, limit))]
            if let token { query["pageToken"] = token }
            let data = try await request(path: "files", query: query, simpleChannel: true, isEnabled: active)
            let page = try JSONDecoder().decode(Page.self, from: data)
            guard page.incompleteSearch == false else { throw HistoryError.corruptRecord }
            guard page.files.count <= 1000, rows.count + page.files.count <= limit else { throw HistoryError.oversizedRecord }
            for file in page.files {
                guard Self.simpleName(file.name), file.name.hasPrefix(prefix), ids.insert(file.id).inserted,
                      (file.description?.utf8.count ?? 0) <= 4096 else { throw HistoryError.corruptRecord }
                // Independent uploads can have the same logical name. Callers must
                // reconcile them by content and never depend on listing order.
                rows.append((try checkedProtectedFile(file, limit: maximumBytes), file.description))
            }
            token = try page.nextToken(seen: &seen)
        } while token != nil
        guard active() else { throw CancellationError() }
        return rows
    }

    func hasProtectedObjects(enabled: @escaping @MainActor () -> Bool) async throws -> Bool {
        let active = try simpleGuard(enabled)
        var token: String?
        var tokens = Set<String>()
        repeat {
            guard tokens.count < 64 else { throw HistoryError.oversizedRecord }
            var query = ["spaces": "appDataFolder", "q": "trashed = false and name contains 'lenta-v2-' and not name contains 'lenta-v2-enroll-'",
                         "fields": "incompleteSearch,nextPageToken,files(id,name)", "pageSize": "1"]
            if let token { query["pageToken"] = token }
            let page = try JSONDecoder().decode(Page.self,
                from: await request(path: "files", query: query, simpleChannel: true, isEnabled: active))
            guard page.incompleteSearch != true else { throw HistoryError.corruptRecord }
            if !page.files.isEmpty { return true }
            token = try page.nextToken(seen: &tokens)
        } while token != nil
        return false
    }

    func simpleObjects(prefix: String, limit: Int, maximumBytes: Int,
                       enabled: @escaping @MainActor () -> Bool) async throws -> [RemoteObject] {
        try await simpleFiles(prefix: prefix, limit: limit, maximumBytes: maximumBytes,
                              includeDescription: false, enabled: enabled).map { $0.0 }
    }

    func simpleRead(_ object: RemoteObject, limit: Int, enabled: @escaping @MainActor () -> Bool) async throws -> Data {
        guard Self.simpleName(object.name), (1...4096).contains(limit) else {
            throw HistoryError.invalidOperation
        }
        let active = try simpleGuard(enabled)
        let bytes = try await protectedRead(object, limit: limit, simpleChannel: true, enabled: active)
        guard active() else { throw CancellationError() }
        return bytes
    }

    func simpleAppend(name: String, bytes: Data, enabled: @escaping @MainActor () -> Bool) async throws {
        guard Self.simpleName(name), (1...4096).contains(bytes.count) else {
            throw HistoryError.invalidOperation
        }
        let active = try simpleGuard(enabled)
        try await uploadObject(name: name, bytes: bytes, retryTransient: false, simpleChannel: true, isEnabled: active)
        guard active() else { throw CancellationError() }
    }

    func simpleDeviceRows(enabled: @escaping @MainActor () -> Bool) async throws -> [(RemoteObject, String?)] {
        try await simpleFiles(prefix: SimpleDriveDevices.prefix, limit: 1024, maximumBytes: 128,
                              includeDescription: true, enabled: enabled)
    }

    func simplePresence(name: String, description: String, replacing: RemoteObject?,
                        enabled: @escaping @MainActor () -> Bool) async throws {
        guard Self.simpleName(name), name.hasPrefix(SimpleDriveDevices.presencePrefix),
              description.utf8.count <= 4096 else { throw HistoryError.invalidOperation }
        let active = try simpleGuard(enabled)
        if let replacing {
            guard replacing.name == name else { throw HistoryError.invalidOperation }
            _ = try await request(path: "files/\(replacing.id)", query: ["fields": "id"], method: "PATCH",
                                  body: JSONSerialization.data(withJSONObject: ["description": description]),
                                  contentType: "application/json", simpleChannel: true, isEnabled: active)
        } else {
            try await uploadObject(name: name, bytes: Data(name.utf8), description: description,
                                   retryTransient: false, simpleChannel: true, isEnabled: active)
        }
        guard active() else { throw CancellationError() }
    }
}
