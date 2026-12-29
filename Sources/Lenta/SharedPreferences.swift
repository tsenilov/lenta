import Foundation
import LentaCore

/// Only portable settings belong here. In particular, changing wheel tuning
/// must never enable event interception on a second Mac.
struct SharedPreferences: Codable, Equatable {
    var theme: LentaTheme
    var interfaceLanguage: String
    var panelPercent: Double
    var sidebarWidth: Double
    var sidebarCollapsed: Bool
    var hotCorner: String
    var cornerDelay: Int
    var cornerOption: Bool
    var mouseReverse: Bool
    var mouseSmooth: Bool
    var mouseResponse: Double
    var mouseSpeed: Double
    var mouseMinimumStep: Double
    var mouseAcceleratesSeries: Bool?
    var mouseExcluded: String
    var excludedApps: String
    var explicitExclusions: Bool? = true
    var shortcuts: [String: KeyBinding]
    var keepDuplicates: Bool?
    var collectionsByName: Bool
    var automaticUpdates: Bool

    @MainActor init(model: AppModel) {
        theme = model.theme
        interfaceLanguage = model.interfaceLanguage
        panelPercent = model.panelPercent
        sidebarWidth = model.sidebarWidth
        sidebarCollapsed = model.sidebarCollapsed
        hotCorner = model.hotCorner.rawValue
        cornerDelay = model.cornerDelay
        cornerOption = model.cornerOption
        mouseReverse = model.mouse.reverse
        mouseSmooth = model.mouse.smooth
        mouseResponse = model.mouse.response
        mouseSpeed = model.mouse.speed
        mouseMinimumStep = model.mouse.minimumStep
        mouseAcceleratesSeries = model.mouse.acceleratesSeries ? true : nil
        mouseExcluded = model.mouse.excludedApps
        excludedApps = model.excludedApps
        shortcuts = model.shortcuts.custom
        keepDuplicates = model.keepDuplicates
        collectionsByName = model.orderCollectionsByName
        automaticUpdates = model.updates.automaticallyChecks
    }

    private static var invalid: LentaError {
        .message(L10n.tr("Файл настроек повреждён или имеет неподдерживаемую версию."))
    }

    static func validApplicationID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 255 && !id.contains(where: { $0.isWhitespace || $0 == "/" })
            && id.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func validIDs(_ list: String) -> Bool {
        list.utf8.count < 32768 && list.split(whereSeparator: \.isNewline).allSatisfy {
            validApplicationID(String($0))
        }
    }

    func validate() throws {
        guard interfaceLanguage == "system" || L10n.Language(rawValue: interfaceLanguage) != nil,
              (25...50).contains(panelPercent), (176...360).contains(sidebarWidth),
              HotCorner(rawValue: hotCorner) != nil, HotCorner.delays.contains(cornerDelay),
              (0.005...1).contains(mouseResponse), (0.25...4).contains(mouseSpeed),
              (0...120).contains(mouseMinimumStep), Self.validIDs(mouseExcluded), Self.validIDs(excludedApps),
              shortcuts.count <= ShortcutAction.allCases.count,
              shortcuts.values.allSatisfy({ !$0.key.isEmpty && $0.key.utf8.count <= 256 })
        else { throw Self.invalid }
        try KeyboardShortcuts.validate(shortcuts)
    }

    static func ids(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isNewline).map(String.init))
    }

    /// Apply additions and removals individually. Another Mac may have
    /// added a different private application while this one was offline.
    static func mergeIDs(remote: String, local: String, base: String) -> String {
        if local == base { return remote }
        let old = ids(base), here = ids(local)
        let combined = ids(remote).union(here.subtracting(old)).subtracting(old.subtracting(here))
        return combined == ids(remote) ? remote : combined.sorted().joined(separator: "\n")
    }

    /// Keep a shortcut map together so two individually valid maps cannot
    /// produce a conflicting global binding by mixing their entries.
    func mergingChanges(from local: Self, since base: Self) -> Self {
        var result = self
        func merge<Value: Equatable>(_ field: WritableKeyPath<Self, Value>) {
            if local[keyPath: field] != base[keyPath: field] {
                result[keyPath: field] = local[keyPath: field]
            }
        }
        merge(\.theme)
        merge(\.interfaceLanguage)
        merge(\.panelPercent)
        merge(\.sidebarWidth)
        merge(\.sidebarCollapsed)
        merge(\.hotCorner)
        merge(\.cornerDelay)
        merge(\.cornerOption)
        merge(\.mouseReverse)
        merge(\.mouseSmooth)
        merge(\.mouseResponse)
        merge(\.mouseSpeed)
        merge(\.mouseMinimumStep)
        merge(\.mouseAcceleratesSeries)
        result.mouseExcluded = Self.mergeIDs(remote: mouseExcluded, local: local.mouseExcluded, base: base.mouseExcluded)
        result.excludedApps = Self.mergeIDs(remote: excludedApps, local: local.excludedApps, base: base.excludedApps)
        merge(\.shortcuts)
        merge(\.keepDuplicates)
        merge(\.collectionsByName)
        merge(\.automaticUpdates)
        return result
    }

    @MainActor func apply(to model: AppModel) throws {
        try validate()
        guard let corner = HotCorner(rawValue: hotCorner) else { throw Self.invalid }

        // replace can fail when macOS registers the shortcuts, even after
        // validation. Finish both throwing operations before applying the remaining fields.
        let previous = model.shortcuts.custom
        if previous != shortcuts { try model.shortcuts.replace(shortcuts) }
        do {
            if model.theme != theme { try model.applySharedTheme(theme) }
        } catch {
            if previous != shortcuts {
                do { try model.shortcuts.replace(previous) }
                catch { throw LentaError.message(L10n.tr("Восстановление не завершено: ") + error.localizedDescription) }
            }
            throw error
        }

        if model.interfaceLanguage != interfaceLanguage { model.interfaceLanguage = interfaceLanguage }
        if model.panelPercent != panelPercent { model.panelPercent = panelPercent }
        if model.sidebarWidth != sidebarWidth { model.setSidebarWidth(sidebarWidth) }
        if model.sidebarCollapsed != sidebarCollapsed { model.sidebarCollapsed = sidebarCollapsed }
        if model.cornerDelay != cornerDelay { model.cornerDelay = cornerDelay }
        if model.cornerOption != cornerOption { model.cornerOption = cornerOption }
        if model.hotCorner != corner { model.hotCorner = corner }
        let mouse = model.mouse
        if mouse.reverse != mouseReverse { mouse.reverse = mouseReverse }
        if mouse.smooth != mouseSmooth { mouse.smooth = mouseSmooth }
        if mouse.response != mouseResponse { mouse.response = mouseResponse }
        if mouse.speed != mouseSpeed { mouse.speed = mouseSpeed }
        if mouse.minimumStep != mouseMinimumStep { mouse.minimumStep = mouseMinimumStep }
        if mouse.acceleratesSeries != (mouseAcceleratesSeries ?? false) { mouse.acceleratesSeries = mouseAcceleratesSeries ?? false }
        if mouse.excludedApps != mouseExcluded { mouse.excludedApps = mouseExcluded }
        if model.excludedApps != excludedApps {
            model.excludedApps = excludedApps
            model.saveExcludedApps()
        }
        if let keepDuplicates, model.keepDuplicates != keepDuplicates { model.keepDuplicates = keepDuplicates }
        if model.orderCollectionsByName != collectionsByName { model.orderCollectionsByName = collectionsByName }
        if model.updates.automaticallyChecks != automaticUpdates { model.updates.automaticallyChecks = automaticUpdates }
    }
}
