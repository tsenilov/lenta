import Foundation

/// Only rules and references travel in the encrypted catalog, never search results or clipboard bytes.
public struct SmartCollection: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var query: String
    public var filter: ClipFilter

    public init(id: UUID = UUID(), name: String, query: String, filter: ClipFilter) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.filter = filter
    }

    public init(saving draft: SmartCollection, asCopy: Bool = false) {
        id = asCopy ? UUID() : draft.id
        name = draft.normalizedName
        query = draft.query
        filter = draft.filter
    }

    public var normalizedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var valid: Bool {
        let criteria = smartFilter
        return !normalizedName.isEmpty && name.utf8.count <= 256 &&
        !name.contains(where: \.isNewline) && query.utf8.count <= 1024 && criteria.valid &&
        (criteria.active || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

public struct CardDelivery: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let clip: UUID
    public let target: String
}

public struct LibraryOrganization: Codable, Equatable, Sendable {
    // Per-writer progress lets an offline Mac distinguish a removed entry from an
    // unseen insert, without keeping every deleted rule or old pin forever.
    private var seen: [String: UInt64] = [:]
    private var rules: [UUID: Register<SmartCollection>] = [:]
    fileprivate var pins: [UUID: Register<Bool>] = [:]
    // Each sender owns its recent deliveries, so concurrent senders cannot erase one another.
    private var outgoing: [String: Register<[CardDelivery]>] = [:]

    static let sourceEncoding = CodingUserInfoKey(rawValue: "org.lenta.catalog.source")!

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(seen, forKey: .seen)
        try fields.encode(outgoing, forKey: .outgoing)
        // Swift encodes non-string dictionary keys as alternating array
        // elements. JSONEncoder.sortedKeys alone cannot stabilize these.
        if encoder.userInfo[Self.sourceEncoding] as? Bool == true {
            func write<T: Encodable>(_ map: [UUID: T], _ key: CodingKeys) throws {
                var pairs = fields.nestedUnkeyedContainer(forKey: key)
                for (id, value) in map.sorted(by: { $0.key < $1.key }) {
                    try pairs.encode(id)
                    try pairs.encode(value)
                }
            }
            try write(rules, .rules)
            try write(pins, .pins)
        } else {
            try fields.encode(rules, forKey: .rules)
            try fields.encode(pins, forKey: .pins)
        }
    }

    // Keep an author's progress even after their last rule or pin was deleted.
    // An absent entry removes only that author's older registers during merge.
    func sourceSnapshot(for device: String) -> (organization: Self, clock: UInt64)? {
        guard let progress = seen.first(where: { $0.key.utf8.elementsEqual(device.utf8) })?.value else { return nil }
        var result = Self()
        result.seen = [device: progress]
        result.rules = rules.filter { $0.value.stamp.device.utf8.elementsEqual(device.utf8) }
        result.pins = pins.filter { $0.value.stamp.device.utf8.elementsEqual(device.utf8) }
        result.outgoing = outgoing.filter {
            $0.key.utf8.elementsEqual(device.utf8) && $0.value.stamp.device.utf8.elementsEqual(device.utf8)
        }
        return (result, progress)
    }

    mutating func preserveOtherWriters(in existing: Self, from device: String) {
        rules = rules.filter { existing.rules[$0.key].map { $0.stamp.device == device } ?? true }
        pins = pins.filter { existing.pins[$0.key].map { $0.stamp.device == device } ?? true }
    }

    var archiveIdentities: Set<String> {
        var result = Set(seen.keys)
        // A sender cannot target itself after rebinding.
        for list in outgoing.values { result.formUnion(list.value.map(\.target)) }
        return result
    }

    mutating func detachRestoredAuthorship(of device: String, alias: String,
                                          preserving local: Self?, clock: UInt64) throws {
        guard let progress = seen.removeValue(forKey: device) else { return }
        guard seen[alias] == nil else { throw HistoryError.identityCollision }
        seen[alias] = progress
        let known = local?.seen[device] ?? 0
        func detached<T>(_ input: [UUID: Register<T>], existing: [UUID: Register<T>]) -> [UUID: Register<T>] {
            var result = input
            for (id, value) in input {
                if existing[id]?.stamp.device == device {
                    result[id] = nil
                } else if value.stamp.device == device {
                    // The old author's progress may already represent a local
                    // deletion. Rebinding must not resurrect stale rules or pins.
                    if existing[id] == nil && value.stamp.counter <= known {
                        result[id] = nil
                    } else {
                        result[id]?.stamp = Stamp(counter: value.stamp.counter, device: alias)
                    }
                }
            }
            return result
        }
        rules = detached(rules, existing: local?.rules ?? [:])
        pins = detached(pins, existing: local?.pins ?? [:])
        if var list = outgoing.removeValue(forKey: device), list.stamp.counter > known {
            let existing = Set(local?.outgoing[device]?.value.map(\.id) ?? [])
            list.value.removeAll { existing.contains($0.id) }
            list.stamp = Stamp(counter: list.stamp.counter, device: alias)
            if !list.value.isEmpty { outgoing[alias] = list }
        }
        try validate(clock: clock)
    }

    public func smartCollection(id: UUID) -> SmartCollection? { rules[id]?.value }
    public func smartCollectionStamp(id: UUID) -> Stamp? { rules[id]?.stamp }
    public var smartCollections: [SmartCollection] {
        rules.values.map(\.value).sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id.uuidString < $1.id.uuidString : comparison == .orderedAscending
        }
    }
    public func isPinned(_ id: UUID) -> Bool { pins[id]?.value == true }
    public var pinnedIDs: [UUID] {
        pins.filter { $0.value.value }.sorted { $0.value.stamp > $1.value.stamp }.map(\.key)
    }
    public var deliveredIDs: Set<UUID> {
        Set(outgoing.values.lazy.flatMap { $0.value.map(\.clip) })
    }

    public func deliveries(to target: String) -> [CardDelivery] {
        outgoing.values.sorted { $0.stamp > $1.stamp }.flatMap { $0.value.filter { $0.target == target } }
    }

    func validate(clock: UInt64) throws {
        func validDevice(_ id: String) -> Bool { !id.isEmpty && id.utf8.count <= 128 }
        func valid(_ stamp: Stamp) -> Bool {
            validDevice(stamp.device) && (seen[stamp.device] ?? 0) >= stamp.counter && stamp.counter > 0 && stamp.counter <= clock && stamp.counter < UInt64.max - 2
        }
        guard rules.count <= 2048, pins.count <= 8192, outgoing.count <= 512, seen.count <= 1000 else { throw HistoryError.oversizedRecord }
        guard seen.allSatisfy({ validDevice($0.key) && $0.value > 0 && $0.value <= clock && $0.value < UInt64.max - 2 }) else {
            throw HistoryError.invalidOperation
        }
        for (id, record) in rules {
            guard valid(record.stamp) else { throw HistoryError.invalidOperation }
            guard record.value.valid, record.value.id == id else { throw HistoryError.invalidOperation }
        }
        for record in pins.values where !valid(record.stamp) { throw HistoryError.invalidOperation }
        for (sender, list) in outgoing {
            guard valid(list.stamp), sender == list.stamp.device, list.value.count <= 50,
                  Set(list.value.map(\.id)).count == list.value.count,
                  list.value.allSatisfy({ validDevice($0.target) && $0.target != sender }) else { throw HistoryError.invalidOperation }
        }
    }

    mutating func merge(_ incoming: Self, clock: UInt64) throws {
        try incoming.validate(clock: clock)
        func combine<T>(_ current: Register<T>, _ other: Register<T>) throws -> Register<T> {
            if current.stamp == other.stamp, current.value != other.value { throw HistoryError.identityCollision }
            return current.stamp < other.stamp ? other : current
        }
        func reconcile<T>(_ local: [UUID: Register<T>], _ remote: [UUID: Register<T>]) throws -> [UUID: Register<T>] {
            var result = local
            for (id, value) in local where remote[id] == nil {
                if incoming.seen[value.stamp.device, default: 0] >= value.stamp.counter { result.removeValue(forKey: id) }
            }
            for (id, value) in remote {
                if let previous = local[id] { result[id] = try combine(previous, value) }
                else if seen[value.stamp.device, default: 0] < value.stamp.counter { result[id] = value }
            }
            return result
        }
        rules = try reconcile(rules, incoming.rules)
        pins = try reconcile(pins, incoming.pins)
        try outgoing.merge(incoming.outgoing, uniquingKeysWith: combine)
        seen.merge(incoming.seen, uniquingKeysWith: max)
        try validate(clock: UInt64.max)
    }

    fileprivate mutating func apply(_ edit: CollectionCatalog.OrganizationEdit, stamp: Stamp) throws {
        seen[stamp.device] = stamp.counter
        switch edit {
        case .save(let rule):
            rules[rule.id] = Register(value: rule, stamp: stamp)
        case .remove(let id):
            rules.removeValue(forKey: id)
        case .pin(let id, let enabled):
            pins[id] = enabled ? Register(value: true, stamp: stamp) : nil
        case .send(let id, let target):
            var list = outgoing[stamp.device]?.value ?? []
            list.removeAll { $0.target == target && $0.clip == id }
            list.insert(CardDelivery(id: UUID(), clip: id, target: target), at: 0)
            outgoing[stamp.device] = Register(value: Array(list.prefix(50)), stamp: stamp)
        }
        try validate(clock: stamp.counter)
    }
}

public extension CollectionCatalog {
    enum OrganizationEdit { case save(SmartCollection), remove(UUID), pin(UUID, Bool), send(UUID, String) }

    mutating func removeDeletedPins(in replica: Replica, device: String) throws {
        guard var next = organization, !next.pins.isEmpty else { return }
        let deleted = next.pins.keys.filter { replica.clips[$0]?.deleted == true }
        guard let first = deleted.first else { return }
        guard clock < UInt64.max - 3 else { throw HistoryError.invalidOperation }
        for id in deleted.dropFirst() { next.pins.removeValue(forKey: id) }
        try next.apply(.pin(first, false), stamp: Stamp(counter: clock + 1, device: device))
        organization = next
        clock += 1
    }

    mutating func organize(_ edit: OrganizationEdit, device: String) throws {
        guard clock < UInt64.max - 3 else { throw HistoryError.invalidOperation }
        var next = organization ?? LibraryOrganization()
        try next.apply(edit, stamp: Stamp(counter: clock + 1, device: device))
        // Removals must still work when independent offline edits grew the catalog.
        switch edit {
        case .remove, .pin(_, false): break
        default:
            guard try JSONEncoder().encode(next).count <= 450_000 else { throw HistoryError.oversizedRecord }
        }
        organization = next
        clock += 1
    }
}
