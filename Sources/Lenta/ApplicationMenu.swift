import AppKit
import LentaCore

/// Explicit commands for AppKit-owned windows, including the text field responder
/// chain that SwiftUI's removed application scene previously supplied.
@MainActor enum ApplicationMenu {
    static func make(delegate: AppDelegate) -> NSMenu {
        let main = NSMenu()
        let application = NSMenu(title: "Lenta")
        let settings = NSMenuItem(title: L10n.tr("Настройки…"), action: #selector(AppDelegate.settings), keyEquivalent: ",")
        settings.target = delegate
        application.addItem(settings)
        let driveSettings = NSMenuItem(title: L10n.tr("Настройки Google Drive…"), action: #selector(AppDelegate.googleDriveSettings), keyEquivalent: "")
        driveSettings.target = delegate
        application.addItem(driveSettings)
        application.addItem(.separator())
        application.addItem(NSMenuItem(title: L10n.tr("Закрыть"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        let quit = NSMenuItem(title: L10n.tr("Завершить Lenta"), action: #selector(AppDelegate.quit), keyEquivalent: "q")
        quit.target = delegate
        application.addItem(quit)
        let applicationItem = NSMenuItem(title: "Lenta", action: nil, keyEquivalent: "")
        applicationItem.submenu = application
        main.addItem(applicationItem)

        let edit = NSMenu(title: L10n.tr("Правка"))
        for (title, action, key, modifiers) in [
            (L10n.tr("Отменить действие"), "undo:", "z", NSEvent.ModifierFlags.command),
            (L10n.tr("Повторить действие"), "redo:", "z", [.command, .shift]),
            (L10n.tr("Вырезать"), "cut:", "x", .command),
            (L10n.tr("Скопировать"), "copy:", "c", .command),
            (L10n.tr("Вставить"), "paste:", "v", .command),
            (L10n.tr("Выделить всё"), "selectAll:", "a", .command)
        ] {
            let item = NSMenuItem(title: title, action: Selector(action), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            edit.addItem(item)
        }
        let editItem = NSMenuItem(title: edit.title, action: nil, keyEquivalent: "")
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }
}
