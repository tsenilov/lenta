import Foundation

public struct Stamp: Codable, Comparable, Equatable, Sendable {
    public let counter: UInt64
    public let device: String
    public init(counter: UInt64, device: String) { self.counter = counter; self.device = device }
    public static func < (a: Self, b: Self) -> Bool {
        a.counter == b.counter ? a.device < b.device : a.counter < b.counter
    }
}

public enum ClipKind: String, Codable, CaseIterable, Sendable { case text, link, code, image, files }

public struct ClipItem: Codable, Equatable, Sendable {
    public var representations: [String: Data]
    public var text: String?
    public var rtfd: Data?
    public var fileName: String?
    public init(representations: [String: Data], text: String? = nil, rtfd: Data? = nil, fileName: String? = nil) {
        self.representations = representations; self.text = text; self.rtfd = rtfd; self.fileName = fileName
    }
    fileprivate var plainTextPart: String? {
        let value = text ?? representations["public.utf8-plain-text"].flatMap { String(data: $0, encoding: .utf8) }
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
    public var byteCount: Int { representations.values.reduce(0) { $0 + $1.count } + (rtfd?.count ?? 0) }
    public var hasImage: Bool { rtfd != nil || representations.keys.contains { ClipContent.imageTypes.contains($0) } }
}

public struct ClipContent: Codable, Equatable, Sendable {
    public var kind: ClipKind
    public var text: String
    public var sourceBundleID: String?
    public var source: String
    public var deviceName: String
    public var copiedAt: Date
    public var fingerprint: String
    public var representations: [String: Data]
    public var additionalItems: [ClipItem]?
    public var rtfd: Data?
    public var fileName: String?
    public var unresolvedImages: Int?
    public init(kind: ClipKind, text: String, source: String, deviceName: String,
                copiedAt: Date = Date(), fingerprint: String, representations: [String: Data] = [:], sourceBundleID: String? = nil,
                additionalItems: [ClipItem]? = nil, rtfd: Data? = nil, fileName: String? = nil, unresolvedImages: Int? = nil) {
        self.sourceBundleID = sourceBundleID
        self.kind = kind; self.text = text; self.source = source; self.deviceName = deviceName
        self.copiedAt = copiedAt; self.fingerprint = fingerprint; self.representations = representations
        self.additionalItems = additionalItems; self.rtfd = rtfd; self.fileName = fileName; self.unresolvedImages = unresolvedImages
    }
}

public extension ClipContent {
    static let imageTypes = ["public.png", "public.jpeg", "public.heic", "com.compuserve.gif", "org.webmproject.webp", "public.tiff"]
    private var primaryPlainText: String? {
        representations["public.utf8-plain-text"].flatMap { String(data: $0, encoding: .utf8) }
            ?? ([.text, .link, .code].contains(kind) ? text : nil)
    }
    var items: [ClipItem] {
        [ClipItem(representations: representations, text: primaryPlainText, rtfd: rtfd, fileName: fileName)] + (additionalItems ?? [])
    }
    var plainText: String { items.compactMap(\.plainTextPart).joined(separator: "\n") }
    var hasImages: Bool { rtfd != nil || representations.keys.contains { Self.imageTypes.contains($0) } || (additionalItems?.contains(where:\.hasImage) ?? false) }
    var isComposite: Bool { !(additionalItems ?? []).isEmpty || rtfd != nil || (hasImages && !plainText.isEmpty) }
    var supportsPlainText: Bool {
        func hasText(_ value: String?) -> Bool {
            guard let value else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return hasText(primaryPlainText) || (additionalItems?.contains { $0.plainTextPart != nil } ?? false)
    }
    /// Search individual text parts without joining the entire compound payload.
    /// The display summary may be only a file name when the first item is an image.
    func containsText(_ query: String) -> Bool {
        containsText(query, decode: { String(data: $0, encoding: .utf8) })
    }

    internal static func sameUTF8(_ data: Data, as text: String) -> Bool {
        text.utf8.withContiguousStorageIfAvailable({ bytes in
            guard bytes.count == data.count else { return false }
            if bytes.isEmpty { return true }
            return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                memcmp(bytes.baseAddress!, raw.baseAddress!, bytes.count) == 0
            }
        }) == true
    }

    internal func containsText(_ query: String, decode: (Data) -> String?) -> Bool {
        func matches(_ text: String?, _ representations: [String: Data]) -> Bool {
            if let text, text.localizedStandardContains(query) { return true }
            guard let data = representations["public.utf8-plain-text"] else { return false }
            // Captured plain text often duplicates the string we just searched.
            // Compare borrowed bytes before allocating another string on every miss.
            if let text, Self.sameUTF8(data, as: text) { return false }
            guard let value = decode(data), value != text else { return false }
            return value.localizedStandardContains(query)
        }
        if matches(text, representations) { return true }
        if kind == .link, let bytes = representations["public.url"], bytes.count <= OperationCodec.maximumTextBytes,
           let address = decode(bytes), address != text, address.localizedStandardContains(query) { return true }
        for item in additionalItems ?? [] {
            if matches(item.text, item.representations) { return true }
        }
        return false
    }
    var payloadBytes: Int { representations.values.reduce(0) { $0 + $1.count } + (rtfd?.count ?? 0) + (additionalItems?.reduce(0) { $0 + $1.byteCount } ?? 0) }
}

public enum Change: Codable, Equatable, Sendable {
    case insert(ClipContent), favorite(Bool), collection(String), title(String), touch(Date), delete, purge([UUID])
}

public struct HistoryOperation: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var clipID: UUID
    public var stamp: Stamp
    public var change: Change
    public init(id: UUID = UUID(), clipID: UUID, stamp: Stamp, change: Change) {
        self.id = id; self.clipID = clipID; self.stamp = stamp; self.change = change
    }
}

public struct Register<T: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public var value: T
    public var stamp: Stamp
    public mutating func assign(_ value: T, at stamp: Stamp) {
        if self.stamp < stamp { self.value = value; self.stamp = stamp }
    }
}

public struct Clip: Identifiable, Codable, Sendable {
    public let id: UUID
    public var content: Register<ClipContent>?
    public var favorite: Register<Bool>?
    public var collection: Register<String>?
    public var title: Register<String>?
    public var touched: Register<Date>?
    // Deletion is permanent for this identity. Re-copying creates a new identity.
    public var deleted = false
    public var isFavorite: Bool { favorite?.value ?? false }
    public var lastUsed: Date { touched?.value ?? content?.value.copiedAt ?? .distantPast }
    public var displayTitle: String {
        if let name = title?.value, !name.isEmpty { return name }
        guard let text = content?.value.text else { return L10n.tr("Изображение") }; return String(text.prefix { !$0.isNewline })
    }
}

public struct Replica: Codable, Sendable {
    public private(set) var device: String
    public private(set) var clock: UInt64 = 0
    public private(set) var clips: [UUID: Clip] = [:]
    public private(set) var operations: [UUID: HistoryOperation] = [:]
    public private(set) var purgedOperationIDs: Set<UUID> = []
    // Derived from the journal. Keeping this out of CodingKeys preserves the snapshot format.
    private var operationIDsByClip: [UUID: Set<UUID>] = [:]

    func operationIDs(for clipID: UUID) -> Set<UUID> {
        operationIDsByClip[clipID] ?? []
    }

    public init(device: String) { self.device = device }

    private enum CodingKeys: String, CodingKey { case device, clock, clips, operations, purgedOperationIDs }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        device = try c.decode(String.self, forKey: .device)
        clock = try c.decode(UInt64.self, forKey: .clock)
        clips = try c.decode([UUID: Clip].self, forKey: .clips)
        operations = try c.decode([UUID: HistoryOperation].self, forKey: .operations)
        for (id, operation) in operations {
            operationIDsByClip[operation.clipID, default: []].insert(id)
        }
        purgedOperationIDs = try c.decodeIfPresent(Set<UUID>.self, forKey: .purgedOperationIDs) ?? []
    }

    @discardableResult public mutating func make(_ change: Change, clipID: UUID) -> HistoryOperation {
        precondition(clock < UInt64.max - 1, "Logical clock exhausted")
        clock += 1
        let operation = HistoryOperation(clipID: clipID, stamp: Stamp(counter: clock, device: device), change: change)
        apply(operation)
        return operation
    }

    public mutating func apply(_ operation: HistoryOperation) {
        guard operations[operation.id] == nil, !purgedOperationIDs.contains(operation.id), operation.stamp.counter < UInt64.max - 1 else { return }
        operations[operation.id] = operation
        operationIDsByClip[operation.clipID, default: []].insert(operation.id)
        clock = max(clock, operation.stamp.counter)
        var clip = clips[operation.clipID] ?? Clip(id: operation.clipID)
        let s = operation.stamp
        switch operation.change {
        case .insert(let v):
            if clip.content == nil { clip.content = Register(value: v, stamp: s) }
            else { clip.content?.assign(v, at: s) }
        case .favorite(let v):
            if clip.favorite == nil { clip.favorite = Register(value: v, stamp: s) }
            else { clip.favorite?.assign(v, at: s) }
        case .collection(let v):
            if clip.collection == nil { clip.collection = Register(value: v, stamp: s) }
            else { clip.collection?.assign(v, at: s) }
        case .title(let v):
            if clip.title == nil { clip.title = Register(value: v, stamp: s) }
            else { clip.title?.assign(v, at: s) }
        case .touch(let v):
            if clip.touched == nil { clip.touched = Register(value: v, stamp: s) }
            else { clip.touched?.assign(v, at: s) }
        case .delete: clip.deleted = true
        case .purge(let ids):
            clip.deleted = true; clip.content = nil; clip.title = nil; clip.touched = nil; clip.favorite = nil; clip.collection = nil
            for id in ids {
                if let removed = operations.removeValue(forKey: id) {
                    operationIDsByClip[removed.clipID]?.remove(id)
                    if operationIDsByClip[removed.clipID]?.isEmpty == true {
                        operationIDsByClip.removeValue(forKey: removed.clipID)
                    }
                }
                purgedOperationIDs.insert(id)
            }
        }
        clips[clip.id] = clip
    }

    /// Origin comes from the insertion stamp, so favorites/touches from other Macs never change ownership.
    public func history(on device: String) -> [Clip] { visible { $0.content?.stamp.device == device } }

    public var visible: [Clip] { visible(matching: { _ in true }) }

    public func visible(matching matches: (Clip) throws -> Bool) rethrows -> [Clip] {
        // Sort lightweight keys so comparisons and moves do not copy whole clips.
        let values = clips.values
        let ordered = try values.indices.compactMap { index -> (index: Dictionary<UUID, Clip>.Index, date: Date)? in
            let clip = values[index]
            guard !clip.deleted, clip.content != nil, try matches(clip) else { return nil }
            return (index, clip.lastUsed)
        }.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return values[lhs.index].id < values[rhs.index].id
        }
        return ordered.map { values[$0.index] }
    }
}
