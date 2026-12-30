import AppKit
import Combine
import SwiftUI
import ImageIO
import LentaCore

/// Opt-in local OCR. A stalled Vision request can use an isolated copy of
/// Lenta for a bounded grayscale thumbnail. Only encrypted text is stored.
@MainActor final class LocalTextIndex: ObservableObject {

    private struct SaveBatch {
        let first: ContinuousClock.Instant
        var last: ContinuousClock.Instant

        var deadline: ContinuousClock.Instant {
            min(first.advanced(by: .seconds(3)), last.advanced(by: .seconds(2)))
        }
    }

    struct Entry: Codable, Sendable {
        let fingerprint: String
        let text: String
        let formatVersion: Int?
        var retryAfter: Date? = nil
    }
    nonisolated private static let confirmedEntryVersion = 2

    struct Snapshot: Sendable {
        fileprivate let storeID: ObjectIdentifier
        fileprivate let generation: UUID
        fileprivate var saved = true
        fileprivate var entries: [UUID: Entry] = [:]
        fileprivate var textBytes = 0
        fileprivate var discardedAmbiguousBlank = false
    }
    @Published var enabled: Bool { didSet {
        guard enabled != oldValue else { return }
        generation = UUID(); task?.cancel(); task = nil
        UserDefaults.standard.set(enabled, forKey: "search.ocr.enabled")
        if !enabled { pending = []; pendingCursor = 0; liveFingerprints = [:]; unindexedImageIDs = []; status = L10n.tr("Выключено") }
        changed?(.reset)
    } }
    @Published private(set) var status = L10n.tr("Выключено")
    enum Change { case reset, coverage, indexed(UUID) }
    var changed: ((Change) -> Void)?
    let indexed = PassthroughSubject<UUID, Never>()
    private(set) var entries: [UUID: Entry] = [:]
    // A failed request leaves its image unsearchable until a later retry succeeds.
    // The worker generation can stay the same as individual images finish.
    private(set) var coverageRevision = 0
    private(set) var unindexedImageIDs: Set<UUID> = [] {
        didSet { coverageRevision += 1 }
    }
    private let maxEntries: Int
    private let maxTextBytes: Int
    // A result may exceed the remaining space even below the byte ceiling.
    // Keep only its identity until space is freed or the image changes.
    private var oversized = Set<UUID>()
    private var atCapacity: Bool { entries.count >= maxEntries || textBytes >= maxTextBytes }
    // Keep an immediate retry for transient failures. Repeated failures must
    // not rescan the library every minute or block a new image behind them.
    private struct Failure {
        let attempts: Int
        let retryAt: ContinuousClock.Instant

        init(previous: Failure?, now: ContinuousClock.Instant) {
            attempts = min((previous?.attempts ?? 0) + 1, 4)
            let delay = [0, 300, 900, 3600][attempts - 1]
            retryAt = now.advanced(by: .seconds(delay))
        }
    }
    private var failures: [UUID: Failure] = [:]
    var needsRetry: Bool {
        guard enabled, task == nil, !atCapacity, unindexedImageIDs.count > oversized.count,
              !isLowPower() else { return false }
        if unindexedImageIDs.count > oversized.count + failures.count { return true }
        let now = saveNow()
        return failures.values.contains { $0.retryAt <= now }
    }
    private var store: any SecretStore
    private var task: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var saveID: UUID?
    private var saveBatch: SaveBatch?
    private var removalRevision = 0
    @Published private var hasSavedSnapshot = false
    var canClear: Bool { enabled || hasSavedSnapshot || !entries.isEmpty }
    private var pending: [Clip] = []
    private var pendingCursor = 0
    private var liveFingerprints: [UUID: String] = [:]
    private(set) var generation = UUID() {
        didSet { oversized.removeAll(); failures.removeAll() }
    }
    private var textBytes = 0
    private let recognizeImages: @Sendable ([Data]) async throws -> LocalOCR.Recognition
    private let isLowPower: () -> Bool
    private let saveNow: () -> ContinuousClock.Instant
    private let sleepUntilSave: (ContinuousClock.Instant) async throws -> Void
    private let encodeSnapshot: ([UUID: Entry]) async throws -> Data
    private var powerChanges: AnyCancellable?

    init(store: any SecretStore, recognize: (@Sendable ([Data]) async throws -> String)? = nil,
         isLowPower: @escaping () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
         powerNotifications: NotificationCenter = .default,
         maxEntries: Int = 20_000, maxTextBytes: Int = 32_000_000,
         saveNow: @escaping () -> ContinuousClock.Instant = { ContinuousClock().now },
         sleepUntilSave: @escaping (ContinuousClock.Instant) async throws -> Void = { try await ContinuousClock().sleep(until: $0) },
         encodeSnapshot: @escaping ([UUID: Entry]) async throws -> Data = { snapshot in
             try await Task.detached(priority: .utility) { try JSONEncoder().encode(snapshot) }.value
         }) {
        self.maxEntries = maxEntries
        self.maxTextBytes = maxTextBytes
        self.recognizeImages = { input in
            if let recognize { return LocalOCR.Recognition(text: try await recognize(input)) }
            return try await LocalOCR.recognizeWithQuality(input)
        }
        self.isLowPower = isLowPower
        self.saveNow = saveNow
        self.sleepUntilSave = sleepUntilSave
        self.encodeSnapshot = encodeSnapshot
        self.store = store; enabled = UserDefaults.standard.bool(forKey: "search.ocr.enabled")
        useStore(store)
        powerChanges = powerNotifications.publisher(for: .NSProcessInfoPowerStateDidChange, object: ProcessInfo.processInfo)
            .sink { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.isLowPower(), self.pendingCursor < self.pending.count else { return }
                    self.startWorker()
                }
            }
    }
    // Prefetch alongside the journal. Nothing can write to this store until
    // the journal has opened successfully and the snapshot has been accepted.
    func prepareStore(_ store: LocalSecretStore) -> Task<Snapshot, Never> {
        let reader = Result { try store.reader(for: "ocr-index") }
        let snapshot = Snapshot(storeID: ObjectIdentifier(store), generation: generation)
        return Task.detached(priority: .utility) {
            Self.readSnapshot(snapshot) { try reader.get()() }
        }
    }

    nonisolated private static func readSnapshot(_ initial: Snapshot, read: () throws -> Data?) -> Snapshot {
        var snapshot = initial
        // Only a successful read returning nil proves there's nothing to delete.
        // A damaged encrypted file or malformed snapshot must remain removable.
        do {
            guard let data = try read() else { snapshot.saved = false; return snapshot }
            guard !Task.isCancelled, data.count <= 40_000_000,
                  let saved = try? JSONDecoder().decode([UUID: Entry].self, from: data),
                  saved.count <= 20000 else { return snapshot }
            let now = Date()
            for (id, entry) in saved {
                // A fast fallback may not support the original script. Retry on
                // a later launch, never on a timer or every clipboard change.
                if let date = entry.retryAfter, date <= now {
                    snapshot.discardedAmbiguousBlank = true
                    continue
                }
                // Older versions stored the same blank after failure and successful recognition.
                if entry.text.isEmpty && entry.formatVersion != Self.confirmedEntryVersion {
                    snapshot.discardedAmbiguousBlank = true
                    continue
                }
                let bytes = entry.text.utf8.count
                guard bytes <= 32768, entry.fingerprint.utf8.count <= 256 else { continue }
                snapshot.entries[id] = entry
                snapshot.textBytes += bytes
            }
        } catch { return snapshot }
        return snapshot
    }

    func useStore(_ store: any SecretStore, prepared: Snapshot? = nil) {
        let snapshot = prepared ?? Self.readSnapshot(Snapshot(storeID: ObjectIdentifier(store), generation: generation)) {
            try store.get("ocr-index")
        }
        // A store switch, clear or opt-out while the read was in flight wins.
        guard snapshot.generation == generation, snapshot.storeID == ObjectIdentifier(store) else { return }
        resetSaving()
        task?.cancel(); task = nil; pending = []; pendingCursor = 0; liveFingerprints = [:]; unindexedImageIDs = []; generation = UUID(); self.store = store
        hasSavedSnapshot = snapshot.saved
        entries = snapshot.entries
        textBytes = snapshot.textBytes
        if snapshot.discardedAmbiguousBlank { saveSoon() }
    }
    func contains(_ query: String, clip: Clip) -> Bool {
        guard enabled, let entry = entries[clip.id], entry.fingerprint == clip.content?.value.fingerprint else { return false }
        return entry.text.localizedStandardContains(query)
    }
    func clear() throws {
        try store.remove("ocr-index")
        hasSavedSnapshot = false
        resetSaving()
        generation = UUID(); task?.cancel(); task = nil; pending = []; pendingCursor = 0; liveFingerprints = [:]; entries = [:]; unindexedImageIDs = []
        textBytes = 0
        status = L10n.tr("Индекс удалён"); changed?(.reset)
    }
    func flush() throws {
        try writeSnapshot(JSONEncoder().encode(entries))
        resetSaving()
    }

    // Called after opening a journal, including a merged backup. A previous
    // worker must never write a result belonging to the old journal.
    func reconcile(with replica: Replica) {
        generation = UUID()
        task?.cancel(); task = nil
        pending = []; pendingCursor = 0
        liveFingerprints = [:]; unindexedImageIDs = []
        guard !entries.isEmpty else { return }
        _ = prune { id in
            guard let clip = replica.clips[id], !clip.deleted else { return nil }
            return clip.content?.value.fingerprint
        }
    }

    func removeRecord(_ id: UUID) {
        liveFingerprints.removeValue(forKey: id)
        unindexedImageIDs.remove(id)
        oversized.remove(id)
        failures.removeValue(forKey: id)
        guard let removed = entries.removeValue(forKey: id) else { return }
        textBytes -= removed.text.utf8.count
        invalidateSavedSnapshot()
    }

    private func prune(fingerprint: (UUID) -> String?) -> Bool {
        guard entries.contains(where: { fingerprint($0.key) != $0.value.fingerprint }) else { return false }
        entries = entries.filter { fingerprint($0.key) == $0.value.fingerprint }
        textBytes = entries.values.reduce(0) { $0 + $1.text.utf8.count }
        invalidateSavedSnapshot()
        return true
    }

    private func invalidateSavedSnapshot() {
        // Drop the stale cache before returning, even when OCR is disabled.
        // Coalesce writes of the surviving entries during bulk deletion.
        oversized.removeAll()
        removalRevision += 1
        if hasSavedSnapshot {
            do {
                try store.remove("ocr-index")
                hasSavedSnapshot = false
            } catch { status = L10n.tr("Не удалось сохранить OCR-индекс. История сохранена.") }
        }
        saveSoon()
    }

    func schedule(_ clips: [Clip]) {
        guard enabled || !entries.isEmpty else { return }
        let images = clips.filter { !$0.deleted && $0.content?.value.hasImages == true }
        let live = Dictionary(images.lazy.map { ($0.id, $0.content?.value.fingerprint ?? "") }, uniquingKeysWith: { _, last in last })
        let removedEntries = prune { live[$0] }
        guard enabled else { return }
        if atCapacity && live == liveFingerprints && !unindexedImageIDs.isEmpty { return }
        if !oversized.isEmpty {
            oversized = oversized.filter { live[$0] != nil && live[$0] == liveFingerprints[$0] }
        }
        let missing = images.filter { entries[$0.id] == nil }
        if failures.isEmpty {
            pending = missing
        } else {
            if live != liveFingerprints {
                failures = failures.filter { live[$0.key] != nil && live[$0.key] == liveFingerprints[$0.key] }
            }
            // Even when a retry becomes due, process new images first.
            pending = missing.filter { failures[$0.id] == nil }
            pending.append(contentsOf: missing.lazy.filter { self.failures[$0.id] != nil })
        }
        liveFingerprints = live
        pendingCursor = 0
        let unindexed = Set(pending.map(\.id))
        let coverageChanged = unindexed != unindexedImageIDs
        if coverageChanged { unindexedImageIDs = unindexed }
        startWorker()
        if removedEntries { changed?(.reset) }
        else if coverageChanged { changed?(.coverage) }
    }

    private func startWorker() {
        guard enabled, task == nil else { return }
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == token { self.task = nil } }
            while !Task.isCancelled && self.enabled && self.generation == token {
                guard let clip = self.peekPending(), let content = clip.content?.value else {
                    if !self.oversized.isEmpty { self.pauseForTextLimit(); return }
                    self.status = L10n.tr("В индексе: {0} изображений", arguments: [String(describing: self.entries.count)]); return
                }
                // Peek first so an empty queue cannot leave a stale pause
                // message. Keep the current image queued until power returns.
                if self.isLowPower() { self.status = L10n.tr("Пауза: режим энергосбережения"); return }
                self.pendingCursor += 1
                guard self.entries.count < self.maxEntries else {
                    self.pending = []; self.pendingCursor = 0
                    self.status = L10n.tr("Индекс заполнен (20 000 карточек). Очистите его для перестроения."); return
                }
                guard self.textBytes < self.maxTextBytes else { self.pauseForTextLimit(); return }
                self.status = L10n.tr("Распознаём изображения… {0}", arguments: [String(describing: self.entries.count)])
                let bytes = RichClipboard.imageBytes(content)
                do {
                    let recognized = try await self.recognizeImages(bytes)
                    guard !Task.isCancelled, self.enabled, self.generation == token,
                          self.liveFingerprints[clip.id] == content.fingerprint else { continue }
                    self.failures.removeValue(forKey: clip.id)
                    let value = String(recognized.text.prefix(8192))
                    if self.textBytes + value.utf8.count > self.maxTextBytes {
                        self.oversized.insert(clip.id)
                    } else {
                        self.entries[clip.id] = Entry(fingerprint: content.fingerprint, text: value,
                                                      formatVersion: Self.confirmedEntryVersion,
                                                      retryAfter: recognized.provisional ? Date().addingTimeInterval(86400) : nil)
                        self.unindexedImageIDs.remove(clip.id)
                        self.textBytes += value.utf8.count
                        self.saveSoon(); self.changed?(.indexed(clip.id))
                        self.indexed.send(clip.id)
                    }
                } catch is CancellationError { return }
                catch {
                    guard !Task.isCancelled, self.enabled, self.generation == token,
                          self.liveFingerprints[clip.id] == content.fingerprint else { continue }
                    self.failures[clip.id] = Failure(previous: self.failures[clip.id], now: self.saveNow())
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }
    private func pauseForTextLimit() {
        pending = []; pendingCursor = 0
        status = L10n.tr("Индекс заполнен (32 МБ текста). Уже распознанные карточки доступны для поиска.")
    }

    private func peekPending() -> Clip? {
        let now = failures.isEmpty ? nil : saveNow()
        while pendingCursor < pending.count {
            let clip = pending[pendingCursor]
            if let now, let failure = failures[clip.id], now < failure.retryAt {
                pendingCursor += 1
                continue
            }
            if entries[clip.id] == nil, !oversized.contains(clip.id),
               liveFingerprints[clip.id] == clip.content?.value.fingerprint { return clip }
            pendingCursor += 1
        }
        pending = []; pendingCursor = 0
        return nil
    }

    private func resetSaving() {
        saveID = nil
        saveTask?.cancel()
        saveTask = nil
        saveBatch = nil
    }

    private func writeSnapshot(_ data: Data) throws {
        guard data.count <= 40_000_000 else { throw HistoryError.oversizedRecord }
        // A store may persist the bytes before reporting a permissions error.
        if !hasSavedSnapshot { hasSavedSnapshot = true }
        try store.set(data, account: "ocr-index")
    }

    private func saveSoon() {
        let now = saveNow()
        saveBatch = SaveBatch(first: saveBatch?.first ?? now, last: now)
        guard saveTask == nil else { return }
        let id = UUID()
        saveID = id
        saveTask = Task { [weak self] in
            await self?.saveBatches(id: id)
        }
    }

    private func saveBatches(id: UUID) async {
        defer {
            if saveID == id {
                saveTask = nil
                saveID = nil
            }
        }
        while saveID == id, let batch = saveBatch {
            if saveNow() < batch.deadline {
                do { try await sleepUntilSave(batch.deadline) }
                catch { return }
                // Changes can extend the idle deadline while the timer is asleep.
                continue
            }

            saveBatch = nil
            let revision = removalRevision
            // Local stores do the expensive work off the UI actor. No await
            // separates final validation from the atomic file replacement.
            let commit: Result<@MainActor () throws -> Void, Error>
            do {
                let data = try await encodeSnapshot(entries)
                guard data.count <= 40_000_000 else { throw HistoryError.oversizedRecord }
                guard saveID == id else { return }
                if let local = store as? LocalSecretStore {
                    let staged = try await local.stage(data, account: "ocr-index")
                    commit = .success { [self] in
                        try staged.publish()
                        hasSavedSnapshot = true
                    }
                } else {
                    commit = .success { [self] in try writeSnapshot(data) }
                }
            } catch { commit = .failure(error) }

            guard saveID == id else { return }
            if removalRevision != revision {
                // Keep the original wait budget when pruning invalidates a snapshot.
                saveBatch = SaveBatch(first: batch.first, last: saveBatch?.last ?? batch.last)
                continue
            }
            do { try commit.get()() }
            catch is CancellationError {}
            catch { status = L10n.tr("Не удалось сохранить OCR-индекс. История сохранена.") }
        }
    }
}

struct OCRPreferencesView: View {
    @ObservedObject var index: LocalTextIndex
    let schedule: () -> Void
    @State private var error = ""
    var body: some View {
        SettingsCard(L10n.tr("Поиск по фотографиям"), icon: "text.viewfinder", help: L10n.tr("Распознавание на этом Mac, без загрузки в облако. По одному изображению в фоне; в режиме энергосбережения — пауза. Оригиналы не меняются. Индекс хранится локально в зашифрованном виде.")) {
            SettingsSwitch(title: L10n.tr("Находить текст внутри изображений"), isOn: $index.enabled)
                .onChange(of: index.enabled) { _, enabled in if enabled { schedule() } }
            if !index.status.isEmpty && (index.enabled || index.status != L10n.tr("Выключено")) {
                Text(index.status).font(.caption).foregroundStyle(.secondary)
            }
            if index.canClear || !error.isEmpty {
                Button(L10n.tr("Удалить распознанный индекс")) {
                    index.enabled = false
                    do {
                        try index.clear()
                        error = ""
                    } catch { self.error = error.localizedDescription }
                }.settingsRow(L10n.tr("Удалить распознанный индекс"))
            }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.orange) }
        }
    }
}
