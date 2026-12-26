import Foundation

public enum ContentFilter: String, CaseIterable, Sendable, Codable { case all, text, images, files, links, code }
public enum TimeFilter: Int, CaseIterable, Sendable, Codable { case all = 0, day = 1, week = 7, month = 30 }
public struct ClipFilter: Equatable, Sendable, Codable {
    public var type: ContentFilter = .all
    public var source = ""
    public var period: TimeFilter = .all
    public init() {}
    public var active: Bool { type != .all || !source.isEmpty || period != .all }
    public func matches(_ clip: Clip, now: Date = Date()) -> Bool {
        guard let content = clip.content?.value else { return false }
        if !source.isEmpty && (content.sourceBundleID ?? content.source) != source { return false }
        if period != .all && content.copiedAt < now.addingTimeInterval(-Double(period.rawValue) * 86400) { return false }
        switch type {
        case .all: return true
        case .text: return content.supportsPlainText
        case .images: return content.hasImages
        case .files: return content.representations["com.adobe.pdf"] != nil || (content.additionalItems?.contains { $0.representations["com.adobe.pdf"] != nil } ?? false)
        case .links: return content.kind == .link
        case .code: return content.kind == .code
        }
    }
}

private protocol ChronologicalRecord {
    var id: UUID { get }
    var lastUsed: Date { get }
}

extension Clip: ChronologicalRecord {}

/// One immutable metadata snapshot per journal revision, shared by all sidebar,
/// search and statistics reads. Data payloads use Swift copy-on-write storage.
public struct LibrarySnapshot: Sendable {
    public private(set) var visible: [Clip]
    public private(set) var devices: [String: [Clip]] = [:]
    public private(set) var collections: [String: [Clip]] = [:]
    public private(set) var favorites: [Clip] = []
    public private(set) var bytesByDevice: [String: Int] = [:]
    public private(set) var sources: [String: String] = [:]
    // A source label follows its newest card. Keep only the sort key and label.
    private struct SourceRecord: ChronologicalRecord, Sendable {
        let id: UUID
        let lastUsed: Date
        let name: String
        init(_ clip: Clip) {
            id = clip.id
            lastUsed = clip.lastUsed
            name = clip.content?.value.source ?? ""
        }
    }
    private var sourceRecords: [String: [SourceRecord]] = [:]
    public init(replica: Replica) {
        visible = replica.visible
        for clip in visible {
            guard let register = clip.content else { continue }
            let value = register.value, origin = register.stamp.device
            devices[origin, default: []].append(clip)
            if clip.isFavorite { favorites.append(clip) }
            if let name = clip.collection?.value, !name.isEmpty { collections[name, default: []].append(clip) }
            bytesByDevice[origin, default: 0] += max(value.payloadBytes, value.text.utf8.count)
            let source = value.sourceBundleID ?? value.source
            if sources[source] == nil { sources[source] = value.source }
            sourceRecords[source, default: []].append(SourceRecord(clip))
        }
    }

    /// Preserve the snapshot's chronological order for new/unranked cards,
    /// then append saved cards in their first recorded position. Ignore stale
    /// and duplicate persisted IDs without sorting the full history again.
    public static func manualOrder(_ chronological: [Clip], saved: [UUID]) -> [Clip] {
        guard !saved.isEmpty, !chronological.isEmpty else { return chronological }
        let savedIDs = Set(saved)
        var ranked: [UUID: Int] = [:]
        var result: [Clip] = []
        result.reserveCapacity(chronological.count)
        for (offset, clip) in chronological.enumerated() {
            if savedIDs.contains(clip.id) { ranked[clip.id] = offset }
            else { result.append(clip) }
        }
        for id in saved {
            if let offset = ranked.removeValue(forKey: id) { result.append(chronological[offset]) }
            if ranked.isEmpty { break }
        }
        return result
    }

    /// Apply one committed record without rebuilding the full snapshot.
    public mutating func apply(previous: Clip?, current: Clip) {
        apply(previous: previous, current: current, metadataOnly: false)
    }

    package mutating func apply(_ record: CommittedHistoryRecord) {
        apply(previous: record.previous, current: record.current, metadataOnly: record.metadataOnly)
    }

    private mutating func apply(previous: Clip?, current: Clip, metadataOnly: Bool) {
        let old = previous.flatMap { !$0.deleted && $0.content != nil ? $0 : nil }
        let next: Clip? = !current.deleted && current.content != nil ? current : nil
        Self.update(previous: old, current: next, in: &visible)
        let oldOrigin = old?.content?.stamp.device, nextOrigin = next?.content?.stamp.device
        let bytesUnchanged = metadataOnly && oldOrigin != nil && oldOrigin == nextOrigin && old?.id == next?.id
        for origin in Set([oldOrigin, nextOrigin].compactMap { $0 }) {
            Self.update(previous: oldOrigin == origin ? old : nil, current: nextOrigin == origin ? next : nil,
                        in: &devices[origin, default: []])
            if !bytesUnchanged {
                if oldOrigin == origin, let value = old?.content?.value {
                    bytesByDevice[origin, default: 0] -= max(value.payloadBytes, value.text.utf8.count)
                }
                if nextOrigin == origin, let value = next?.content?.value {
                    bytesByDevice[origin, default: 0] += max(value.payloadBytes, value.text.utf8.count)
                }
            }
            if devices[origin]?.isEmpty == true { devices.removeValue(forKey: origin); bytesByDevice.removeValue(forKey: origin) }
        }
        Self.update(previous: old?.isFavorite == true ? old : nil, current: next?.isFavorite == true ? next : nil, in: &favorites)
        let oldCollection = old?.collection?.value, nextCollection = next?.collection?.value
        for name in Set([oldCollection, nextCollection].compactMap { $0 }.filter { !$0.isEmpty }) {
            Self.update(previous: oldCollection == name ? old : nil, current: nextCollection == name ? next : nil,
                        in: &collections[name, default: []])
            if collections[name]?.isEmpty == true { collections.removeValue(forKey: name) }
        }
        if bytesUnchanged && old?.lastUsed == next?.lastUsed { return }
        let oldSource = old?.content.map { $0.value.sourceBundleID ?? $0.value.source }
        let nextSource = next?.content.map { $0.value.sourceBundleID ?? $0.value.source }
        for source in Set([oldSource, nextSource].compactMap { $0 }) {
            Self.update(previous: oldSource == source ? old.map(SourceRecord.init) : nil,
                        current: nextSource == source ? next.map(SourceRecord.init) : nil,
                        in: &sourceRecords[source, default: []])
            if sourceRecords[source]?.isEmpty == true { sourceRecords.removeValue(forKey: source) }
            sources[source] = sourceRecords[source]?.first?.name
        }
    }

    private static func update<T: ChronologicalRecord>(previous: T?, current: T?, in records: inout [T]) {
        guard previous != nil || current != nil else { return }
        if let previous {
            let index = insertionIndex(previous, in: records)
            if index < records.count, records[index].id == previous.id {
                if let current, previous.lastUsed == current.lastUsed {
                    records[index] = current; return
                }
                records.remove(at: index)
            }
        }
        if let current { records.insert(current, at: insertionIndex(current, in: records)) }
    }
    package static func position(_ clip: Clip, in records: [Clip]) -> Int {
        insertionIndex(clip, in: records)
    }
    private static func insertionIndex<T: ChronologicalRecord>(_ clip: T, in records: [T]) -> Int {
        let date = clip.lastUsed, id = clip.id
        var low = 0, high = records.count
        while low < high {
            let mid = low + (high - low) / 2, candidate = records[mid]
            if candidate.lastUsed > date || (candidate.lastUsed == date && candidate.id < id) { low = mid + 1 }
            else { high = mid }
        }
        return low
    }
}
