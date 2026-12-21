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
        let body = Self.prefix(content.text, bytes: 8192)
        let name = Self.prefix(clip.title?.value ?? "", bytes: 256)
        var parts = [body]
        if content.kind == .link, let data = content.representations["public.url"],
           data.count <= 2048, let link = String(data: data, encoding: .utf8), link != body,
           let url = URLComponents(string: link), let scheme = url.scheme?.lowercased(),
           ["https", "http"].contains(scheme),
           url.host?.isEmpty == false, url.user == nil, url.password == nil {
            parts.append(link)
        }
        if let recognized, recognized.fingerprint == content.fingerprint {
            parts.append(Self.prefix(recognized.text, bytes: 4096))
        }
        text = parts.filter { !$0.isEmpty }.joined(separator: "\n")
        let first = Self.prefix(name.isEmpty ? text : name, bytes: 256).prefix { !$0.isNewline }
        title = first.isEmpty ? L10n.tr("Лента") : String(first)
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

    private static func prefix(_ value: String, bytes: Int) -> String {
        // Bound by bytes before scanning grapheme clusters, even for combining marks.
        var data = Data(value.utf8.prefix(bytes))
        while let last = data.last, last >= 0x80, String(data: data, encoding: .utf8) == nil {
            data.removeLast()
        }
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\0", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
    }

    let supported: Bool
    @Published private(set) var enabled: Bool
    @Published private(set) var scope: SpotlightScope
    @Published private(set) var status: String?
    @Published private(set) var canRetry = false
    var snapshot: (() -> Snapshot?)?
    var checkpointStore: (() -> LocalSecretStore?)?
    var hasPendingWork: Bool { enabled || worker != nil }

    private let defaults: UserDefaults
    private let backend: any SpotlightBackend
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
        self.init(defaults: defaults, backend: SystemSpotlightBackend(delegate: delegate),
                  supported: supported && Bundle.main.bundleIdentifier == "org.lenta.clipboard")
        delegate.owner = self
    }

    init(defaults: UserDefaults, backend: any SpotlightBackend, supported: Bool = true) {
        self.defaults = defaults
        self.backend = backend
        self.supported = supported
        enabled = supported && defaults.bool(forKey: Key.enabled)
        scope = SpotlightScope(rawValue: defaults.string(forKey: Key.scope) ?? "") ?? .local
    }

    func allows(_ clip: Clip, deviceID: String) -> Bool {
        enabled && scope.includes(clip, deviceID: deviceID)
    }

    func start() {
        guard supported, !started else { return }
        started = true
        guard enabled || defaults.bool(forKey: Key.dirty) else { return }
        reset(restoring: enabled && defaults.string(forKey: Key.token) != nil)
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
        guard started, enabled else { return }
        if canRetry { reset(); return }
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
        } else if defaults.string(forKey: Key.token) != nil {
            invalidateCheckpoint()
        }
        while needsClear || needsScan || !pending.isEmpty {
            do {
                if needsClear {
                    needsClear = false
                    try await backend.clear()
                    indexed.removeAll()
                    defaults.removeObject(forKey: Key.dirty)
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
        needsClear = !indexed.isEmpty || defaults.bool(forKey: Key.dirty)
    }

    private struct Batch: Sendable {
        var changed: [(record: SpotlightRecord, digest: Data)] = []
        var removed: [UUID] = []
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
                      let record = SpotlightRecord(clip, recognized: view.recognized[id]) else {
                    if indexed[id] != nil || requested.contains(id) { batch.removed.append(id) }
                    continue
                }
                let digest = record.digest
                if indexed[id] != digest || requested.contains(id) { batch.changed.append((record, digest)) }
            }
            return batch
        }.value
    }

    private func nextBatch() async throws {
        let batch = await prepareBatch()
        guard !needsClear, !needsScan else { return }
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
        if !defaults.bool(forKey: Key.dirty) { defaults.set(true, forKey: Key.dirty) }
        try await backend.index(changed.map { $0.record })
        for (record, digest) in changed { indexed[record.id] = digest }
    }

    // A one-use encrypted checkpoint avoids rebuilding unchanged cards at
    // every launch. Consume it before the first write. A crash, failed read,
    // interrupted shutdown or missing store forces a fresh domain deletion.
    private struct Checkpoint: Codable, Sendable {
        let token: String
        let scope: SpotlightScope
        let digests: [UUID: Data]
    }

    private func invalidateCheckpoint() {
        defaults.removeObject(forKey: Key.token)
        try? checkpointStore?()?.remove(Key.checkpoint)
    }

    private func consumeCheckpoint() async -> [UUID: Data]? {
        guard let token = defaults.string(forKey: Key.token), let store = checkpointStore?(),
              let read = try? store.reader(for: Key.checkpoint) else { invalidateCheckpoint(); return nil }
        defaults.removeObject(forKey: Key.token)
        let saved = await Task.detached(priority: .utility) {
            guard let data = try? read() else { return nil as Checkpoint? }
            return try? JSONDecoder().decode(Checkpoint.self, from: data)
        }.value
        do { try store.remove(Key.checkpoint) } catch { return nil }
        guard let saved, saved.token == token, saved.scope == scope else { return nil }
        return saved.digests
    }

    private func saveCheckpoint() async {
        guard worker == nil, enabled, !canRetry, let store = checkpointStore?(), !indexed.isEmpty else { return }
        let state = Checkpoint(token: UUID().uuidString, scope: scope, digests: indexed)
        let current = revision
        guard let data = await Task.detached(priority: .utility, operation: {
            try? JSONEncoder().encode(state)
        }).value, current == revision,
              let file = try? await store.stage(data, account: Key.checkpoint),
              current == revision, store === checkpointStore?() else { return }
        do {
            try file.publish()
            defaults.set(state.token, forKey: Key.token)
        } catch { invalidateCheckpoint() }
    }

    func finish() async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while worker != nil, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard worker == nil, enabled, !canRetry, !saving, checkpointStore != nil else { return }
        saving = true
        Task { await saveCheckpoint(); saving = false }
        while saving, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
