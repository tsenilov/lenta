import Foundation

public struct SyncReport: Equatable, Sendable {
    public var downloaded: Int
    public var uploaded: Int
    public var pending: Int
    public var journalCount: Int
    package init(downloaded: Int, uploaded: Int, pending: Int, journalCount: Int) {
        self.downloaded = downloaded
        self.uploaded = uploaded
        self.pending = pending
        self.journalCount = journalCount
    }
    static let compactionThreshold = 18_000
    public var largeJournal: Bool { journalCount >= Self.compactionThreshold }
}

/// A before and after pair produced by one journal commit.
package struct CommittedHistoryRecord {
    let previous: Clip?
    let current: Clip
    let metadataOnly: Bool
    package var unavailableForPaste: Bool { current.deleted || current.content == nil }

    fileprivate init(previous: Clip?, current: Clip, change: Change) {
        self.previous = previous
        self.current = current
        switch change {
        case .favorite, .collection, .title, .touch:
            metadataOnly = true
        case .insert, .delete, .purge:
            metadataOnly = false
        }
    }
}

/// Only reuse a verified cloud revision while the same decryption keys are available.
package protocol RevisionScopedCipher: EnvelopeCipher {
    var revisionKeyScope: String { get }
}

private extension HistoryOperation {
    var isDeletionMarker: Bool {
        switch change {
        case .delete, .purge: return true
        default: return false
        }
    }
}

@MainActor public final class HistorySession {
    private struct VerifiedRevisions: Codable {
        let scope: String
        let handles: [UUID: RemoteObject]
    }
    private var revisionKeyScope: String?
    public private(set) var replica: Replica
    public private(set) var syncing = false
    // File handles let this session detect replacements even without revision metadata.
    private var remoteHandles: [UUID: RemoteObject] = [:]
    // A successful reconciliation with no outstanding uploads or maintenance.
    // Invalidate on every local commit, including imports and retention.
    private var reconciledSnapshot: UUID?
    private var loadedRevisions = false
    private var revisionsChanged = false

    // Only metadata for successfully decoded versions is eligible. Keep it
    // encrypted with the local journal key, never the rotating transfer key.
    // Missing/corrupt caches simply cause revalidation and cannot hide new IDs.
    private var revisionURL: URL? {
        (journal as? EncryptedFileJournal)?.directory.appendingPathComponent(".lenta-cloud-revisions-v1")
    }

    private func loadRevisions(scope: String?) async {
        if scope == nil || revisionKeyScope != scope {
            remoteHandles.removeAll()
            loadedRevisions = false
            revisionKeyScope = scope
        }
        guard !loadedRevisions, let scope, let url = revisionURL else { return }
        loadedRevisions = true
        let key = cipher
        let cached = await Task.detached(priority: .utility) { () -> [UUID: RemoteObject] in
            guard let bytes = try? BoundedFile.read(url, maximumBytes: 16_000_000),
                  let data = try? key.open(bytes),
                  let cache = try? JSONDecoder().decode(VerifiedRevisions.self, from: data),
                  cache.scope == scope else { return [:] }
            return cache.handles
        }.value
        remoteHandles = cached.filter { replica.operations[$0.key] != nil && $0.value.revision != nil }
    }

    private func saveRevisions() async {
        guard revisionsChanged, let scope = revisionKeyScope, let url = revisionURL else { return }
        revisionsChanged = false
        let snapshot = remoteHandles, key = cipher
        await Task.detached(priority: .utility) {
            let entries = snapshot.filter { $0.value.revision != nil }
            guard let data = try? JSONEncoder().encode(VerifiedRevisions(scope: scope, handles: entries)), data.count < 16_000_000,
                  let bytes = try? key.seal(data) else { return }
            try? bytes.write(to: url, options: .atomic)
        }.value
    }

    public var changed: (() -> Void)?
    public var committed: ((Clip?, Clip) -> Void)?
    package var snapshotCommitted: ((CommittedHistoryRecord) -> Void)?
    package var editCleanupFailed: ((Error) -> Void)?
    private var fingerprints: [String: Set<UUID>] = [:]
    public var hasPendingWrites: Bool { writing || !writers.isEmpty }
    private var writing = false
    private var writers: [CheckedContinuation<Void, Never>?] = []
    private var writerHead = 0

    public func duplicate(fingerprint: String) -> Clip? {
        fingerprints[fingerprint]?.lazy.compactMap { self.replica.clips[$0] }.max {
            $0.lastUsed == $1.lastUsed ? $0.id > $1.id : $0.lastUsed < $1.lastUsed
        }
    }
    private func index(_ clip: Clip, removing: Bool) {
        guard !clip.deleted, let content = clip.content, content.stamp.device == replica.device else { return }
        let key = content.value.fingerprint
        if removing {
            fingerprints[key]?.remove(clip.id)
            if fingerprints[key]?.isEmpty == true { fingerprints.removeValue(forKey: key) }
        } else { fingerprints[key, default: []].insert(clip.id) }
    }
    private func applyCommitted(_ operation: HistoryOperation, fromCloud: Bool = false) {
        if !fromCloud { reconciledSnapshot = nil }
        let previous = replica.clips[operation.clipID]
        if let previous { index(previous, removing: true) }
        if case .purge(let ids) = operation.change {
            reconciledSnapshot = nil
            for id in ids where !replica.purgedOperationIDs.contains(id) {
                pendingCompactionIDs.insert(id)
                if remoteHandles.removeValue(forKey: id)?.revision != nil { revisionsChanged = true }
            }
        }
        replica.apply(operation)
        if let current = replica.clips[operation.clipID] {
            index(current, removing: false)
            snapshotCommitted?(CommittedHistoryRecord(previous: previous, current: current, change: operation.change))
            committed?(previous, current)
        }
        changed?()
    }
    private func acquireWriter() async {
        if !writing { writing = true; return }
        await withCheckedContinuation { writers.append($0) }
    }
    private func releaseWriter() {
        guard !writers.isEmpty else { writing = false; return }
        // Clear the consumed continuation immediately. The live suffix starts at writerHead.
        let next = writers[writerHead]!
        writers[writerHead] = nil
        writerHead += 1
        let remaining = writers.count - writerHead
        if remaining == 0 {
            writers.removeAll()
            writerHead = 0
        } else if writerHead >= 64 && writerHead >= remaining {
            // Copy only when enough dequeues have paid for the remaining slots.
            writers = Array(writers[writerHead...])
            writerHead = 0
        }
        // Keep ownership during the handoff, even if the queue is now empty.
        next.resume()
    }
    /// The main actor is released during encoding, encryption and disk I/O.
    /// A FIFO gate covers stamp allocation through durable commit, so concurrent
    /// captures and sync cannot allocate the same clock or publish early state.
    @discardableResult public func changeAsync(_ change: Change, clipID: UUID) async throws -> HistoryOperation {
        await acquireWriter(); defer { releaseWriter() }
        return try await commitAsync(change, clipID: clipID, onCleanupFailure: editCleanupFailed)
    }
    package func clearCollectionAsync(_ identity: String, clipID: UUID, isCurrent: () -> Bool) async throws {
        await acquireWriter()
        defer { releaseWriter() }
        // A preceding writer may have moved the clip while this edit was waiting.
        guard isCurrent(), let clip = replica.clips[clipID], !clip.deleted, clip.content != nil,
              clip.collection?.value == identity else { return }
        try await commitAsync(.collection(""), clipID: clipID, onCleanupFailure: editCleanupFailed)
    }

    @discardableResult private func commitAsync(_ change: Change, clipID: UUID,
                                                onCleanupFailure: ((Error) -> Void)? = nil) async throws -> HistoryOperation {
        guard replica.clock < UInt64.max - 2 else { throw HistoryError.invalidOperation }
        let operation = HistoryOperation(clipID: clipID, stamp: Stamp(counter: replica.clock + 1, device: replica.device), change: change)
        try OperationCodec.validate(operation)
        if let background = journal as? any AsyncOperationJournal { try await background.appendAsync(operation) }
        else { try journal.append(operation) }
        applyCommitted(operation)
        do { try await compactAsync() }
        catch { try reportCommittedEditCleanupFailure(error, change: change, notify: onCleanupFailure) }
        return operation
    }
    private func reportCommittedEditCleanupFailure(_ error: Error, change: Change, notify: ((Error) -> Void)?) throws {
        if case .purge = change { throw error }
        guard let notify else { throw error }
        notify(error)
    }
    public func compactAsync() async throws {
        let pending = pendingCompactionIDs
        guard !pending.isEmpty else { return }
        if let background = journal as? any AsyncOperationJournal { try await background.discardAsync(pending) }
        else { try (journal as? any CompactableJournal)?.discard(pending) }
        pendingCompactionIDs.subtract(pending)
    }
    // Clip IDs and journal operation IDs are distinct. A metadata operation
    // alone cannot establish that the current content is in this journal.
    package func hasCurrentInsertion(for clipID: UUID, in operationIDs: Set<UUID>) -> Bool {
        guard !operationIDs.isEmpty, let content = replica.clips[clipID]?.content else { return false }
        for id in replica.operationIDs(for: clipID) where operationIDs.contains(id) {
            guard let operation = replica.operations[id], operation.stamp == content.stamp,
                  case .insert(let value) = operation.change, value == content.value else { continue }
            return true
        }
        return false
    }

    // A partial purge clears Clip.content. Keep its newest insertion in the last
    // batch so normal retention can still identify the owner after a restart.
    private func purgePlan(for clipID: UUID) -> (ids: [UUID], needsDelete: Bool) {
        var ids: [UUID] = []
        var needsDelete = true
        var newestInsertion: HistoryOperation?
        for id in replica.operationIDs(for: clipID) {
            guard let operation = replica.operations[id] else { continue }
            switch operation.change {
            case .purge: continue
            case .delete:
                // A peer may need its own marker for a source-scoped journal.
                if operation.stamp.device == replica.device { needsDelete = false }
            case .insert:
                if let newest = newestInsertion, newest.stamp >= operation.stamp {
                    ids.append(operation.id)
                } else {
                    if let newest = newestInsertion { ids.append(newest.id) }
                    newestInsertion = operation
                }
            default: ids.append(operation.id)
            }
        }
        if let newest = newestInsertion { ids.append(newest.id) }
        return (ids, needsDelete)
    }

    public func localClipIDsAwaitingPurge() -> Set<UUID> {
        var pending = Set<UUID>()
        for (clipID, clip) in replica.clips where clip.deleted {
            // A local delete can precede even the first purge batch, and
            // the remaining insertion may have originated on another Mac.
            // Conversely a peer's purge may have missed local offline edits.
            var local = false, hasData = false
            for id in replica.operationIDs(for: clipID) {
                guard let operation = replica.operations[id] else { continue }
                local = local || operation.stamp.device == replica.device
                hasData = hasData || !operation.isDeletionMarker
                if local && hasData {
                    pending.insert(clipID)
                    break
                }
            }
        }
        return pending
    }

    // A deletion wins over every edit, including those absent from its
    // purge list. Check the full replica before filtering by author for
    // sync or backup. A peer's marker may not be part of that projection.
    package func permitsPublication(_ operation: HistoryOperation) -> Bool {
        operation.isDeletionMarker || replica.clips[operation.clipID]?.deleted != true
    }

    public func purgeAsync(_ clipID: UUID, preservingSaved: Bool = false) async throws {
        _ = try await purgeAsync(clipID, preservingSaved: preservingSaved, lastUsedBefore: nil)
    }

    public func purgeAsync(_ clipID: UUID, preservingSaved: Bool, lastUsedBefore cutoff: Date?,
                           isCurrent: () -> Bool = { true }) async throws -> Bool {
        await acquireWriter(); defer { releaseWriter() }
        // App-local protections can change while waiting for the journal writer.
        guard isCurrent() else { return false }
        if let clip = replica.clips[clipID], !clip.deleted {
            if preservingSaved && (clip.isFavorite || !(clip.collection?.value.isEmpty ?? true)) { return false }
            if let cutoff, clip.content?.stamp.device != replica.device || clip.lastUsed >= cutoff { return false }
        }
        let (ids, needsDelete) = purgePlan(for: clipID)
        guard !ids.isEmpty else { try await compactAsync(); return false }
        if needsDelete { try await commitAsync(.delete, clipID: clipID) }
        for start in stride(from: 0, to: ids.count, by: OperationCodec.maximumPurgeIDs) {
            let end = min(start + OperationCodec.maximumPurgeIDs, ids.count)
            try await commitAsync(.purge(Array(ids[start..<end])), clipID: clipID)
        }
        return true
    }
    public func waitForWrites() async {
        await acquireWriter(); releaseWriter()
    }
    private func acceptAsync(_ operation: HistoryOperation) async throws {
        await acquireWriter(); defer { releaseWriter() }
        if replica.purgedOperationIDs.contains(operation.id) { return }
        try OperationCodec.validate(operation)
        if let known = replica.operations[operation.id] {
            guard known == operation else { throw HistoryError.identityCollision }; return
        }
        if let background = journal as? any AsyncOperationJournal { try await background.appendAsync(operation) }
        else { try journal.append(operation) }
        applyCommitted(operation, fromCloud: true)
        try await compactAsync()
    }
    private let journal: any OperationJournal
    private let cipher: any EnvelopeCipher
    private var pendingCompactionIDs: Set<UUID> = []

    private struct Replay: Sendable {
        let replica: Replica
        let fingerprints: [String: Set<UUID>]
        let cleanup: Set<UUID>
    }

    private nonisolated static func replay(_ loaded: [HistoryOperation], device: String,
                                           fullyEnumerated: Bool) throws -> Replay {
        var replica = Replica(device: device)
        // Check identities before replay. A purge can hide an earlier operation
        // from the replica, but contradictory journal records must survive for recovery.
        // The array already owns every payload. Only retain offsets for comparisons.
        var indexByID = Dictionary<UUID, Int>(minimumCapacity: loaded.count)
        for (index, operation) in loaded.enumerated() {
            try OperationCodec.validate(operation)
            if let previous = indexByID.updateValue(index, forKey: operation.id), loaded[previous] != operation {
                throw HistoryError.identityCollision
            }
        }
        for operation in loaded { replica.apply(operation) }
        var fingerprints: [String: Set<UUID>] = [:]
        for clip in replica.clips.values where !clip.deleted {
            guard let content = clip.content, content.stamp.device == device else { continue }
            fingerprints[content.value.fingerprint, default: []].insert(clip.id)
        }
        let purged = replica.purgedOperationIDs
        let cleanup = fullyEnumerated ? purged.intersection(indexByID.keys) : purged
        return Replay(replica: replica, fingerprints: fingerprints, cleanup: cleanup)
    }

    private init(replay: Replay, journal: any OperationJournal, cipher: any EnvelopeCipher) {
        self.journal = journal
        self.cipher = cipher
        replica = replay.replica
        fingerprints = replay.fingerprints
        pendingCompactionIDs = replay.cleanup
    }

    public convenience init(device: String, journal: any OperationJournal, cipher: any EnvelopeCipher) throws {
        let replay = try Self.replay(journal.load(), device: device, fullyEnumerated: journal is any FullyEnumeratedJournal)
        self.init(replay: replay, journal: journal, cipher: cipher)
        try compact()
    }

    package static func open(device: String, directory: URL, cipher: any EnvelopeCipher) async throws
        -> (session: HistorySession, library: LibrarySnapshot) {
        try await load(device: device, directory: directory, cipher: cipher) { LibrarySnapshot(replica: $0) }
    }

    // Staging is never displayed. Avoid building a second full search and
    // collection index for a journal that will be moved after validation.
    package static func openForRestore(device: String, directory: URL, cipher: any EnvelopeCipher) async throws -> HistorySession {
        try await load(device: device, directory: directory, cipher: cipher) { _ in () }.session
    }

    private static func load<Projection: Sendable>(device: String, directory: URL, cipher: any EnvelopeCipher,
                                                   project: @escaping @Sendable (Replica) -> Projection) async throws
        -> (session: HistorySession, library: Projection) {
        let journal = try EncryptedFileJournal(directory: directory, cipher: cipher)
        let records = try await journal.initialRecords()
        let (replay, library) = try await Task.detached(priority: .userInitiated) {
            let state = try Self.replay(records, device: device, fullyEnumerated: true)
            return (state, project(state.replica))
        }.value
        try Task.checkCancellation()
        let session = HistorySession(replay: replay, journal: journal, cipher: cipher)
        try await session.compactAsync()
        return (session, library)
    }

    @discardableResult public func change(_ change: Change, clipID: UUID) throws -> HistoryOperation {
        try commit(change, clipID: clipID, onCleanupFailure: editCleanupFailed)
    }

    @discardableResult private func commit(_ change: Change, clipID: UUID,
                                           onCleanupFailure: ((Error) -> Void)? = nil) throws -> HistoryOperation {
        guard !writing else { throw HistoryError.syncInProgress }
        // Validate and append before mutating state, without cloning the entire
        // operation dictionary for every copy/touch. Failed writes remain atomic.
        guard replica.clock < UInt64.max - 2 else { throw HistoryError.invalidOperation }
        let operation = HistoryOperation(clipID: clipID, stamp: Stamp(counter: replica.clock + 1, device: replica.device), change: change)
        try OperationCodec.validate(operation)
        try journal.append(operation)
        applyCommitted(operation)
        do { try compact() }
        catch { try reportCommittedEditCleanupFailure(error, change: change, notify: onCleanupFailure) }
        return operation
    }

    public func importOperations(_ operations: [HistoryOperation]) throws {
        guard !operations.isEmpty else { return }
        for operation in operations { try accept(operation) }
        // Replayed operations can already be committed while physical cleanup is pending.
        try compact()
    }

    /// Commits an operation after the caller has verified its sender and scope.
    package func importAuthenticatedOperation(_ operation: HistoryOperation) async throws {
        try await acceptAsync(operation)
    }

    /// Retry pending physical cleanup. Keep IDs queued until their discard succeeds.
    public func compact() throws {
        let pending = pendingCompactionIDs
        guard !pending.isEmpty else { return }
        if let compactable = journal as? any CompactableJournal {
            try compactable.discard(pending)
        } else if journal is any AsyncOperationJournal {
            // Only compactAsync() can perform this journal's pending discard.
            return
        }
        pendingCompactionIDs.subtract(pending)
    }
    public func purge(_ clipID: UUID) throws {
        let (ids, needsDelete) = purgePlan(for: clipID)
        guard !ids.isEmpty else { try compact(); return }
        if needsDelete { try commit(.delete, clipID: clipID) }
        for start in stride(from: 0, to: ids.count, by: OperationCodec.maximumPurgeIDs) {
            let end = min(start + OperationCodec.maximumPurgeIDs, ids.count)
            try commit(.purge(Array(ids[start..<end])), clipID: clipID)
        }
    }
    private func accept(_ operation: HistoryOperation) throws {
        guard !writing else { throw HistoryError.syncInProgress }
        if replica.purgedOperationIDs.contains(operation.id) { return }
        try OperationCodec.validate(operation)
        if let known = replica.operations[operation.id] {
            guard known == operation else { throw HistoryError.identityCollision }
            return
        }
        try journal.append(operation)
        applyCommitted(operation)
        try compact()
    }

    // Older register writes cannot affect the replicated state once a strictly
    // newer write exists. Keep equal stamps, original inserts and all tombstones.
    // The local journal remains intact. Every peer applies this same rule when
    // deciding whether to re-upload a missing operation after a compaction.
    private func superseded(_ operation: HistoryOperation) -> Bool {
        guard let clip = replica.clips[operation.clipID] else { return false }
        let current: Stamp?
        switch operation.change {
        case .favorite: current = clip.favorite?.stamp
        case .title: current = clip.title?.stamp
        case .touch: current = clip.touched?.stamp
        case .collection: current = clip.collection?.stamp
        case .insert, .delete, .purge: return false
        }
        guard let current else { return false }
        return operation.stamp < current
    }

    private func decodeRemote(_ object: RemoteObject, from provider: any SyncProvider,
                              cipher: any EnvelopeCipher) async throws -> HistoryOperation {
        try Task.checkCancellation()
        let encrypted = try await provider.download(object)
        try Task.checkCancellation()
        if encrypted.count > 262144 {
            let operation = try await Task.detached(priority: .utility) {
                try OperationCodec.decode(encrypted, name: object.name, cipher: cipher)
            }.value
            try Task.checkCancellation()
            return operation
        }
        return try OperationCodec.decode(encrypted, name: object.name, cipher: cipher)
    }

    public func synchronize(with provider: any SyncProvider, transportCipher: (any EnvelopeCipher)? = nil,
                            beforeUpload: @MainActor () async throws -> Void = {}) async throws -> SyncReport {
        try await synchronize(with: provider, transportCipher: transportCipher, uploadAllowed: nil, beforeUpload: beforeUpload)
    }

    package func synchronize(with provider: any SyncProvider, transportCipher: (any EnvelopeCipher)?,
                             uploadAllowed: ((HistoryOperation, Set<UUID>) -> Bool)?,
                             beforeUpload: @MainActor () async throws -> Void) async throws -> SyncReport {
        try Task.checkCancellation()
        let transport = transportCipher ?? cipher
        guard !syncing else { throw HistoryError.syncInProgress }
        syncing = true
        defer { syncing = false }
        try await compactAsync()
        var completedSnapshot: UUID?
        defer { reconciledSnapshot = completedSnapshot }
        let listing: JournalListing
        if let incremental = provider as? any IncrementalSyncProvider {
            listing = try await incremental.listJournal()
        } else {
            listing = JournalListing(objects: try await provider.list())
        }
        let objects = listing.objects
        let scope = transportCipher == nil ? "local" : (transport as? any RevisionScopedCipher)?.revisionKeyScope
        let compactJournal = objects.count >= SyncReport.compactionThreshold
        // New register writes can only supersede older values. A purge can
        // reset registers and is handled by the full upload/cleanup pass below.
        let incremental = reconciledSnapshot != nil && listing.base == reconciledSnapshot &&
            scope != nil && revisionKeyScope == scope && (!compactJournal || listing.changes.isEmpty)
        let incoming = incremental ? listing.changes : objects
        if !incremental, listing.snapshot != nil || objects.contains(where: { $0.revision != nil }) {
            await loadRevisions(scope: scope)
        }
        try Task.checkCancellation()
        var copiesByID: [UUID: [RemoteObject]] = [:]
        for object in incoming {
            try Task.checkCancellation()
            if let id = OperationCodec.identity(from: object.name) {
                copiesByID[id, default: []].append(object)
            }
        }
        var remoteIDs = Set<UUID>()
        var downloaded = 0, uploaded = 0
        var firstReadError: (any Error)?
        // Validate all new incoming objects before sending anything with this key.
        for object in incoming {
            try Task.checkCancellation()
            guard let id = OperationCodec.identity(from: object.name),
                  remoteIDs.insert(id).inserted,
                  let copies = copiesByID.removeValue(forKey: id) else { continue }
            if replica.purgedOperationIDs.contains(id) {
                reconciledSnapshot = nil
                continue
            }

            var otherHandles: Set<String> = []
            let otherCopies = copies.dropFirst().filter { $0.id != object.id && otherHandles.insert($0.id).inserted }
            // Unversioned transports can detect only a change of physical handle.
            // Drive revisions must be verified even on the first observation.
            if otherCopies.isEmpty, replica.operations[id] != nil {
                if remoteHandles[id] == nil, object.revision == nil { remoteHandles[id] = object }
                if remoteHandles[id] == object { continue }
            }

            let operation: HistoryOperation
            do {
                operation = try await decodeRemote(object, from: provider, cipher: transport)
                for copy in otherCopies {
                    let decoded = try await decodeRemote(copy, from: provider, cipher: transport)
                    guard decoded == operation else { throw HistoryError.identityCollision }
                }
            } catch {
                try Task.checkCancellation()
                // Only malformed individual records are recoverable within this pass.
                // A failed request (quota, auth, connectivity) has already exhausted
                // the transport's retry policy. Do not retry it for every other ID.
                guard let recordError = error as? HistoryError, recordError != .syncInProgress else { throw error }
                // Keep restoring independent IDs, but never accept a partially verified group.
                if firstReadError == nil { firstReadError = error }
                continue
            }
            if let known = replica.operations[id] {
                guard known == operation else {
                    if firstReadError == nil { firstReadError = HistoryError.identityCollision }
                    continue
                }
            } else {
                try await acceptAsync(operation)
                downloaded += 1
            }
            // Never remember a failed replacement: retries must validate it again.
            if replica.operations[id] != nil, remoteHandles[id] != object {
                if object.revision != nil { revisionsChanged = true }
                remoteHandles[id] = object
            }
        }
        // A partial restore must not publish local changes, delete objects or report success.
        if let firstReadError { throw firstReadError }
        try Task.checkCancellation()
        // Retention sees remote favorites and contributes purges to this upload snapshot.
        try await beforeUpload()
        try Task.checkCancellation()
        if incremental {
            if reconciledSnapshot != nil {
                await saveRevisions()
                try Task.checkCancellation()
                if reconciledSnapshot != nil {
                    completedSnapshot = listing.snapshot
                    return SyncReport(downloaded: downloaded, uploaded: 0, pending: 0, journalCount: objects.count)
                }
            }
            // A local commit during a download, retention or cache write, or a
            // purge affecting older entries, requires the complete inventory.
            for object in objects {
                try Task.checkCancellation()
                if let id = OperationCodec.identity(from: object.name) { remoteIDs.insert(id) }
            }
        }
        // Only this revision's purges will have their markers in the upload
        // snapshot below. A purge created during an awaited upload is pending;
        // it must not authorize cloud deletion before its marker is durable.
        let cleanupIDs: Set<UUID>
        if let uploadAllowed {
            cleanupIDs = Set(replica.operations.values.flatMap { operation -> [UUID] in
                guard remoteIDs.contains(operation.id) || uploadAllowed(operation, remoteIDs), case .purge(let ids) = operation.change
                else { return [] }
                return ids
            })
        } else { cleanupIDs = replica.purgedOperationIDs }
        var obsolete = Set<UUID>()
        var uploads: [HistoryOperation] = []
        for operation in replica.operations.values {
            if !remoteIDs.contains(operation.id) {
                if permitsPublication(operation), uploadAllowed?(operation, remoteIDs) != false,
                   !superseded(operation) { uploads.append(operation) }
            } else if compactJournal, obsolete.count < 100, superseded(operation) {
                // Bound maintenance requests per pass. Do not extend this set
                // with changes arriving during the uploads below.
                obsolete.insert(operation.id)
            }
        }
        uploads.sort { $0.stamp < $1.stamp }
        for operation in uploads {
            try Task.checkCancellation()
            // A user can purge an item while a previous upload is suspended.
            // Never resurrect its payload from this earlier snapshot.
            guard replica.operations[operation.id] != nil, permitsPublication(operation),
                  uploadAllowed?(operation, remoteIDs) != false else { continue }
            let encrypted: Data
            if case .insert(let content) = operation.change, content.payloadBytes > 262144 {
                encrypted = try await Task.detached(priority: .utility) { try OperationCodec.encode(operation, cipher: transport) }.value
                try Task.checkCancellation()
            } else { encrypted = try OperationCodec.encode(operation, cipher: transport) }
            try Task.checkCancellation()
            guard replica.operations[operation.id] != nil, permitsPublication(operation) else { continue }
            try await provider.upload(name: OperationCodec.filename(operation.id), ciphertext: encrypted)
            try Task.checkCancellation()
            remoteIDs.insert(operation.id)
            uploaded += 1
        }
        // Remove payloads only after their deletion and purge markers are durably uploaded.
        var journalCount = objects.count + uploaded
        if let removable = provider as? any RemovableSyncProvider {
            for object in objects {
                try Task.checkCancellation()
                if let id = OperationCodec.identity(from: object.name), cleanupIDs.contains(id) || (obsolete.contains(id) && replica.operations[id] != nil) {
                    try await removable.delete(object)
                    try Task.checkCancellation()
                    journalCount -= 1
                    if remoteHandles.removeValue(forKey: id)?.revision != nil { revisionsChanged = true }
                }
            }
        }
        await saveRevisions()
        try Task.checkCancellation()
        // Count current operations after all transfers, including changes made during sync.
        var pending = 0
        for operation in replica.operations.values where !remoteIDs.contains(operation.id) && !superseded(operation) {
            guard permitsPublication(operation), uploadAllowed?(operation, remoteIDs) != false else { continue }
            pending += 1
        }
        if pending == 0, uploaded == 0, obsolete.isEmpty, journalCount == objects.count,
           cleanupIDs == replica.purgedOperationIDs, scope != nil {
            completedSnapshot = listing.snapshot
        }
        return SyncReport(downloaded: downloaded, uploaded: uploaded, pending: pending, journalCount: journalCount)
    }
}
