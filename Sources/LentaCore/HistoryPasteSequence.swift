import Foundation

/// A bounded, transient sequence of recent copies or an explicit selection.
/// The prepared order stays fixed while pasting touches MRU.
public struct HistoryPasteSequence: Equatable, Sendable {
    private var recentCopies: [UUID] = []
    // Once full, overwrite the oldest occurrence and advance the ring head.
    private var oldestCopyIndex = 0
    private var recentCopiesNewestFirst: some Sequence<UUID> {
        recentCopies.indices.reversed().lazy.map {
            recentCopies[(oldestCopyIndex + $0) % recentCopies.count]
        }
    }
    // At most maximumCount IDs are retained. Advancing a slice does not
    // shift the remaining entries or copy its backing storage.
    private var pending: ArraySlice<PasteQueue.Entry> = []
    /// Remains set even when exhausted, so a hotkey cannot fall through to history.
    public private(set) var selectionID: UUID?
    public private(set) var started = false
    public private(set) var total = 0
    public var remaining: Int { pending.count }
    public var next: PasteQueue.Entry? { pending.first }
    public init() {}

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.selectionID == rhs.selectionID && lhs.started == rhs.started && lhs.total == rhs.total && lhs.pending == rhs.pending
            && lhs.recentCopies.count == rhs.recentCopies.count
            && lhs.recentCopiesNewestFirst.elementsEqual(rhs.recentCopiesNewestFirst)
    }

    /// Replacing the whole selection invalidates pending requests, even if the
    /// user picked the same cards again. Leave recent copy occurrences intact.
    public mutating func startSelection(_ orderedIDs: [UUID]) -> Bool {
        guard (2...PasteQueue.maximumCount).contains(orderedIDs.count) else { return false }
        selectionID = UUID()
        pending = orderedIDs.map { PasteQueue.Entry(clipID: $0) }[...]
        total = pending.count
        started = true
        return true
    }

    public mutating func observedCopy(_ id: UUID) {
        if recentCopies.count < PasteQueue.maximumCount {
            recentCopies.append(id)
        } else {
            recentCopies[oldestCopyIndex] = id
            oldestCopyIndex = (oldestCopyIndex + 1) % PasteQueue.maximumCount
        }
        restart()
    }
    public mutating func prepare(historyNewestFirst: [UUID], available: (UUID) -> Bool) {
        guard !started else { pending.removeAll { !available($0.clipID) }; return }
        var ids = recentCopiesNewestFirst.filter(available)
        var seen = Set(ids)
        for id in historyNewestFirst {
            if ids.count >= PasteQueue.maximumCount { break }
            if available(id) && seen.insert(id).inserted { ids.append(id) }
        }
        guard !ids.isEmpty else { return }
        pending = ids.map { PasteQueue.Entry(clipID: $0) }[...]
        total = ids.count; started = true
    }
    /// Commits prune the full sequence when a record becomes unavailable.
    /// Always recheck the recipient of this delivery even between commits.
    public mutating func prepareForDelivery(historyNewestFirst: [UUID], available: (UUID) -> Bool) {
        guard started else {
            prepare(historyNewestFirst: historyNewestFirst, available: available)
            return
        }
        while let entry = pending.first, !available(entry.clipID) { pending.removeFirst() }
    }
    public mutating func finish(entryID: UUID) {
        guard pending.first?.id == entryID else { return }
        pending.removeFirst()
    }
    public mutating func restart() { pending = []; selectionID = nil; started = false; total = 0 }
}
