import Foundation
import LentaCore
import SwiftUI

/// Local counters, newest first. No timestamps, clipboard data or target apps.
struct PasteUsage {
    static let account = "paste-usage"
    private struct Entry: Codable {
        let id: UUID
        let count: Int
    }
    private var entries: [Entry] = []
    private(set) var frequent: [UUID] = []
    private static let limit = 256

    init() {}

    init(data: Data) throws {
        let saved = try JSONDecoder().decode([Entry].self, from: data)
        guard saved.count <= Self.limit, Set(saved.map(\.id)).count == saved.count,
              saved.allSatisfy({ $0.count > 0 }) else { throw HistoryError.invalidOperation }
        entries = saved
        rank()
    }

    var encoded: Data? {
        get throws { entries.isEmpty ? nil : try JSONEncoder().encode(entries) }
    }

    mutating func record(_ ids: [UUID]) {
        var seen = Set<UUID>()
        let counts = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.count) })
        let latest = ids.filter { seen.insert($0).inserted }.map {
            Entry(id: $0, count: min(counts[$0] ?? 0, Int.max - 1) + 1)
        }
        entries = Array((latest + entries.filter { !seen.contains($0.id) }).prefix(Self.limit))
        rank()
    }

    @discardableResult mutating func prune(_ records: [UUID: Clip]) -> Bool {
        let oldCount = entries.count
        entries.removeAll { item in
            guard let clip = records[item.id] else { return true }
            return clip.deleted || clip.content == nil
        }
        guard oldCount != entries.count else { return false }
        rank()
        return true
    }

    private mutating func rank() {
        // Stable sort breaks ties by recency.
        frequent = entries.filter { $0.count > 1 }.sorted { $0.count > $1.count }.prefix(20).map(\.id)
    }
}

struct FrequentDestination: View {
    @ObservedObject var model: AppModel
    var compact = false

    var body: some View {
        let count = model.frequentClips.count
        if count > 0 || model.section == AppModel.frequent {
            SidebarDestination(model: model, title: L10n.tr("Часто вставляю"), icon: "bolt.fill", color: .indigo,
                               count: count, sectionID: AppModel.frequent, acceptsDrop: false, iconsOnly: compact)
                .contextMenu {
                    Button(L10n.tr("Сбросить счётчики вставок")) { model.resetPasteUsage() }
                }
        }
    }
}
