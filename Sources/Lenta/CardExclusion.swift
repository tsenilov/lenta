import AppKit
import LentaCore
import SwiftUI

/// The card's display name is untrusted. Resolve the identifier on this Mac
/// before offering a rule and check the same source again after confirmation.
struct CardExclusion: Equatable {
    let card: UUID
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
            ? L10n.tr("Новые копии из этого приложения не попадут в историю на устройствах с общими настройками. Старые копии сохранятся.")
            : L10n.tr("Новые копии из этого приложения не попадут в историю на этом Mac. Старые копии сохранятся.")
    }
}

extension AppModel {
    func cardExclusion(for id: UUID, resolve: @MainActor (String) -> String? = { CardExclusion.installedName($0) }) -> CardExclusion? {
        guard let clip = replica.clips[id], !clip.deleted, let content = clip.content,
              content.stamp.device == deviceID, let source = content.value.sourceBundleID,
              CardExclusion.validID(source), excludedApps.utf8.count + source.utf8.count + 1 < 32768,
              !excludedApps.split(whereSeparator: \.isNewline).contains(where: {
                  $0.trimmingCharacters(in: .whitespaces) == source
              }), let name = resolve(source), !name.isEmpty, name.count <= 80,
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return CardExclusion(card: id, bundleID: source, name: name, shared: sharesSettings)
    }

    @discardableResult
    func applyCardExclusion(_ suggestion: CardExclusion, resolve: @MainActor (String) -> String? = { CardExclusion.installedName($0) }) -> Bool {
        guard cardExclusion(for: suggestion.card, resolve: resolve) == suggestion else {
            let path = [L10n.tr("Настройки"), L10n.tr("Приватность"), L10n.tr("Исключённые приложения")]
            error = L10n.tr("Не удалось сохранить: {0}", arguments: [suggestion.name]) + " · " + path.joined(separator: " → ")
            return false
        }
        excludedApps = excludedApps.isEmpty ? suggestion.bundleID : excludedApps + "\n" + suggestion.bundleID
        saveExcludedApps()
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
                alert.informativeText = source.explanation + "\n\n" + source.bundleID
                alert.addButton(withTitle: L10n.tr("Отмена"))
                alert.addButton(withTitle: L10n.tr("Исключить"))
                if alert.runModal() == .alertSecondButtonReturn {
                    model.applyCardExclusion(source)
                }
            }
        }
    }
}
