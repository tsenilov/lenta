import Foundation

public struct CollectionCatalog: Codable, Equatable, Sendable {
    private static let maxOrderingCount = 1000

    public var colors: [String: Register<Int>] = [:]
    public var removed: [String: Register<Bool>] = [:]
    public var displayNames: [String: Register<String>] = [:]
    public var ordering: Register<[String]>?
    // Share the existing encrypted per-device snapshot and its logical clock.
    // Keep an unknown future identifier intact when updating unrelated fields.
    public private(set) var appearance: Register<String>?
    public var theme: LentaTheme { appearance.flatMap { LentaTheme(rawValue: $0.value) } ?? .system }
    public internal(set) var organization: LibraryOrganization?
    public var clock: UInt64 = 0
    // Local receive state only. No entry is copied into a source snapshot,
    // merged from archives, or created by v1 synchronization.
    private var receivedSourceClocks: [String: UInt64]?

    public mutating func setTheme(_ theme: LentaTheme, device: String) throws {
        guard theme.rawValue != (appearance?.value ?? LentaTheme.system.rawValue) else { return }
        guard !device.isEmpty, device.utf8.count <= 128, clock < UInt64.max - 3 else {
            throw HistoryError.invalidOperation
        }
        clock += 1
        appearance = Register(value: theme.rawValue, stamp: Stamp(counter: clock, device: device))
    }

    public init() {}
    private enum CodingKeys: String, CodingKey { case colors, removed, displayNames, ordering, clock, appearance, organization, receivedSourceClocks }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        colors = try c.decodeIfPresent([String: Register<Int>].self, forKey: .colors) ?? [:]
        removed = try c.decodeIfPresent([String: Register<Bool>].self, forKey: .removed) ?? [:]
        displayNames = try c.decodeIfPresent([String: Register<String>].self, forKey: .displayNames) ?? [:]
        ordering = try c.decodeIfPresent(Register<[String]>.self, forKey: .ordering)
        clock = try c.decodeIfPresent(UInt64.self, forKey: .clock) ?? 0
        receivedSourceClocks = try c.decodeIfPresent([String: UInt64].self, forKey: .receivedSourceClocks)
        if let receipts = receivedSourceClocks {
            guard receipts.count <= 1000, receipts.allSatisfy({
                (1...128).contains($0.key.utf8.count) && $0.value > 0 && $0.value <= clock
            }) else { throw HistoryError.invalidOperation }
        }
        organization = try c.decodeIfPresent(LibraryOrganization.self, forKey: .organization)
        try organization?.validate(clock: clock)
        appearance = try c.decodeIfPresent(Register<String>.self, forKey: .appearance)
        if let appearance {
            let stamp = appearance.stamp
            guard (1...64).contains(appearance.value.utf8.count),
                  appearance.value.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                  stamp.counter > 0, stamp.counter <= clock, stamp.counter < UInt64.max - 2,
                  !stamp.device.isEmpty, stamp.device.utf8.count <= 128 else { throw HistoryError.invalidOperation }
        }
    }

    /// Project a merged catalog onto one authenticated writer. Ordinary collection
    /// IDs contain their original names, even after a local rename or removal.
    public func sourceSnapshot(for device: String, includeAppearance: Bool = true) throws -> Self {
        guard (1...128).contains(device.utf8.count) else { throw HistoryError.invalidOperation }
        func owns(_ stamp: Stamp) -> Bool { stamp.device.utf8.elementsEqual(device.utf8) }
        var result = Self()
        result.colors = colors.filter { owns($0.value.stamp) }
        result.displayNames = displayNames.filter { result.colors[$0.key] != nil && owns($0.value.stamp) }
        result.removed = removed.filter { result.colors[$0.key] != nil && owns($0.value.stamp) }
        // A mixed order cannot be truncated under the original immutable stamp.
        if let ordering, owns(ordering.stamp), ordering.value.allSatisfy({ result.colors[$0] != nil }) {
            result.ordering = ordering
        }
        if includeAppearance, let appearance, owns(appearance.stamp) { result.appearance = appearance }
        if let local = organization?.sourceSnapshot(for: device) {
            result.organization = local.organization
            result.clock = local.clock
        }
        result.clock = max(result.clock, result.ordering?.stamp.counter ?? 0, result.appearance?.stamp.counter ?? 0)
        for item in result.colors.values { result.clock = max(result.clock, item.stamp.counter) }
        for item in result.removed.values { result.clock = max(result.clock, item.stamp.counter) }
        for item in result.displayNames.values { result.clock = max(result.clock, item.stamp.counter) }
        guard result.clock <= clock else { throw HistoryError.invalidOperation }
        var check = Self()
        try check.merge(result)
        return result
    }

    /// Supply the independently verified writer identity, never an ID from the payload.
    public func validateSource(_ device: String) throws {
        guard try sourceSnapshot(for: device) == self else { throw HistoryError.invalidOperation }
    }

    public func canonicalSourceData(for device: String) throws -> Data {
        try validateSource(device)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.userInfo[LibraryOrganization.sourceEncoding] = true
        return try encoder.encode(self)
    }

    /// Archive stamps predate the current signing identity. Rebind the imported
    /// writer before merging, without granting the backup any receive receipts.
    /// The caller supplies a stable, reserved alias outside real device IDs.
    public mutating func detachRestoredAuthorship(of device: String, alias: String,
                                                 preserving local: Self = Self()) throws {
        guard device != alias, (1...128).contains(device.utf8.count), (1...128).contains(alias.utf8.count)
        else { throw HistoryError.invalidOperation }
        // Detect malformed registers and conflicting immutable stamps before
        // changing their identities. An error must leave the archive untouched.
        var check = local
        try check.mergeArchivedCollections(self)
        var next = self
        next.receivedSourceClocks = nil
        // A backup made after an earlier restore can already contain the alias.
        // Pick the first free suffix deterministically, using only archive data.
        var occupied = Set(colors.values.map { $0.stamp.device })
        occupied.formUnion(displayNames.values.map { $0.stamp.device })
        occupied.formUnion(removed.values.map { $0.stamp.device })
        if let ordering { occupied.insert(ordering.stamp.device) }
        if let appearance { occupied.insert(appearance.stamp.device) }
        if let organization { occupied.formUnion(organization.archiveIdentities) }
        guard occupied.contains(device) else { self = next; return }
        var replacement = alias
        var suffix = 0
        while occupied.contains(replacement) || replacement == device {
            suffix += 1
            replacement = alias + "-" + String(suffix)
            guard replacement.utf8.count <= 128 else { throw HistoryError.identityCollision }
        }
        func detached<T>(_ input: Register<T>) -> Register<T> {
            guard input.stamp.device == device else { return input }
            return Register(value: input.value, stamp: Stamp(counter: input.stamp.counter, device: replacement))
        }
        // Do not turn a duplicate of a live local register into a competing
        // author under a different tie-break order.
        for id in colors.keys {
            if local.colors[id]?.stamp.device == device {
                next.colors[id] = nil
                next.displayNames[id] = nil
            }
        }
        next.colors = next.colors.mapValues(detached)
        next.displayNames = next.displayNames.filter { local.displayNames[$0.key]?.stamp.device != device }.mapValues(detached)
        next.removed = next.removed.filter { local.removed[$0.key]?.stamp.device != device }.mapValues(detached)
        next.ordering = local.ordering?.stamp.device == device ? nil : ordering.map(detached)
        next.appearance = appearance.map(detached)
        try next.organization?.detachRestoredAuthorship(of: device, alias: replacement,
                                                        preserving: local.organization, clock: clock)
        check = local
        try check.mergeArchivedCollections(next)
        self = next
    }

    public mutating func mergeSource(_ incoming: Self, from device: String, includeAppearance: Bool = true) throws {
        try incoming.validateSource(device)
        guard incoming.clock > 0, incoming.clock >= (receivedSourceClocks?[device] ?? 0) else { return }
        var selected = incoming
        if !includeAppearance { selected.appearance = nil }
        // Names are IDs in legacy catalogs. Do not let an independent writer
        // change another owner's collection merely by choosing the same name.
        for id in incoming.colors.keys {
            if let owner = colors[id], owner.stamp.device != device {
                selected.colors[id] = nil
                selected.displayNames[id] = nil
                selected.removed[id] = nil
            } else {
                // Preserve local overrides for a collection received from this writer.
                if let label = displayNames[id], label.stamp.device != device { selected.displayNames[id] = nil }
                if let flag = removed[id], flag.stamp.device != device { selected.removed[id] = nil }
            }
        }
        if let order = selected.ordering, order.value.contains(where: { selected.colors[$0] == nil }) {
            selected.ordering = nil
        }
        if let ordering, ordering.stamp.device != device { selected.ordering = nil }
        if let organization { selected.organization?.preserveOtherWriters(in: organization, from: device) }
        var next = self
        try next.merge(selected)
        var receipts = receivedSourceClocks ?? [:]
        receipts[device] = incoming.clock
        guard receipts.count <= 1000 else { throw HistoryError.oversizedRecord }
        next.receivedSourceClocks = receipts
        self = next
    }

    /// Old local catalogs and portable backups may repeat an ID in the order.
    /// Keep its first recorded position and the original register stamp.
    public static func decodeLegacyOrdering(from data: Data) throws -> Self {
        var catalog = try JSONDecoder().decode(Self.self, from: data)
        if var ordering = catalog.ordering {
            var seen = Set<String>()
            ordering.value = ordering.value.filter { seen.insert($0).inserted }
            catalog.ordering = ordering
        }
        return catalog
    }

    public func isRemoved(_ name: String) -> Bool { removed[name]?.value == true }
    /// The original key remains the identity. Offline edits still refer to the same group.
    public mutating func rename(_ id: String, to name: String, device: String) throws {
        guard colors[id] != nil, !isRemoved(id), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.utf8.count <= 512, !["История", "Избранное"].contains(name), !name.hasPrefix("device:"), clock < UInt64.max - 3 else { throw HistoryError.invalidOperation }
        guard !resolvedNames().contains(where: { $0.key != id && $0.value == name }) else { throw HistoryError.identityCollision }
        clock += 1; displayNames[id] = Register(value: name, stamp: Stamp(counter: clock, device: device))
    }
    public func resolvedNames(including legacy: [String] = []) -> [String: String] {
        var result: [String: String] = [:], used = Set<String>()
        var nextSuffix: [String: Int] = [:]
        for id in names(including: legacy).sorted() {
            let base = displayNames[id]?.value ?? id
            var suffix = nextSuffix[base] ?? 1
            var label: String
            repeat {
                label = suffix == 1 ? base : base + " (\(suffix))"
                suffix += 1
            } while !used.insert(label).inserted
            nextSuffix[base] = suffix
            result[id] = label
        }
        return result
    }
    public mutating func remove(_ name: String, device: String) throws {
        guard colors[name] != nil else { throw HistoryError.invalidOperation }
        guard !isRemoved(name) else { return }
        guard clock < UInt64.max - 3 else { throw HistoryError.invalidOperation }
        clock += 1; removed[name] = Register(value: true, stamp: Stamp(counter: clock, device: device))
    }
    public func names(including legacy: [String] = []) -> [String] {
        let all = Set(colors.keys).union(legacy.filter { !$0.isEmpty }).filter { !isRemoved($0) }
        var seen = Set<String>()
        let ordered = (ordering?.value ?? []).filter { all.contains($0) && seen.insert($0).inserted }
        return ordered + all.subtracting(ordered).sorted()
    }
    public func resolvedColors(including legacy: [String] = []) -> [String: Int] {
        var result: [String: Int] = [:]
        // Each occupied index points to a known end of its contiguous occupied run.
        var occupiedThrough: [Int: Int] = [:]
        for name in Set(colors.keys).union(legacy).sorted() {
            let preferred = colors[name]?.value ?? 0
            var available = preferred
            while let end = occupiedThrough[available] { available = end + 1 }

            // Compress the path through the newly occupied index for later lookups.
            var index = preferred
            while let end = occupiedThrough[index] {
                occupiedThrough[index] = available
                index = end + 1
            }
            occupiedThrough[available] = available
            result[name] = available
        }
        return result
    }
    public mutating func create(_ name: String, device: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf8.count <= 512 else { throw HistoryError.invalidOperation }
        if colors[name] != nil {
            if isRemoved(name) {
                guard clock < UInt64.max - 3 else { throw HistoryError.invalidOperation }
                clock += 1; removed[name] = Register(value: false, stamp: Stamp(counter: clock, device: device))
                if displayNames[name] != nil { displayNames[name] = Register(value: name, stamp: Stamp(counter: clock, device: device)) }
            }
            return
        }
        guard colors.count < 1000 else { throw HistoryError.oversizedRecord }
        guard clock < UInt64.max - 3 else { throw HistoryError.invalidOperation }
        clock += 1
        let occupied = Set(colors.values.map(\.value))
        let color = (0...).first { !occupied.contains($0) }!
        colors[name] = Register(value: color, stamp: Stamp(counter: clock, device: device))
    }
    public mutating func move(_ name: String, onto target: String, device: String, including legacy: [String] = []) {
        var list = names(including: legacy)
        guard list.count <= Self.maxOrderingCount,
              clock < UInt64.max - 3, name != target, list.contains(name), let destination = list.firstIndex(of: target) else { return }
        list.removeAll { $0 == name }; list.insert(name, at: min(destination, list.count))
        clock += 1; ordering = Register(value: list, stamp: Stamp(counter: clock, device: device))
    }
    @discardableResult
    public mutating func place(_ name: String, adjacentTo target: String, after: Bool, device: String, including legacy: [String] = [], displayed: [String]? = nil) -> Bool {
        var list = displayed ?? names(including: legacy)
        guard list.count <= Self.maxOrderingCount,
              Set(list) == Set(names(including: legacy)), Set(list).count == list.count else { return false }
        guard clock < UInt64.max - 3, name != target, list.contains(name) else { return false }
        list.removeAll { $0 == name }
        guard let index = list.firstIndex(of: target) else { return false }
        list.insert(name, at: index + (after ? 1 : 0))
        guard ordering?.value != list else { return true }
        clock += 1
        ordering = Register(value: list, stamp: Stamp(counter: clock, device: device))
        return true
    }
    /// Importing clipboard history preserves the receiving device's settings.
    public mutating func mergeArchivedCollections(_ other: Self) throws {
        var history = other
        history.appearance = nil
        try merge(history)
    }

    public mutating func merge(_ other: Self) throws {
        guard other.removed.count <= 1000, other.colors.count <= 1000, other.displayNames.count <= 1000,
              (other.ordering?.value.count ?? 0) <= Self.maxOrderingCount,
              Set(displayNames.keys).union(other.displayNames.keys).count <= 1000,
              Set(colors.keys).union(other.colors.keys).count <= 1000, Set(removed.keys).union(other.removed.keys).count <= 1000 else { throw HistoryError.oversizedRecord }
        func valid(_ stamp: Stamp) -> Bool {
            stamp.counter > 0 && stamp.counter < UInt64.max - 2 && !stamp.device.isEmpty && stamp.device.utf8.count <= 128
        }
        func validName(_ name: String) -> Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 512 }
        func checkIdentity<T>(_ current: Register<T>?, _ incoming: Register<T>) throws {
            if let current, current.stamp == incoming.stamp, current.value != incoming.value {
                throw HistoryError.identityCollision
            }
        }
        // Validate the complete snapshot before changing anything.
        guard other.clock < UInt64.max - 2 else { throw HistoryError.invalidOperation }
        if let incoming = other.appearance {
            guard valid(incoming.stamp), incoming.stamp.counter <= other.clock else { throw HistoryError.invalidOperation }
            try checkIdentity(appearance, incoming)
        }
        for (name, incoming) in other.colors {
            guard validName(name), incoming.value >= 0, incoming.value < 10000,
                  valid(incoming.stamp), incoming.stamp.counter <= other.clock else { throw HistoryError.invalidOperation }
            try checkIdentity(colors[name], incoming)
        }
        if let incoming = other.ordering {
            guard valid(incoming.stamp), incoming.stamp.counter <= other.clock,
                  incoming.value.allSatisfy(validName), Set(incoming.value).count == incoming.value.count else { throw HistoryError.invalidOperation }
            try checkIdentity(ordering, incoming)
        }
        for (name, incoming) in other.removed {
            guard validName(name), valid(incoming.stamp), incoming.stamp.counter <= other.clock else { throw HistoryError.invalidOperation }
            try checkIdentity(removed[name], incoming)
        }
        for (id, incoming) in other.displayNames {
            guard other.colors[id] != nil, validName(id), validName(incoming.value), !["История", "Избранное"].contains(incoming.value), !incoming.value.hasPrefix("device:"),
                  valid(incoming.stamp), incoming.stamp.counter <= other.clock else { throw HistoryError.invalidOperation }
            try checkIdentity(displayNames[id], incoming)
        }
        if let incoming = other.organization {
            var next = organization ?? LibraryOrganization()
            try next.merge(incoming, clock: other.clock)
            organization = next
        }
        for (id, incoming) in other.displayNames {
            if var current = displayNames[id] { current.assign(incoming.value, at: incoming.stamp); displayNames[id] = current }
            else { displayNames[id] = incoming }
        }
        for (name, incoming) in other.removed {
            if var current = removed[name] { current.assign(incoming.value, at: incoming.stamp); removed[name] = current }
            else { removed[name] = incoming }
        }
        for (name, incoming) in other.colors {
            if var current = colors[name] { current.assign(incoming.value, at: incoming.stamp); colors[name] = current }
            else { colors[name] = incoming }
        }
        if let incoming = other.ordering {
            if var current = ordering { current.assign(incoming.value, at: incoming.stamp); ordering = current }
            else { ordering = incoming }
        }
        if let incoming = other.appearance {
            if var current = appearance {
                current.assign(incoming.value, at: incoming.stamp)
                appearance = current
            } else { appearance = incoming }
        }
        clock = max(clock, other.clock)
    }
}
