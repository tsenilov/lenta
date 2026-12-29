import AppKit
import LentaCore
import SwiftUI

/// The card's display name is untrusted. Resolve the identifier on this Mac
/// before offering a rule and check the same source again after confirmation.
struct CardExclusion: Equatable {
    let card: UUID
    // Metadata can change independently while the alert or edit queue is pending.
    struct Revision: Equatable {
        let content, favorite, collection, title, touched: Stamp?

        init(_ clip: Clip) {
            content = clip.content?.stamp
            favorite = clip.favorite?.stamp
            collection = clip.collection?.stamp
            title = clip.title?.stamp
            touched = clip.touched?.stamp
        }
    }

    let revision: Revision
    let bundleID: String
    let name: String
    let shared: Bool

    static func validID(_ value: String) -> Bool {
        guard value.utf8.count <= 255, value.contains("."), value != "org.lenta.clipboard" else { return false }
        return value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    @MainActor static func installedName(_ id: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
              url.isFileURL, let bundle = Bundle(url: url), bundle.bundleIdentifier == id else { return nil }
        return bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? id
    }

    var title: String { L10n.tr("Не записывать из «{0}»…", arguments: [name]) }
    var explanation: String {
        shared
            ? L10n.tr("Новые копии из этого приложения не попадут в историю на устройствах с общими настройками.")
            : L10n.tr("Новые копии из этого приложения не попадут в историю на этом Mac.")
    }
}

extension AppModel {
    func cardExclusion(for id: UUID, resolve: @MainActor (String) -> String? = { CardExclusion.installedName($0) }) -> CardExclusion? {
        guard let clip = replica.clips[id], !clip.deleted, let content = clip.content,
              content.stamp.device == deviceID, let source = content.value.sourceBundleID,
              CardExclusion.validID(source), excludedApps.utf8.count + source.utf8.count + 1 < 32768,
              !ClipboardSourceGate.exclusions(excludedApps).contains(source.lowercased()),
              let name = resolve(source), !name.isEmpty, name.count <= 80,
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return CardExclusion(card: id, revision: CardExclusion.Revision(clip), bundleID: source, name: name, shared: sharesSettings)
    }

    @discardableResult
    func applyCardExclusion(_ suggestion: CardExclusion, deleteCard: Bool = false,
                            resolve: @MainActor (String) -> String? = { CardExclusion.installedName($0) }) -> Bool {
        guard cardExclusion(for: suggestion.card, resolve: resolve) == suggestion,
              appendCardExclusion(suggestion.bundleID) else {
            let path = [L10n.tr("Настройки"), L10n.tr("Приватность"), L10n.tr("Исключённые приложения")]
            error = L10n.tr("Не удалось сохранить: {0}", arguments: [path.joined(separator: " → ")])
            return false
        }
        if deleteCard { eraseExcludedCard(suggestion) }
        return true
    }
}

struct CardExclusionAction: View {
    @ObservedObject var model: AppModel
    let id: UUID

    var body: some View {
        if let source = model.cardExclusion(for: id) {
            Button(source.title) {
                let alert = NSAlert()
                alert.messageText = source.title
                alert.informativeText = [source.bundleID, source.explanation,
                    L10n.tr("Если поставить флажок, карточка удалится без корзины с этого Mac, а при синхронизации — и с других Mac. Старые архивы не изменятся.")
                ].joined(separator: "\n\n")
                let checkbox = NSButton(checkboxWithTitle: L10n.tr("Также удалить эту карточку навсегда"),
                                        target: nil, action: nil)
                checkbox.state = .off
                checkbox.sizeToFit()
                alert.accessoryView = checkbox
                alert.addButton(withTitle: L10n.tr("Отмена"))
                alert.addButton(withTitle: L10n.tr("Исключить"))
                if alert.runModal() == .alertSecondButtonReturn {
                    model.applyCardExclusion(source, deleteCard: checkbox.state == .on)
                }
            }
        }
    }
}
