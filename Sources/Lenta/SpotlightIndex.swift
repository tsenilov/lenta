import Combine
import CoreSpotlight
import CryptoKit
import Foundation
import LentaCore
import UniformTypeIdentifiers

enum SpotlightScope: String, CaseIterable, Codable, Sendable {
    case local, favorites, allDevices

    fileprivate func includes(_ clip: Clip, deviceID: String) -> Bool {
        guard !clip.deleted, let content = clip.content else { return false }
        switch self {
        case .local: return content.stamp.device == deviceID
        case .favorites: return clip.isFavorite
        case .allDevices: return true
        }
    }
}

/// The only clipboard fields passed to the system. Links are searchable text:
/// opening a result must always go through Lenta's live card and scope checks.
struct SpotlightRecord: Equatable, Sendable {
    let id: UUID
    let title: String
    let text: String

    init?(_ clip: Clip, recognized: LocalTextIndex.Entry?) {
        guard !clip.deleted, let content = clip.content?.value else { return nil }
        id = clip.id
        func field(_ value: String, bytes: Int) -> String {
            Self.prefix(Self.redacted(value), bytes: bytes)
        }
        let body = field(Self.bodyText(content), bytes: 8192)
        let name = field(clip.title?.value ?? "", bytes: 256)
        var parts = [body]
        if content.kind == .link, let data = content.representations["public.url"],
           data.count <= 2048, let raw = String(data: data, encoding: .utf8),
           let link = Self.webLink(raw.trimmingCharacters(in: .whitespacesAndNewlines)), !link.isEmpty, link.utf8.count <= 2048, link != body {
            parts.append(link)
        }
        if let recognized, recognized.fingerprint == content.fingerprint {
            parts.append(field(recognized.text, bytes: 4096))
        }
        text = parts.filter { !$0.isEmpty }.joined(separator: "\n")
        let first = Self.prefix(name.isEmpty ? text : name, bytes: 256).prefix { !$0.isNewline }
        title = first.isEmpty ? Self.fallbackTitle : String(first)
    }

    // Capture uses the first file name as a display label when there is
    // no copied text. Keep it out of both the projection and its input
    // digest so existing checkpoints refresh just the affected cards.
    private static func bodyText(_ content: ClipContent) -> String {
        if content.kind == .image || content.kind == .files,
           let name = content.fileName, name == content.text { return "" }
        return content.text
    }

    private static let scanLimit = 16 * 1024
    private static let fallbackTitle = L10n.tr("Лента")

    // Hash only the bytes the projection can inspect. The extra byte distinguishes
    // a truncated URL token from one ending exactly at the redaction boundary.
    // Length prefixes keep fields unambiguous even with embedded NULs.
    static func inputDigest(content: ClipContent, name: String?, recognized: LocalTextIndex.Entry?) -> Data {
        var data = Data()
        func append(_ value: String) {
            let count = min(value.utf8.count, scanLimit + 1)
            withUnsafeBytes(of: UInt16(count).bigEndian) { data.append(contentsOf: $0) }
            data.append(contentsOf: value.utf8.prefix(count))
        }
        append(bodyText(content))
        append(name ?? "")
        append(recognized?.fingerprint == content.fingerprint ? recognized?.text ?? "" : "")
        append(fallbackTitle)
        if content.kind == .link, let url = content.representations["public.url"], url.count <= 2048 {
            data.append(url)
        }
        return Data(SHA256.hash(data: data))
    }

    var attributes: CSSearchableItemAttributeSet {
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = title
        attributes.displayName = title
        attributes.contentDescription = text
        attributes.textContent = text
        return attributes
    }

    var digest: Data {
        // Titles never contain NUL, so the separator is unambiguous.
        Data(SHA256.hash(data: Data((title + "\0" + text).utf8)))
    }

    // Keep punctuation that can legally occur in credentials (including
    // apostrophes, commas and parentheses) inside the candidate until parsed.
    private static let links = try! NSRegularExpression(pattern: #"(?i)https?://[^\s<>"`«»“”]*"#)

    // A missing ASCII byte rules out the corresponding token. Fall back to
    // the original Unicode checks for strings without contiguous UTF-8.
    private static func mayContain(_ byte: UInt8, in value: String) -> Bool {
        value.utf8.withContiguousStorageIfAvailable { $0.contains(byte) } ?? true
    }

    private static func redacted(_ value: String) -> String {
        // Inspect beyond the output budget. If the end of the token is
        // unknown, even an apparent host could still be a username.
        let limit = scanLimit
        let truncated = value.utf8.count > limit
        let bounded = truncated ? utf8Prefix(value, bytes: limit) : value
        guard mayContain(UInt8(ascii: "/"), in: bounded),
              mayContain(UInt8(ascii: ":"), in: bounded), bounded.contains("://") else { return bounded }
        let sample = bounded as NSString
        var output = ""
        var offset = 0
        for match in links.matches(in: bounded, range: NSRange(location: 0, length: sample.length)) {
            output += sample.substring(with: NSRange(location: offset, length: match.range.location - offset))
            offset = NSMaxRange(match.range)
            if truncated && offset == sample.length { break }
            let token = sample.substring(with: match.range)
            let punctuation = token.contains("[") ? ".,;:!)}'" : ".,;:!)]}'"
            let suffix = token.reversed().prefix { punctuation.contains($0) }
            let address = String(token.dropLast(suffix.count))
            output += webLink(address) ?? ""
            output += String(suffix.reversed())
        }
        output += sample.substring(from: offset)
        return output
    }

    private static func webLink(_ address: String) -> String? {
        guard address.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              var url = URLComponents(string: address),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host?.isEmpty == false else { return nil }
        // A second URL inside the path can have credentials of its own.
        guard !url.percentEncodedPath.contains("://") else { return nil }
        guard url.percentEncodedUser != nil || url.percentEncodedPassword != nil ||
              url.percentEncodedQuery != nil || url.percentEncodedFragment != nil else { return address }
        url.query = nil
        url.fragment = nil
        url.password = nil
        url.user = nil
        return url.string ?? ""
    }

    private static func utf8Prefix(_ value: String, bytes: Int) -> String {
        // Bound by bytes before scanning grapheme clusters, even for combining marks.
        var data = Data(value.utf8.prefix(bytes))
        while let last = data.last, last >= 0x80, String(data: data, encoding: .utf8) == nil {
            data.removeLast()
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func prefix(_ value: String, bytes: Int) -> String {
        let bounded = utf8Prefix(value, bytes: bytes)
        let clean = mayContain(0, in: bounded) ? bounded.replacingOccurrences(of: "\0", with: " ") : bounded
        return clean.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

protocol SpotlightBackend: Sendable {
    func open() async throws
    func clear() async throws
    func delete(_ ids: [UUID]) async throws
    func index(_ records: [SpotlightRecord]) async throws
}

private final class SpotlightDelegate: NSObject, CSSearchableIndexDelegate {
    @MainActor weak var owner: SpotlightIndex?

    func searchableIndex(_ searchableIndex: CSSearchableIndex,
                         reindexAllSearchableItemsWithAcknowledgementHandler acknowledgementHandler: @escaping () -> Void) {
        Task { @MainActor in
            guard let owner else { acknowledgementHandler(); return }
            owner.reindex(acknowledge: acknowledgementHandler)
        }
    }

    func searchableIndex(_ searchableIndex: CSSearchableIndex, reindexSearchableItemsWithIdentifiers identifiers: [String],
                         acknowledgementHandler: @escaping () -> Void) {
        let ids = Set(identifiers.compactMap(SpotlightIndex.clipID(from:)))
        Task { @MainActor in
            guard let owner else { acknowledgementHandler(); return }
            owner.reindex(ids: ids, acknowledge: acknowledgementHandler)
        }
    }
}

private actor SystemSpotlightBackend: SpotlightBackend {
    private static let domain = "org.lenta.clipboard.cards"
    private let delegate: SpotlightDelegate
    private lazy var store: CSSearchableIndex = {
        let index = CSSearchableIndex(name: Self.domain, protectionClass: .complete)
        index.indexDelegate = delegate
        return index
    }()

    init(delegate: SpotlightDelegate) { self.delegate = delegate }

    func open() async throws {
        guard CSSearchableIndex.isIndexingAvailable() else { throw CocoaError(.featureUnsupported) }
        _ = store
    }

    func clear() async throws {
        try await open()
        try await store.deleteSearchableItems(withDomainIdentifiers: [Self.domain])
    }

    func delete(_ ids: [UUID]) async throws {
        try await store.deleteSearchableItems(withIdentifiers: ids.map(SpotlightIndex.identifier(for:)))
    }

    func index(_ records: [SpotlightRecord]) async throws {
        let items = records.map { record in
            let item = CSSearchableItem(uniqueIdentifier: SpotlightIndex.identifier(for: record.id),
                                        domainIdentifier: Self.domain, attributeSet: record.attributes)
            item.expirationDate = .distantFuture
            return item
        }
        try await store.indexSearchableItems(items)
    }
}

@MainActor final class SpotlightIndex: ObservableObject {
    struct Snapshot: Sendable {
        let clips: [UUID: Clip]
        let deviceID: String
        let recognized: [UUID: LocalTextIndex.Entry]
    }

    nonisolated private static let prefix = "org.lenta.clipboard.card:"
    nonisolated static func identifier(for id: UUID) -> String {
        prefix + id.uuidString
    }

    nonisolated static func clipID(from identifier: String) -> UUID? {
        guard identifier.utf8.count == prefix.utf8.count + 36,
              let id = UUID(uuidString: String(identifier.suffix(36))),
              Self.identifier(for: id) == identifier else { return nil }
        return id
    }

    private enum Key {
        static let enabled = "search.spotlight.enabled"
        static let scope = "search.spotlight.scope"
        static let checkpoint = "spotlight-checkpoint"
        static let token = "search.spotlight.checkpointToken"
        static let dirty = "search.spotlight.needsCleanup"
        static let marker = "spotlight-dirty"
    }

    let supported: Bool
    @Published private(set) var enabled: Bool
    @Published private(set) var scope: SpotlightScope
    @Published private(set) var status: String?
    @Published private(set) var canRetry = false
    var snapshot: (() -> Snapshot?)?
    var checkpointStore: (() -> LocalSecretStore?)?
    var hasPendingWork: Bool { worker != nil || saving || pendingCheckpointStore != nil }
    private var pendingCheckpointStore: LocalSecretStore? {
        guard enabled, !canRetry, !indexed.isEmpty, checkpointToken == nil else { return nil }
        return checkpointStore?()
    }

    private let defaults: UserDefaults
    private let backend: any SpotlightBackend
    private var cleanupRequired = false
    private weak var inspectedStore: LocalSecretStore?
    private var hasMarker = false
    private var checkpointToken: String?
    private var started = false
    private var worker: Task<Void, Never>?
    private var needsClear = false
    private var needsScan = false
    private var pending = Set<UUID>()
    private var forced = Set<UUID>()
    private var indexed: [UUID: Data] = [:]
    private var acknowledgements: [() -> Void] = []
    private var restoring = false
    private var saving = false
    private var revision = 0
    static let batchSize = 64

    convenience init(defaults: UserDefaults = .standard, supported: Bool = true) {
        let delegate = SpotlightDelegate()
        let bundleID = Bundle.main.bundleIdentifier
        self.init(defaults: defaults, backend: SystemSpotlightBackend(delegate: delegate),
                  supported: supported && bundleID == "org.lenta.clipboard", persistentDomain: bundleID)
        delegate.owner = self
    }

    init(defaults: UserDefaults, backend: any SpotlightBackend, supported: Bool = true,
         persistentDomain: String? = nil) {
        self.defaults = defaults
        self.backend = backend
        self.supported = supported
        guard supported else {
            enabled = false
            scope = .local
            return
        }
        // Only this app's saved settings can grant access. Launch arguments,
        // global preferences and registration defaults must never opt a Mac in.
        let saved = persistentDomain.map { defaults.persistentDomain(forName: $0) ?? [:] }
        func setting(_ key: String) -> Any? {
            if let saved { return saved[key] }
            return defaults.object(forKey: key)
        }
        let consent = setting(Key.enabled) as? Bool == true
        let savedScope = (setting(Key.scope) as? String).flatMap(SpotlightScope.init(rawValue:))
        enabled = consent && savedScope != nil
        scope = savedScope ?? .local
        checkpointToken = setting(Key.token) as? String
        cleanupRequired = setting(Key.dirty) as? Bool == true
        // A missing scope must never turn a favorites-only grant into local history.
        // Preserve the cleanup request across quit even if its marker was lost.
        if consent || checkpointToken != nil { requireCleanup() }
        if consent && savedScope == nil { defaults.set(false, forKey: Key.enabled) }
    }

    private func requireCleanup() {
        guard !cleanupRequired else { return }
        defaults.set(true, forKey: Key.dirty)
        cleanupRequired = true
    }

    // UserDefaults may be reset independently of both the encrypted history
    // and the system index. Probe once per store, including after recovery.
    @discardableResult private func inspectMarker() -> Bool {
        let store = checkpointStore?()
        guard store !== inspectedStore else { return false }
        inspectedStore = store
        hasMarker = false
        guard let store else { return false }
        do {
            guard let marker = try store.get(Key.marker) else { return false }
            hasMarker = marker == Data([1])
        } catch {
            // An unreadable marker cannot prove that the domain is empty.
        }
        requireCleanup()
        return true
    }

    private func prepareForWrite() throws {
        requireCleanup()
        guard let store = checkpointStore?(), !hasMarker || store !== inspectedStore else { return }
        try store.set(Data([1]), account: Key.marker)
        inspectedStore = store
        hasMarker = true
    }

    func allows(_ clip: Clip, deviceID: String) -> Bool {
        enabled && scope.includes(clip, deviceID: deviceID)
    }

    func start() {
        guard supported, !started else { return }
        started = true
        inspectMarker()
        guard enabled || cleanupRequired else { return }
        reset(restoring: enabled && hasMarker && checkpointToken != nil)
    }

    func reindex(ids: Set<UUID>? = nil, acknowledge: @escaping () -> Void) {
        guard started, enabled, ids?.isEmpty != true else { acknowledge(); return }
        acknowledgements.append(acknowledge)
        guard let ids, !canRetry else { reset(); return }
        forced.formUnion(ids)
        pending.formUnion(ids)
        schedule()
    }

    func setEnabled(_ value: Bool) {
        guard supported, value != enabled else { return }
        if value { defaults.set(scope.rawValue, forKey: Key.scope) }
        defaults.set(value, forKey: Key.enabled)
        enabled = value
        reset()
    }

    func setScope(_ value: SpotlightScope) {
        guard supported, value != scope else { return }
        defaults.set(value.rawValue, forKey: Key.scope)
        scope = value
        if enabled { reset() }
    }

    func retry() {
        if canRetry { reset() }
    }

    private func reset(restoring: Bool = false) {
        guard started else { return }
        self.restoring = restoring
        needsClear = true
        needsScan = enabled
        pending.removeAll()
        forced.removeAll()
        canRetry = false
        status = enabled ? L10n.tr("Индексирование в Spotlight…") : L10n.tr("Удаление карточек из Spotlight…")
        schedule()
    }

    func reconcile(id: UUID? = nil) {
        // After failure the manual or maintenance retry starts from a clean
        // domain and a fresh snapshot, including every intervening commit.
        guard started, !canRetry else { return }
        if id == nil, inspectMarker() { reset(); return }
        guard enabled else { return }
        if let id { pending.insert(id) }
        else { needsScan = true }
        schedule()
    }

    private func schedule() {
        revision += 1
        guard worker == nil else { return }
        worker = Task(priority: .utility) { [weak self] in await self?.drain() }
    }

    /// Keep a single ordered stream, including during rapid off/on transitions.
    /// Await an outstanding system call before clearing, never cancel and race it.
    private func drain() async {
        defer {
            worker = nil
            let completed = acknowledgements
            acknowledgements.removeAll()
            for acknowledge in completed { acknowledge() }
        }
        if restoring {
            restoring = false
            needsClear = false
            let restored = await consumeCheckpoint()
            if !needsClear, let restored {
                do {
                    try await backend.open()
                    indexed = restored
                } catch { needsClear = true }
            } else { needsClear = true }
        } else if checkpointToken != nil || (needsClear && cleanupRequired) {
            invalidateCheckpoint()
        }
        while needsClear || needsScan || !pending.isEmpty {
            do {
                if needsClear {
                    needsClear = false
                    try await backend.clear()
                    indexed.removeAll()
                    if cleanupRequired {
                        try checkpointStore?()?.remove(Key.marker)
                        hasMarker = false
                        defaults.removeObject(forKey: Key.dirty)
                        cleanupRequired = false
                    }
                } else if needsScan {
                    needsScan = false
                    guard let view = snapshot?() else { unavailable(); continue }
                    pending = forced
                    var ids = await Task.detached(priority: .utility) { [indexed, scope] in
                        var ids = Set(indexed.keys)
                        for (id, clip) in view.clips where scope.includes(clip, deviceID: view.deviceID) {
                            ids.insert(id)
                        }
                        return ids
                    }.value
                    if !needsClear {
                        ids.formUnion(pending)
                        pending = ids
                    }
                } else {
                    try await nextBatch()
                }
            } catch {
                if needsClear { continue }
                canRetry = true
                status = enabled ? L10n.tr("Не удалось обновить индекс Spotlight.")
                                 : L10n.tr("Не удалось удалить карточки из Spotlight.")
                return
            }
        }
        if status != nil { status = nil }
    }

    private func unavailable() {
        pending.removeAll()
        forced.removeAll()
        needsClear = !indexed.isEmpty || cleanupRequired
    }

    private struct Batch: Sendable {
        var changed: [(record: SpotlightRecord, digest: Data)] = []
        var removed: [UUID] = []
        var refreshed: [(UUID, Data)] = []
    }

    // Drop the copy-on-write history snapshot before awaiting the system.
    private func prepareBatch() async -> Batch {
        guard let view = snapshot?() else { unavailable(); return Batch() }
        let ids = Array(pending.prefix(Self.batchSize))
        pending.subtract(ids)
        let requested = forced.intersection(ids)
        return await Task.detached(priority: .utility) { [scope, indexed] in
            var batch = Batch()
            for id in ids {
                guard let clip = view.clips[id], scope.includes(clip, deviceID: view.deviceID),
                      let content = clip.content?.value else {
                    if indexed[id] != nil || requested.contains(id) { batch.removed.append(id) }
                    continue
                }
                let recognized = view.recognized[id]
                let input = SpotlightRecord.inputDigest(content: content, name: clip.title?.value, recognized: recognized)
                let previous = indexed[id]
                // Older v3 checkpoints contain just the projection digest. Upgrade
                // them in place without rewriting identical system records.
                if !requested.contains(id), let previous, previous.count == input.count * 2,
                   previous.suffix(input.count) == input { continue }
                guard let record = SpotlightRecord(clip, recognized: recognized) else { continue }
                let digest = record.digest
                if !requested.contains(id), previous?.prefix(digest.count) == digest {
                    batch.refreshed.append((id, digest + input))
                } else {
                    batch.changed.append((record, digest + input))
                }
            }
            return batch
        }.value
    }

    private func nextBatch() async throws {
        let batch = await prepareBatch()
        guard !needsClear, !needsScan else { return }
        for (id, value) in batch.refreshed where !pending.contains(id) { indexed[id] = value }
        let removed = batch.removed
        if !removed.isEmpty {
            forced.subtract(removed)
            try await backend.delete(removed)
            for id in removed { indexed.removeValue(forKey: id) }
        }
        guard !needsClear, !needsScan else { return }
        let changed = batch.changed.filter { !pending.contains($0.record.id) }
        guard !changed.isEmpty else { return }
        // Keep system repair requests queued across superseded scans and edits.
        forced.subtract(changed.map { $0.record.id })
        // Keep this marker until a successful domain deletion, even across quit,
        // a failed disable or a crash between submitting and receiving a reply.
        try prepareForWrite()
        try await backend.index(changed.map { $0.record })
        for (record, digest) in changed { indexed[record.id] = digest }
    }

    // A one-use encrypted checkpoint avoids rebuilding unchanged cards at
    // every launch. Consume it before the first write. A crash, failed read,
    // interrupted shutdown or missing store forces a fresh domain deletion.
    private struct Checkpoint: Codable, Sendable {
        // Older projections may have published URL parameters. Missing or
        // different versions require clearing the domain before any new writes.
        static let currentVersion = 3
        let projectionVersion: Int
        let token: String
        let scope: SpotlightScope
        let digests: [UUID: Data]
    }

    private func invalidateCheckpoint() {
        checkpointToken = nil
        defaults.removeObject(forKey: Key.token)
        try? checkpointStore?()?.remove(Key.checkpoint)
    }

    private func consumeCheckpoint() async -> [UUID: Data]? {
        guard let token = checkpointToken, let store = checkpointStore?(),
              let read = try? store.reader(for: Key.checkpoint) else { invalidateCheckpoint(); return nil }
        checkpointToken = nil
        defaults.removeObject(forKey: Key.token)
        let saved = await Task.detached(priority: .utility) {
            guard let data = try? read() else { return nil as Checkpoint? }
            return try? JSONDecoder().decode(Checkpoint.self, from: data)
        }.value
        do { try store.remove(Key.checkpoint) } catch { return nil }
        guard let saved, saved.projectionVersion == Checkpoint.currentVersion,
              saved.token == token, saved.scope == scope else { return nil }
        return saved.digests
    }

    // Keep the original 32-byte projection digest on very large libraries.
    // 450k pairs of extended digests are already ~59 MB as JSON (64 MB store).
    // Only the optional fast path is dropped. Never omit an indexed ID.
    nonisolated static func checkpointDigests(_ values: [UUID: Data],
                                              extendedLimit: Int = 450_000) -> [UUID: Data] {
        guard values.count > extendedLimit else { return values }
        return values.mapValues { Data($0.prefix(SHA256.Digest.byteCount)) }
    }

    private func saveCheckpoint() async {
        guard worker == nil, let store = pendingCheckpointStore else { return }
        let state = Checkpoint(projectionVersion: Checkpoint.currentVersion, token: UUID().uuidString,
                               scope: scope, digests: indexed)
        let current = revision
        guard let data = await Task.detached(priority: .utility, operation: {
            let compact = Checkpoint(projectionVersion: state.projectionVersion, token: state.token,
                                     scope: state.scope, digests: Self.checkpointDigests(state.digests))
            return try? JSONEncoder().encode(compact)
        }).value, current == revision,
              let file = try? await store.stage(data, account: Key.checkpoint),
              current == revision, store === checkpointStore?() else { return }
        do {
            try file.publish()
            checkpointToken = state.token
            defaults.set(state.token, forKey: Key.token)
        } catch { invalidateCheckpoint() }
    }

    func finish() async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while worker != nil, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard worker == nil, !saving, pendingCheckpointStore != nil else { return }
        saving = true
        Task { await saveCheckpoint(); saving = false }
        while saving, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
