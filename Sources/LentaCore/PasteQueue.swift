import Foundation

/// Transient work queue. Entries identify copy occurrences, not history records:
/// copying A, B, A must paste A, B, A even if history deduplicates A.
public struct PasteQueue: Equatable, Sendable {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let clipID: UUID
        public init(clipID: UUID) { self.id = UUID(); self.clipID = clipID }
    }
    public static let maximumCount = 1000
    public private(set) var entries: [Entry] = []
    public init() {}

    /// All-or-nothing append so the caller can report a full queue honestly.
    @discardableResult public mutating func append(_ clipIDs: [UUID], allowingRepeatedCopies: Bool = false) -> Bool {
        guard !clipIDs.isEmpty else { return true }
        let remaining = Self.maximumCount - entries.count
        if allowingRepeatedCopies {
            guard clipIDs.count <= remaining else { return false }
            entries.append(contentsOf: clipIDs.map { Entry(clipID: $0) })
            return true
        }
        var known = Set(entries.map(\.clipID))
        var incoming: [UUID] = []
        incoming.reserveCapacity(min(remaining, clipIDs.count))
        for id in clipIDs where known.insert(id).inserted {
            // A single extra distinct copy proves this entire append cannot fit.
            // Stop before allocating or traversing the rest of a large selection.
            guard incoming.count < remaining else { return false }
            incoming.append(id)
        }
        entries.append(contentsOf: incoming.map { Entry(clipID: $0) })
        return true
    }
    public mutating func discardUnavailable(_ available: (UUID) -> Bool) {
        entries.removeAll { !available($0.clipID) }
    }
    /// A late delivery callback must never consume a newly requeued occurrence.
    public mutating func finish(entryID: UUID) { entries.removeAll { $0.id == entryID } }
    public mutating func reverse() { entries.reverse() }
    public mutating func clear() { entries.removeAll() }
}
