import SwiftUI
import LentaCore

enum NearbyCards {
    struct Snapshot: Sendable {
        let ids: [UUID]
        let summaries: [UUID: String]
    }

    // Redacting a long URL may require inspecting a whole token. Do it once
    // per change, with the same off-main snapshot used for the date scan.
    static func snapshot(_ records: [UUID: Clip], around id: UUID) async throws -> Snapshot {
        let ids = try await scan(records, around: id)
        var summaries = [UUID: String]()
        for key in ids {
            try Task.checkCancellation()
            if let clip = records[key], let content = clip.content?.value {
                summaries[key] = SearchMatch.summary(clip, content: content)
            }
        }
        return Snapshot(ids: ids, summaries: summaries)
    }

    private struct Entry: Comparable {
        let date: Date
        let counter: UInt64
        let id: UUID

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if lhs.counter != rhs.counter { return lhs.counter < rhs.counter }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    // Keep only the nearest two on each side, independent of shelf order and paste dates.
    static func scan(_ records: [UUID: Clip], around id: UUID) async throws -> [UUID] {
        guard let anchor = records[id], !anchor.deleted, let origin = anchor.content else { return [] }
        let center = Entry(date: origin.value.copiedAt, counter: origin.stamp.counter, id: id)
        var before = [Entry](), after = [Entry]()
        for clip in records.values {
            try Task.checkCancellation()
            guard clip.id != id, !clip.deleted, let content = clip.content,
                  content.stamp.device == origin.stamp.device else { continue }
            let entry = Entry(date: content.value.copiedAt, counter: content.stamp.counter, id: clip.id)
            if entry < center {
                if before.count == 2 && entry < before[0] { continue }
                before.insert(entry, at: before.firstIndex { entry < $0 } ?? before.count)
                if before.count > 2 { before.removeFirst() }
            } else {
                if after.count == 2 && after[1] < entry { continue }
                after.insert(entry, at: after.firstIndex { entry < $0 } ?? after.count)
                if after.count > 2 { after.removeLast() }
            }
        }
        return (before + [center] + after).map(\.id)
    }
}

struct NearbyCardsView: View {
    @ObservedObject var model: AppModel
    let clip: Clip
    var onPreview: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: NearbyCards.Snapshot?

    var body: some View {
        let revision = model.revision
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.tr("Что копировал рядом")).font(.headline)
                Spacer()
                Button(L10n.tr("Закрыть")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let snapshot, let origin = live(clip.id)?.content {
                Text(verbatim: origin.value.deviceName + " · " + L10n.tr("Вся история устройства без фильтров"))
                    .font(.callout).foregroundStyle(.secondary)
                NearbyCardsList(cards: snapshot.ids.compactMap(live), summaries: snapshot.summaries, anchor: clip.id) { id in
                    guard live(id) != nil else { return }
                    onPreview(id)
                    dismiss()
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(20).frame(width: 470)
        .task(id: revision) {
            guard let result = try? await NearbyCards.snapshot(model.replica.clips, around: clip.id),
                  !Task.isCancelled, revision == model.revision else { return }
            if result.ids.isEmpty { dismiss() } else { snapshot = result }
        }
    }

    private func live(_ id: UUID) -> Clip? {
        guard let card = model.replica.clips[id], !card.deleted, card.content != nil else { return nil }
        return card
    }
}

struct NearbyCardsList: View {
    let cards: [Clip]
    let summaries: [UUID: String]
    let anchor: UUID
    let open: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(cards) { card in
                if let content = card.content?.value {
                    Button { open(card.id) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: content.kind == .image ? "photo" : content.kind == .link ? "link" : "doc.text")
                                .frame(width: 20).foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: summaries[card.id] ?? "…")
                                    .lineLimit(1)
                                HStack {
                                    Text(content.copiedAt, format: .dateTime.day().month().year().hour().minute().second())
                                    Text(verbatim: content.source).lineLimit(1)
                                    if card.id == anchor {
                                        Text(L10n.tr("Исходная карточка")).bold().fixedSize()
                                    }
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(9).contentShape(Rectangle())
                        .background(Color.accentColor.opacity(card.id == anchor ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).privacySensitive()
                }
            }
            if cards.count == 1 {
                Text(L10n.tr("Других карточек с этого устройства нет")).foregroundStyle(.secondary)
            }
        }
    }
}
