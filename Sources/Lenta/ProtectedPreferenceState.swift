import Foundation
import LentaCore

/// Persist the entire state locally inside one trust group. Only the author's
/// payload crosses the transport. An initial profile may contain v1 imports.
struct ProtectedPreferenceState: Codable, Equatable {
    struct Payload: Codable, Equatable {
        let author: UUID
        let revision: UInt64
        fileprivate let changes: [String: Change]
    }

    fileprivate enum Value: Codable, Equatable {
        case text(String), flag(Bool), integer(Int), number(Double), shortcut(KeyBinding?)
    }

    fileprivate struct Change: Codable, Equatable {
        let counter: UInt64
        let value: Value
    }

    private struct Winner: Codable, Equatable {
        let author: UUID
        let change: Change
        var counter: UInt64 { change.counter }
    }

    let author: UUID
    private(set) var payload: Payload?
    private var displayed: SharedPreferences
    private var applying = false
    private var clock: UInt64 = 0
    private var winners: [String: Winner] = [:]
    private static let maximumEntries = 32768
    private static let maximumClock = UInt64(Int64.max)

    var pendingApply: SharedPreferences? { applying ? displayed : nil }

    init(author: UUID, initial: SharedPreferences) throws {
        try initial.validate()
        self.author = author
        displayed = initial
    }

    /// Compare against the last committed presentation, never a remote snapshot.
    mutating func capture(from current: SharedPreferences) throws {
        guard !applying else { throw HistoryError.invalidOperation }
        try current.validate()
        let old = Self.fields(displayed), now = Self.fields(current)
        let edited = Set(old.keys).union(now.keys).filter { old[$0] != now[$0] }
        guard !edited.isEmpty else { displayed = current; return }
        guard clock < Self.maximumClock - 1 else { throw HistoryError.invalidOperation }
        let revision = clock + 1
        var changes = payload?.changes ?? [:]
        var next = winners
        for field in edited {
            // Only exclusion lists use absence to represent a removal.
            let change = Change(counter: revision, value: now[field] ?? .flag(false))
            changes[field] = change
            next[field] = Winner(author: author, change: change)
        }
        guard next.count <= Self.maximumEntries else { throw HistoryError.oversizedRecord }
        payload = Payload(author: author, revision: revision, changes: changes)
        winners = next
        clock = revision
        displayed = current
    }

    /// Supply the ID derived from the verified signer. Persist before calling
    /// pendingApply.apply(to:) and replay a pending apply before the next capture.
    mutating func merge(_ incoming: Payload, from verifiedAuthor: UUID) throws {
        guard incoming.author == verifiedAuthor, verifiedAuthor != author,
              incoming.revision > 0, incoming.revision < Self.maximumClock,
              incoming.changes.count <= Self.maximumEntries,
              incoming.changes.values.lazy.map(\.counter).max() == incoming.revision
        else { throw HistoryError.invalidOperation }
        var next = winners, selected = [String: Value]()
        for (field, change) in incoming.changes {
            guard change.counter > 0 else { throw HistoryError.invalidOperation }
            if let previous = winners[field] {
                if previous.counter == change.counter, previous.author == verifiedAuthor {
                    guard previous.change == change else { throw HistoryError.identityCollision }
                    continue
                }
                if previous.counter > change.counter ||
                    (previous.counter == change.counter && previous.author.uuidString > verifiedAuthor.uuidString) {
                    continue
                }
            }
            selected[field] = change.value
            next[field] = Winner(author: verifiedAuthor, change: change)
        }
        guard next.count <= Self.maximumEntries else { throw HistoryError.oversizedRecord }
        // Validate even fields that lost the comparison. A malformed record
        // cannot advance the local Lamport clock or partially change the view.
        if selected.count != incoming.changes.count {
            _ = try applyingChanges(incoming.changes.mapValues(\.value))
        }
        let result = try applyingChanges(selected)
        applying = applying || result != displayed
        displayed = result
        winners = next
        clock = max(clock, incoming.revision)
    }

    mutating func didApply(_ current: SharedPreferences) throws {
        guard applying, Self.fields(current) == Self.fields(displayed) else { throw HistoryError.invalidOperation }
        try current.validate()
        displayed = current
        applying = false
    }

    /// A local archive import is a new presentation, not an authored edit.
    /// Preserve the original stamps so replay of the same network records
    /// after restore cannot undo the import or publish it under our identity.
    mutating func rebase(from current: SharedPreferences, replacingStagedImport: Bool = false) throws {
        guard !applying || replacingStagedImport else { throw HistoryError.invalidOperation }
        try current.validate()
        displayed = current
        applying = false
    }

    /// The portable backup schema has no field mask. Build on a constant
    /// template and use the view only to suppress superseded local changes.
    func backupProjection(createdAt: Date = Date(timeIntervalSinceReferenceDate: 0)) throws -> SettingsSnapshot {
        guard !applying, payload == nil || payload?.author == author else { throw HistoryError.invalidOperation }
        let shown = Self.fields(displayed)
        var selected = [String: Value]()
        for (field, change) in payload?.changes ?? [:] {
            guard !field.hasPrefix("key."), winners[field]?.author == author,
                  winners[field]?.change == change, shown[field] == change.value else { continue }
            selected[field] = change.value
        }
        let fixed = SharedPreferences(protectedDefaults: ())
        let projected = try applyingChanges(selected, to: fixed)
        let snapshot = SettingsSnapshot(projection: projected, createdAt: createdAt)
        try snapshot.validate()
        return snapshot
    }

    private static func fields(_ p: SharedPreferences) -> [String: Value] {
        var values: [String: Value] = [
            "theme": .text(p.theme.rawValue), "language": .text(p.interfaceLanguage),
            "panel": .number(p.panelPercent), "sidebar": .number(p.sidebarWidth),
            "collapsed": .flag(p.sidebarCollapsed), "corner": .text(p.hotCorner),
            "delay": .integer(p.cornerDelay), "option": .flag(p.cornerOption),
            "reverse": .flag(p.mouseReverse), "smooth": .flag(p.mouseSmooth),
            "response": .number(p.mouseResponse), "speed": .number(p.mouseSpeed),
            "step": .number(p.mouseMinimumStep), "accelerate": .flag(p.mouseAcceleratesSeries ?? false),
            "duplicates": .flag(p.keepDuplicates ?? false), "byName": .flag(p.collectionsByName),
            "updates": .flag(p.automaticUpdates)
        ]
        for action in ShortcutAction.allCases {
            values["key." + action.rawValue] = .shortcut(p.shortcuts[action.rawValue])
        }
        for id in SharedPreferences.ids(p.mouseExcluded) { values["mouse." + id] = .flag(true) }
        for id in SharedPreferences.ids(p.excludedApps) { values["app." + id] = .flag(true) }
        return values
    }

    private func applyingChanges(_ edits: [String: Value], to base: SharedPreferences? = nil) throws -> SharedPreferences {
        var p = base ?? displayed
        var apps = SharedPreferences.ids(p.excludedApps), mouse = SharedPreferences.ids(p.mouseExcluded)
        for (key, value) in edits {
            switch (key, value) {
            case ("theme", .text(let v)):
                guard let theme = LentaTheme(rawValue: v) else { throw HistoryError.invalidOperation }
                p.theme = theme
            case ("language", .text(let v)): p.interfaceLanguage = v
            case ("panel", .number(let v)): p.panelPercent = v
            case ("sidebar", .number(let v)): p.sidebarWidth = v
            case ("collapsed", .flag(let v)): p.sidebarCollapsed = v
            case ("corner", .text(let v)): p.hotCorner = v
            case ("delay", .integer(let v)): p.cornerDelay = v
            case ("option", .flag(let v)): p.cornerOption = v
            case ("reverse", .flag(let v)): p.mouseReverse = v
            case ("smooth", .flag(let v)): p.mouseSmooth = v
            case ("response", .number(let v)): p.mouseResponse = v
            case ("speed", .number(let v)): p.mouseSpeed = v
            case ("step", .number(let v)): p.mouseMinimumStep = v
            case ("accelerate", .flag(let v)): p.mouseAcceleratesSeries = v ? true : nil
            case ("duplicates", .flag(let v)): p.keepDuplicates = v
            case ("byName", .flag(let v)): p.collectionsByName = v
            case ("updates", .flag(let v)): p.automaticUpdates = v
            case (_, .shortcut(let binding)) where key.hasPrefix("key."):
                guard let action = ShortcutAction(rawValue: String(key.dropFirst(4))) else { throw HistoryError.invalidOperation }
                p.shortcuts[action.rawValue] = binding
            case (_, .flag(let enabled)) where key.hasPrefix("app.") || key.hasPrefix("mouse."):
                let isApp = key.hasPrefix("app.")
                let id = String(key.dropFirst(isApp ? 4 : 6))
                guard (1...255).contains(id.utf8.count),
                      !id.contains(where: { $0.isWhitespace || $0 == "/" }),
                      id.rangeOfCharacter(from: .controlCharacters) == nil else { throw HistoryError.invalidOperation }
                if isApp {
                    if enabled { apps.insert(id) } else { apps.remove(id) }
                } else {
                    if enabled { mouse.insert(id) } else { mouse.remove(id) }
                }
            default: throw HistoryError.invalidOperation
            }
        }
        if apps != SharedPreferences.ids(p.excludedApps) { p.excludedApps = apps.sorted().joined(separator: "\n") }
        if mouse != SharedPreferences.ids(p.mouseExcluded) { p.mouseExcluded = mouse.sorted().joined(separator: "\n") }
        try p.validate()
        return p
    }
}

private extension SharedPreferences {
    init(protectedDefaults: Void) {
        theme = .system
        interfaceLanguage = "system"
        panelPercent = 35
        sidebarWidth = 216
        sidebarCollapsed = false
        hotCorner = "off"
        cornerDelay = 400
        cornerOption = false
        mouseReverse = true
        mouseSmooth = true
        mouseResponse = WheelPreset.balanced.tuning.response
        mouseSpeed = WheelPreset.balanced.tuning.speed
        mouseMinimumStep = WheelPreset.balanced.tuning.minimumStep
        mouseExcluded = ""
        excludedApps = ""
        shortcuts = [:]
        keepDuplicates = false
        collectionsByName = false
        automaticUpdates = true
    }
}

private extension SettingsSnapshot {
    init(projection p: SharedPreferences, createdAt: Date) {
        self.createdAt = createdAt
        applicationVersion = "protected-v2"
        panelPercent = p.panelPercent
        sidebarCollapsed = p.sidebarCollapsed
        theme = p.theme.rawValue
        deviceName = "Mac"
        retentionDays = 0
        excludedApps = p.excludedApps
        mouseEnabled = false
        mouseReverse = p.mouseReverse
        mouseSmooth = p.mouseSmooth
        mouseResponse = p.mouseResponse
        mouseSpeed = p.mouseSpeed
        mouseMinimumStep = p.mouseMinimumStep
        mouseAcceleratesSeries = p.mouseAcceleratesSeries
        mouseExcluded = p.mouseExcluded
        automaticUpdates = p.automaticUpdates
        automaticBackups = false
        collectionsByName = p.collectionsByName
        shortcuts = [:]
        cardOrders = [:]
        chronologicalSections = []
    }
}
