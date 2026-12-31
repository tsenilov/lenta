import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

final class SettingsSearchTests: XCTestCase {
    @MainActor func testScopedPermissionSearchTracksGlobalAccessAndDeniedDestination() throws {
        var global = true
        let permission = PastePermission(scoped: true, authorize: { _, prompt in
            XCTAssertFalse(prompt)
            return false
        }, allApplications: { global }, preflight: { true })
        func visible(_ page: PreferencesView.Page, _ key: String, mouseEnabled: Bool = true) -> Bool {
            let row = L10n.tr(key)
            let item = SettingsDestination(page: page, heading: "", label: row, row: row)
            return PreferencesView.isPermissionActionVisible(item, permission: permission,
                                                             mouseEnabled: mouseEnabled, scoped: true)
        }

        for page in [PreferencesView.Page.general, .mouse] {
            XCTAssertFalse(visible(page, "Выбрать приложение…"))
            XCTAssertFalse(visible(page, "Разрешить для всех приложений…"))
        }
        XCTAssertFalse(visible(.general, "Разрешить автовставку…"))
        XCTAssertTrue(visible(.general, "Проверить доступ"))
        XCTAssertTrue(visible(.general, "Открыть разрешения macOS"))

        permission.select(try XCTUnwrap(PastePermission.Target(bundleID: "test.editor", name: nil)))
        XCTAssertTrue(visible(.general, "Выбрать приложение…"))
        XCTAssertFalse(visible(.general, "Разрешить для всех приложений…"))
        XCTAssertFalse(visible(.mouse, "Выбрать приложение…"))

        global = false
        permission.refresh()
        XCTAssertFalse(visible(.general, "Открыть разрешения macOS"))
        for key in ["Выбрать приложение…", "Разрешить для всех приложений…"] {
            XCTAssertTrue(visible(.general, key))
            XCTAssertTrue(visible(.mouse, key))
            XCTAssertFalse(visible(.mouse, key, mouseEnabled: false))
        }
    }

    @MainActor func testLegacyPermissionSearchTracksAccessAndRestart() async {
        var trusted = false
        let permission = PastePermission(scoped: false, accessibility: { trusted }, preflight: { false },
                                         freshProbe: { .init(accessibility: true, eventPosting: false) })
        func visible(_ page: PreferencesView.Page, _ key: String, mouseEnabled: Bool = true) -> Bool {
            let row = L10n.tr(key)
            let item = SettingsDestination(page: page, heading: "", label: row, row: row)
            return PreferencesView.isPermissionActionVisible(item, permission: permission,
                                                             mouseEnabled: mouseEnabled, scoped: false)
        }

        XCTAssertTrue(visible(.general, "Разрешить автовставку…"))
        XCTAssertTrue(visible(.mouse, "Открыть Универсальный доступ…"))
        XCTAssertFalse(visible(.mouse, "Открыть Универсальный доступ…", mouseEnabled: false))
        await permission.checkAgain(force: true)
        XCTAssertTrue(permission.restartNeeded)
        XCTAssertFalse(visible(.general, "Разрешить автовставку…"))

        trusted = true
        permission.refresh()
        XCTAssertFalse(visible(.general, "Разрешить автовставку…"))
        XCTAssertFalse(visible(.mouse, "Открыть Универсальный доступ…"))
        XCTAssertTrue(visible(.general, "Открыть разрешения macOS"))
    }

    @MainActor func testRepeatedSearchPreservesMatchesAndTracksManualOrder() {
        let search = SettingsDestination.Search()
        for (query, manual) in [("сортировку", true), ("сортировку", false), ("сортировку", true),
                                ("", true), ("    ", true), ("микрофон", true), ("cloud", false),
                                ("crjhjcnm", false), ("несуществующий запрос", false)] {
            let expected = SettingsDestination.results(query, manualOrder: manual)
            for _ in 0..<3 {
                XCTAssertEqual(search.results(query, manualOrder: manual), expected)
            }
        }
        XCTAssertFalse(search.results("сортировку", manualOrder: true).isEmpty)
        XCTAssertFalse(search.results("сортировку", manualOrder: false).contains { $0.page == .general })
    }

    @MainActor func testHistoryOrderSearchTargetsOneSwitchForBothActions() {
        let label = L10n.tr("Показывать историю по новизне")
        let heading = L10n.tr("История")
        let target = SettingsDestination(page: .general, heading: heading, label: label, row: label)
        let search = SettingsDestination.Search()
        for query in ["Показывать историю по новизне", "Вернуть мою сортировку", "сортировку",
                      "Show newest history first", "Restore my ordering", label, L10n.tr("Вернуть мою сортировку")] {
            for enabled in [true, false, true] {
                let hits = search.results(query, manualOrder: enabled).filter { $0.page == .general && $0.heading == heading }
                XCTAssertEqual(hits, enabled ? [target] : [], query)
            }
        }
    }

    @MainActor func testSidebarArrowsFollowVisibleOrderAndStopAtEdges() {
        let pages = PreferencesView.Page.allCases
        XCTAssertNil(pages.first?.adjacent(down: false))
        XCTAssertNil(pages.last?.adjacent(down: true))
        for (page, next) in zip(pages, pages.dropFirst()) {
            XCTAssertEqual(page.adjacent(down: true), next)
            XCTAssertEqual(next.adjacent(down: false), page)
        }
    }

    @MainActor func testSearchSelectionFollowsDestinationWhenAccountActionsChange() {
        let signIn = SettingsDestination(page: .sync, heading: "Google Drive", label: "Sign in", row: "Sign in")
        let folder = SettingsDestination(page: .sync, heading: "Folder", label: "Folder")
        let device = SettingsDestination(page: .sync, heading: "Devices", label: "Devices")
        XCTAssertEqual(SettingsDestination.selectionIndex(in: [signIn, folder, device], id: folder.id), 1)
        XCTAssertEqual(SettingsDestination.selectionIndex(in: [folder, device], id: folder.id), 0)
        XCTAssertEqual(SettingsDestination.selectionIndex(in: [folder, device], id: signIn.id), 0)
        XCTAssertEqual(SettingsDestination.selectionIndex(in: [folder, device], id: nil), 0)
        XCTAssertNil(SettingsDestination.selectionIndex(in: [], id: device.id))
    }

    @MainActor func testSearchOmitsRepeatedSubtitleButKeepsDistinctContext() {
        let updates = L10n.tr("Обновления")
        XCTAssertEqual(SettingsDestination(page: .updates, heading: updates, label: updates).context, "")
        let action = L10n.tr("Проверять автоматически")
        XCTAssertEqual(SettingsDestination(page: .updates, heading: updates, label: action).context, updates)
        let appearance = L10n.tr("Внешний вид")
        let general = L10n.tr("Основные")
        XCTAssertEqual(SettingsDestination(page: .general, heading: appearance, label: general).context, appearance)
        XCTAssertEqual(SettingsDestination(page: .general, heading: appearance, label: L10n.tr("Тема")).context,
                       general + " · " + appearance)
    }

    @MainActor func testPanelHeightReadoutRoundsWithoutFractionConversion() {
        for (value, label) in [(25.0, "25"), (29.0, "29"), (37.49, "37"), (37.5, "38"), (50.0, "50")] {
            XCTAssertEqual(PreferencesView.panelHeightLabel(value), L10n.tr("{0}% экрана", arguments: [label]))
        }
    }

    @MainActor func testBuiltInDestinationsAndAliases() {
        for page in PreferencesView.Page.allCases {
            let hits = SettingsDestination.results(L10n.tr(page.rawValue))
            XCTAssertTrue(hits.contains { $0.page == page })
            XCTAssertEqual(Set(hits.map(\.id)).count, hits.count)
        }
        let queries: [(String, PreferencesView.Page, String)] = [
            ("автозапуск", .general, "Запуск и запись"),
            ("OCR", .privacy, "Поиск по фотографиям"),
            ("Spotlight", .privacy, "Поиск Spotlight"),
            ("индексация", .privacy, "Поиск Spotlight"),
            ("скорость колеса", .mouse, "Параметры колеса"),
            ("папка google", .sync, "Папка Google Drive"),
            ("rjktcf", .mouse, "Параметры колеса"),
            ("корзина", .data, "Хранение на этом Mac"),
            ("language", .general, "Внешний вид"),
            ("проверять автоматически", .updates, "Обновления")
        ]
        for (term, page, heading) in queries {
            let hits = SettingsDestination.results(term)
            XCTAssertTrue(hits.contains { $0.page == page && $0.heading == L10n.tr(heading) }, term)
        }
        XCTAssertEqual(SettingsDestination.results(L10n.tr("Обычные записи")).first?.page, .data)
        XCTAssertEqual(SettingsDestination.results(L10n.tr("Диагностика доступа")).first?.label, L10n.tr("Проверить доступ"))
        let backups = SettingsDestination.results(L10n.tr("Копии на Google Drive…"))
        XCTAssertEqual(Set(backups.map(\.heading)), [L10n.tr("Архив истории"), L10n.tr("Только настройки")])
        XCTAssertFalse(SettingsDestination.results("сортировку", manualOrder: false).contains { $0.page == .general })
        XCTAssertTrue(SettingsDestination.results("  ").isEmpty)
        XCTAssertTrue(SettingsDestination.results(UUID().uuidString).isEmpty)
    }

    @MainActor func testAliasesPrioritizeControlsAndAllowPageQualifiers() {
        let cases: [(String, PreferencesView.Page, String)] = [
            ("автозапуск", .general, "Запускать Lenta при входе в систему"),
            ("дубликаты", .data, "Найти дубликаты"),
            ("активный угол", .general, "Открывать панель из угла экрана"),
            ("OCR", .privacy, "Находить текст внутри изображений"),
            ("индексация", .privacy, "Область индексации"),
            ("мышь bundle id", .mouse, "Ввести идентификаторы вручную"),
            ("приватность bundle id", .privacy, "Ввести идентификаторы вручную"),
            ("колеса скорость", .mouse, "Скорость колеса"),
            ("корзина", .data, "Корзина"),
            ("автопроверка", .updates, "Проверять автоматически"),
            ("join group", .sync, "Подключиться к группе"),
            ("код группы", .sync, "Код группы")
        ]
        for (query, page, key) in cases {
            let first = SettingsDestination.results(query).first
            XCTAssertEqual(first?.page, page, query)
            XCTAssertEqual(first?.row, L10n.tr(key), query)
        }
        let editors = SettingsDestination.results("bundle id")
        XCTAssertEqual(Set(editors.map(\.page)), [.privacy, .mouse])
        XCTAssertEqual(Set(editors.compactMap(\.rowID)).count, 2)
        let pairing = SettingsDestination.results("сопряжение").first
        XCTAssertEqual(pairing?.heading, L10n.tr("Защищённая синхронизация"))
        XCTAssertNil(pairing?.row)
    }

    @MainActor func testStorageAndPrivacySearchTargets() {
        for query in ["корзина", "удалённые карточки", "trash", L10n.tr("Корзина")] {
            XCTAssertEqual(SettingsDestination.results(query).first?.storageSection, .trash, query)
        }
        for query in ["дубликаты", "найти дубликаты", "duplicates", L10n.tr("Дубликаты")] {
            XCTAssertEqual(SettingsDestination.results(query).first?.storageSection, .duplicates, query)
        }
        let keep = SettingsDestination.results("сохранять дубликаты").first
        XCTAssertEqual(keep?.row, L10n.tr("Сохранять повторные копии отдельно"))
        XCTAssertNil(keep?.storageSection)
        XCTAssertEqual(SettingsDestination.results("Записывать историю").map(\.page), [.privacy])
        let history = SettingsDestination.results("история", manualOrder: false)
        XCTAssertTrue(history.contains { $0.row == L10n.tr("Записывать историю") })
        XCTAssertTrue(history.contains { $0.row == L10n.tr("Хранить историю") })
        for query in ["защита", "безопасность"] {
            XCTAssertTrue(SettingsDestination.results(query).contains { $0.page == .privacy })
            XCTAssertTrue(SettingsDestination.results(query).contains { $0.page == .sync })
        }
        XCTAssertEqual(SettingsDestination.results("выход").first?.row, L10n.tr("Выйти из Google"))
        XCTAssertTrue(SettingsDestination.results("уведомления").isEmpty)
        let reset = SettingsDestination.results("сброс")
        XCTAssertTrue(reset.contains { $0.page == .mouse && $0.row == L10n.tr("По умолчанию") })
        XCTAssertTrue(reset.allSatisfy { $0.page == .mouse || $0.row == L10n.tr("Сбросить разрешение только Lenta") })
    }

    @MainActor func testCornerValuesRevealTheirControls() {
        for corner in HotCorner.allCases where corner != .off {
            XCTAssertEqual(SettingsDestination.results(corner.title).first?.row,
                           L10n.tr("Открывать панель из угла экрана"), corner.title)
        }
        for delay in HotCorner.delays {
            let query = L10n.tr("{0} мс", arguments: [String(delay)])
            XCTAssertEqual(SettingsDestination.results(query).first?.row, L10n.tr("Задержка"), query)
        }
        XCTAssertEqual(SettingsDestination.results("option").first?.row, L10n.tr("Только с клавишей ⌥"))
    }

    @MainActor func testPastedDocumentDoesNotEnterSettingsSearch() {
        let search = SettingsDestination.Search()
        XCTAssertTrue(search.results(String(repeating: "а ", count: 100_000), manualOrder: true).isEmpty)
        XCTAssertEqual(search.results("горячий угол", manualOrder: true).first?.row,
                       L10n.tr("Открывать панель из угла экрана"))
    }

    @MainActor func testEverydayPhrasesFindTheOwningControl() {
        for (alias, label) in [("горячий угол", "Открывать панель из угла экрана"),
                               ("скорость мыши", "Скорость колеса"),
                               ("сколько хранить", "Хранить историю"),
                               ("запуск при включении", "Запускать Lenta при входе в систему")] {
            for query in [alias, L10n.tr(alias)] {
                XCTAssertEqual(SettingsDestination.results(query).first?.row, L10n.tr(label), query)
            }
        }
        XCTAssertTrue(SettingsDestination.results(L10n.tr("Повторить")).contains {
            $0.page == .sync && $0.row == L10n.tr("Синхронизировать сейчас")
        })
        XCTAssertEqual(SettingsDestination.results(L10n.tr("облако")).first?.page, .sync)
        XCTAssertEqual(SettingsDestination.results(L10n.tr("не копировать из приложения")).first?.page, .privacy)
        XCTAssertEqual(SettingsDestination.results(L10n.tr("Хранилище устройств")).first?.page, .data)
        XCTAssertEqual(SettingsDestination.results(L10n.tr("Устройства Ленты")).first?.page, .sync)
        XCTAssertEqual(SettingsDestination.results("отключить Google").first?.row, L10n.tr("Выйти из Google"))
        let updates = SettingsDestination.results(L10n.tr("Проверять автоматически")).first
        XCTAssertEqual(updates?.context, L10n.tr("Обновления"))
    }

    @MainActor func testSpotlightScopeChoicesRevealTheScopeControl() {
        for key in ["Этот Mac", "Избранное", "Все устройства"] {
            let results = SettingsDestination.results(L10n.tr(key)).filter {
                $0.page == .privacy && $0.heading == L10n.tr("Поиск Spotlight")
            }
            XCTAssertEqual(results.map(\.label), [L10n.tr(key)])
            XCTAssertEqual(results.compactMap(\.row), [L10n.tr("Область индексации")])
        }
    }

    @MainActor func testQueueAliasesRevealTheGlobalShortcut() {
        let title = L10n.tr("Вставить следующее из очереди")
        XCTAssertEqual(ShortcutAction.queueNext.title, title)
        for query in ["Начать с последней карточки", "Start with the Last Card", L10n.tr("Начать с последней карточки"),
                      "очередь", "очереди", "по одной", "queue", L10n.tr("Вставлять по одной")] {
            let hits = SettingsDestination.results(query).filter { $0.page == .keyboard }
            XCTAssertEqual(hits.map(\.label), [title], query)
            XCTAssertEqual(hits.first?.row, title, query)
            XCTAssertEqual(hits.first?.heading, L10n.tr("В любом приложении"), query)
        }
    }

    @MainActor func testDictationSearchRevealsTheRelevantSetting() {
        let cases = [
            ("Клавиши диктовки", ["F5", "⌃⌥D", "микрофон", L10n.tr("Микрофон")]),
            ("Распознавать речь на этом Mac", ["голосовой ввод", "распознавание речи", "voice typing"]),
            ("Язык диктовки", ["язык распознавания", "dictation language"])
        ]
        for (row, queries) in cases {
            for query in queries {
                let hits = SettingsDestination.results(query).filter { $0.heading == L10n.tr("Диктовка") }
                #if LENTA_DICTATION
                XCTAssertEqual(hits.map(\.row), [L10n.tr(row)], query)
                #else
                XCTAssertTrue(hits.isEmpty, query)
                #endif
            }
        }
    }

    @MainActor func testRowTargetsAndBroadSearch() throws {
        let plain = SettingsDestination.results("  обычным   текстом  ")
        XCTAssertEqual(plain.map(\.label), [ShortcutAction.plainPaste.title, ShortcutAction.plainSlots.title])
        XCTAssertEqual(plain.compactMap(\.row), plain.map(\.label))
        XCTAssertEqual(Set(plain.map(\.id)).count, 2)
        let keyboard = SettingsDestination.results(L10n.tr("Клавиши")).filter { $0.page == .keyboard }
        #if LENTA_DICTATION
        XCTAssertEqual(keyboard.count, 3)
        XCTAssertEqual(Set(keyboard.map(\.heading)), Set(["В любом приложении", "В открытой ленте", "Диктовка"].map { L10n.tr($0) }))
        for query in ["микрофон", "dictation", "F5"] {
            XCTAssertTrue(SettingsDestination.results(query).contains { $0.page == .keyboard && $0.heading == L10n.tr("Диктовка") })
        }
        #else
        XCTAssertEqual(keyboard.count, 2)
        #endif
        XCTAssertTrue(keyboard.allSatisfy { $0.row == nil })
        let titles: [(PreferencesView.Page, String)] = [
            (.general, "Язык интерфейса"), (.sync, "Синхронизировать настройки"),
            (.privacy, "Находить текст внутри изображений"), (.privacy, "Показывать историю в Spotlight"),
            (.privacy, "Область индексации"), (.mouse, "Скорость колеса"),
            (.keyboard, "Слот 1–9 обычным текстом"), (.data, "Хранить историю"),
            (.updates, "Проверять автоматически")
        ]
        for (page, key) in titles {
            let label = L10n.tr(key)
            XCTAssertTrue(SettingsDestination.results(label).contains { $0.page == page && $0.row == label }, key)
        }
        let backups = SettingsDestination.results(L10n.tr("Копии на Google Drive…"))
        XCTAssertEqual(Set(backups.compactMap(\.rowID)).count, 2)
        XCTAssertEqual(SettingsDestination.results(L10n.tr("Неделю")).first?.row, L10n.tr("Хранить историю"))
    }

    private struct FindFixture: View {
        @State var query: String
        @FocusState private var focused: Bool
        let permission: PastePermission
        var resolve: (SettingsDestination) -> SettingsDestination? = { $0 }
        let reveal: (SettingsDestination) -> Void

        var body: some View {
            VStack {
                SettingsFindField(query: $query, focused: $focused, manualOrder: true,
                                  permission: permission, resolve: resolve, icon: { _ in "keyboard" }, reveal: reveal)
            }.onAppear { focused = true }
        }
    }

    @MainActor func testOpenSearchTracksPermissionChangesWithoutTyping() async throws {
        _ = NSApplication.shared
        var trusted = true
        let permission = PastePermission(scoped: false, accessibility: { trusted }, preflight: { false })
        trusted = false // The snapshot predates opening the search.
        let query = L10n.tr("Разрешить автовставку…")
        var visible: Bool?
        let fixture = FindFixture(query: query, permission: permission, resolve: { item in
            guard item.page == .general, item.row == query else { return item }
            let show = PreferencesView.isPermissionActionVisible(item, permission: permission,
                                                                 mouseEnabled: false, scoped: false)
            visible = show
            return show ? item : nil
        }, reveal: { _ in })
        let host = NSHostingView(rootView: fixture)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.display()
        defer { window.orderOut(nil) }
        try await waitForSettingsLayout(in: host) { visible == true }
        trusted = true
        permission.refresh()
        try await waitForSettingsLayout(in: host) { visible == false }
        trusted = false
        permission.refresh()
        try await waitForSettingsLayout(in: host) { visible == true }
    }

    @MainActor func testReturnRevealsSelectedRowEvenWhenBothResultsFit() async throws {
        _ = NSApplication.shared
        let query = L10n.language == .en ? "plain text" : "обычным текстом"
        let results = SettingsDestination.results(query)
        XCTAssertGreaterThanOrEqual(results.count, 2)
        let expected = try XCTUnwrap(results.dropFirst().first?.rowID)
        var revealed: SettingsDestination.Row?
        let permission = PastePermission(scoped: false, accessibility: { false }, preflight: { false })
        let host = NSHostingView(rootView: FindFixture(query: query, permission: permission, reveal: { revealed = $0.rowID }))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.display()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        let arrow = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.function, .numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{f701}",
            charactersIgnoringModifiers: "\u{f701}", isARepeat: false, keyCode: 125))
        window.sendEvent(arrow)
        try await Task.sleep(for: .milliseconds(120))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitForSettingsLayout(in: host) { revealed != nil }
        XCTAssertEqual(revealed, expected)
    }

    @MainActor func testArrowAndReturnRevealShortcutWithoutRecording() async throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "settings-rows", updateChannelEnabled: false)
        let original = model.shortcuts.custom
        let previews = ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1"
        for dark in [false, true] {
            let view = PreferencesView(model: model, auth: model.auth, page: .mouse)
            let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 500),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(150))
            func key(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
                try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            }
            XCTAssertTrue(window.performKeyEquivalent(with: try key("f", 3, .command)))
            try await Task.sleep(for: .milliseconds(120))
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
            editor.insertText(L10n.language == .en ? "plain text" : "обычным текстом",
                              replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(150))
            window.sendEvent(try key("\u{f701}", 125, [.function, .numericPad]))
            if !dark { window.sendEvent(try key("\u{f700}", 126, [.function, .numericPad])) }
            try await Task.sleep(for: .milliseconds(120))
            let name = dark ? "settings-row-slots" : "settings-row-paste"
            if previews { try captureSettingsPreview(host, name: name + "-search") }
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            func children(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(children) }
            let expected = model.shortcuts.binding(dark ? .plainSlots : .plainPaste)
            try await waitForSettingsLayout(in: host) {
                children(host).compactMap { $0 as? RecorderButton }.contains { button in
                    button.value == expected && button.visibleRect.contains(NSPoint(x: button.bounds.midX, y: button.bounds.midY))
                }
            }
            let buttons = children(host).compactMap { $0 as? RecorderButton }
            let button = try XCTUnwrap(buttons.first { $0.value == expected })
            XCTAssertTrue(button.visibleRect.contains(NSPoint(x: button.bounds.midX, y: button.bounds.midY)))
            XCTAssertFalse(buttons.contains(where: \.recording))
            XCTAssertEqual(model.shortcuts.custom, original)
            if previews { try captureSettingsPreview(host, name: name) }
        }
    }

    @MainActor func testFindSettingAndJumpToDifferentPage() async throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: home) }
        let model = AppModel(testDirectory: home, pasteboard: board, deviceID: "settings", updateChannelEnabled: false)
        let view = PreferencesView(model: model, auth: model.auth, page: .mouse)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        try await Task.sleep(for: .milliseconds(120))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText(L10n.language == .ru ? "язык" : "language", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(160))
        if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
            try captureSettingsPreview(host, name: "settings-search")
        }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        func children(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(children) }
        try await waitForSettingsLayout(in: host) {
            children(host).compactMap { $0 as? NSScrollView }.contains {
                $0.identifier?.rawValue == "lenta.settings.content" && $0.contentView.bounds.origin.y > 100
            }
        }
        let scroll = try XCTUnwrap(children(host).compactMap { $0 as? NSScrollView }
            .first { $0.identifier?.rawValue == "lenta.settings.content" })
        XCTAssertGreaterThan(scroll.contentView.bounds.origin.y, 100)
        if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
            try captureSettingsPreview(host, name: "settings-jump")
        }
        let speed = model.mouse.speed
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        try await Task.sleep(for: .milliseconds(120))
        let search = try XCTUnwrap(window.firstResponder as? NSTextView)
        search.insertText(L10n.tr("скорость мыши"), replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(160))
        search.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await waitForSettingsLayout(in: host) {
            children(host).compactMap { $0 as? NSScrollView }.contains {
                $0.identifier?.rawValue == "lenta.settings.content" && $0 !== scroll && $0.contentView.bounds.origin.y > 0
            }
        }
        XCTAssertFalse(children(host).contains { $0 === scroll })
        XCTAssertEqual(model.mouse.speed, speed)
        if ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1" {
            try captureSettingsPreview(host, name: "settings-mouse-speed")
        }
    }

    @MainActor private func waitForSettingsLayout(in host: NSView, file: StaticString = #filePath,
                                                  line: UInt = #line, _ ready: () -> Bool) async throws {
        // A page switch replaces the scroll view. Its identifier is applied on
        // a later main-queue turn, after SwiftUI has attached the new document.
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            host.layoutSubtreeIfNeeded()
            if ready() { return }
            try await Task.sleep(for: .milliseconds(30))
        } while ContinuousClock.now < deadline
        XCTAssertTrue(ready(), "Settings did not scroll to the requested row in time", file: file, line: line)
    }
}
