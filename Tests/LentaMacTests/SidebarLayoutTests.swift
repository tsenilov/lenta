import XCTest
import AppKit
import SwiftUI
import LentaCore
@testable import Lenta

final class SidebarLayoutTests: XCTestCase {
    private var expectedScrollerStyle: NSScroller.Style {
        UserDefaults.standard.string(forKey: "AppleShowScrollBars") == "Always" ? .legacy : .overlay
    }

    func testReduceMotionDisablesSelectionReorderingAndSidebarAnimations() {
        for action in ShelfMotion.allCases {
            XCTAssertNil(action.animation(reduceMotion: true), "\(action)")
        }
        XCTAssertEqual(ShelfMotion.selection.animation(reduceMotion: false), .easeOut(duration: 0.18))
        XCTAssertEqual(ShelfMotion.insertion.animation(reduceMotion: false), .easeOut(duration: 0.12))
        XCTAssertEqual(ShelfMotion.sidebar.animation(reduceMotion: false), .easeInOut(duration: 0.16))
    }

    @MainActor func testAllDestinationsShareOneTransparentNativeScroller() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let saved = ["sidebar.collapsed", "sidebar.width", "panelPercent", "recordingEnabled",
                     "mouse.enabled", "mouse.reverse", "mouse.smooth", "mouse.response", "mouse.speed",
                     "mouse.minimumStep", "mouse.excluded", "mouse.tuningVersion"].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); pasteboard.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: pasteboard, deviceID: "sidebar-layout",
                             testVersion: try MediaBuild.load().version)
        model.sidebarCollapsed = false; model.setSidebarWidth(230)
        for index in 1...18 {
            try model.createCollection(String(format: "%02d ", index) + (L10n.language == .ru ? "Коллекция с длинным названием" : "Collection with a long name"), select: false)
        }
        model.section = "Избранное"
        model.updates.stage = "current"
        let host = NSHostingView(rootView: ClipboardView(model: model, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {}))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 313), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host; window.orderFront(nil)
        defer { window.orderOut(nil) }
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for compact in [false, true] {
                model.sidebarCollapsed = compact
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(2)
                var scrolls: [NSScrollView] = []
                var destinations: [ClipDropView] = []
                repeat {
                    try await Task.sleep(for: .milliseconds(30))
                    host.layoutSubtreeIfNeeded()
                    let views = descendants(host)
                    scrolls = views.compactMap { $0 as? NSScrollView }.filter { $0.identifier?.rawValue == "lenta.sidebar.navigation" }
                    destinations = views.compactMap { $0 as? ClipDropView }
                    // Both layouts are present during the SwiftUI transition.
                    if scrolls.count == 1, let scroll = scrolls.first,
                       scroll.frame.width > 0, (scroll.frame.width < 100) == compact,
                       destinations.count == 20, destinations.allSatisfy({ $0.enclosingScrollView === scroll }) { break }
                } while clock.now < deadline
                let state = "dark=\(dark), compact=\(compact)"
                XCTAssertEqual(scrolls.count, 1, state)
                let scroll = try XCTUnwrap(scrolls.first, state)
                XCTAssertGreaterThan(scroll.frame.width, 0, state)
                XCTAssertEqual(scroll.frame.width < 100, compact, state)
                XCTAssertEqual(destinations.count, 20, "History, favorites and all collections must stay in the same document")
                XCTAssertTrue(destinations.allSatisfy { $0.enclosingScrollView === scroll }, "History/favorites must scroll together with the other destinations")
                XCTAssertEqual(scroll.scrollerStyle, expectedScrollerStyle)
                XCTAssertFalse(scroll.drawsBackground)
                XCTAssertFalse(scroll.contentView.drawsBackground)
                XCTAssertGreaterThan(scroll.documentView?.bounds.height ?? 0, scroll.contentView.bounds.height)
                XCTAssertLessThan(scroll.frame.height, host.bounds.height - 70, "The fixed footer remains outside the navigation scroll view")
                let name = (compact ? "compact" : "expanded") + (dark ? "-dark" : "-light")
                try captureSettingsPreview(host, name: "sidebar-" + name + "-top")
                var proposed = scroll.contentView.bounds
                proposed.origin.y += 10000
                scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(proposed).origin)
                scroll.reflectScrolledClipView(scroll.contentView)
                scroll.flashScrollers()
                try await Task.sleep(nanoseconds: 100_000_000)
                XCTAssertGreaterThan(scroll.contentView.bounds.origin.y, 0, "The last collection is reachable")
                try captureSettingsPreview(host, name: "sidebar-" + name + "-bottom")
                if !compact { try captureSettingsPreview(host, name: "sidebar-live-" + name) }
            }
        }
    }

    @MainActor func testCardShelfUsesNativeHorizontalScrollerWithoutCoveringCards() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let saved = ["sidebar.collapsed", "sidebar.width", "panelPercent", "recordingEnabled",
                     "mouse.enabled", "mouse.reverse", "mouse.smooth", "mouse.response", "mouse.speed",
                     "mouse.minimumStep", "mouse.excluded", "mouse.tuningVersion"].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); pasteboard.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: pasteboard, deviceID: "horizontal-layout",
                             testVersion: try MediaBuild.load().version)
        model.sidebarCollapsed = false; model.setSidebarWidth(218); model.paused = false
        for index in 1...14 {
            let id = UUID()
            model.change(.insert(ClipContent(kind: .text, text: "Card \(index)\nSynthetic content for horizontal scrolling.", source: "Fixture", deviceName: "QA Mac", fingerprint: id.uuidString)), clip: id)
        }
        let host = NSHostingView(rootView: ClipboardView(model: model, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {}))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 313), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host; window.orderFront(nil)
        defer { window.orderOut(nil) }
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            try await Task.sleep(nanoseconds: 300_000_000); host.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first { $0.hasHorizontalScroller })
            XCTAssertEqual(scroll.scrollerStyle, expectedScrollerStyle)
            XCTAssertFalse(scroll.drawsBackground); XCTAssertFalse(scroll.contentView.drawsBackground)
            let scroller = try XCTUnwrap(scroll.horizontalScroller)
            XCTAssertTrue(type(of: scroller) == NSScroller.self, "Use AppKit's own overlay rendering and hit testing")
            XCTAssertNotNil(scroller.target); XCTAssertNotNil(scroller.action)
            let cards = descendants(host).compactMap { $0 as? ClipDropView }.filter { !$0.subviews.isEmpty }
            XCTAssertFalse(cards.isEmpty)
            let bottom = scroller.convert(scroller.bounds, to: host).minY
            for card in cards {
                let rect = card.convert(card.bounds, to: host)
                XCTAssertLessThanOrEqual(rect.maxY, bottom + 1, "The horizontal indicator has its own lane below the cards")
            }
            var proposed = scroll.contentView.bounds; proposed.origin.x = 350
            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(proposed).origin)
            scroll.reflectScrolledClipView(scroll.contentView); scroll.flashScrollers()
            try await Task.sleep(nanoseconds: 100_000_000)
            XCTAssertGreaterThan(scroll.contentView.bounds.origin.x, 0)
            try captureSettingsPreview(host, name: dark ? "cards-dark" : "cards-light")
        }
    }

    @MainActor func testToolbarMenusKeepTheirIconsSeparateInNarrowLayouts() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); pasteboard.releaseGlobally() }
        let defaults = UserDefaults.standard
        let saved = ["sidebar.collapsed", "sidebar.width", "panelPercent"].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        let model = AppModel(testDirectory: root, pasteboard: pasteboard, deviceID: "toolbar-layout",
                             testVersion: try MediaBuild.load().version)
        model.setSidebarWidth(320)
        for index in 1...12 {
            let id = UUID()
            model.change(.insert(ClipContent(kind: .text, text: "Toolbar fixture \(index)", source: "Synthetic app", deviceName: "QA Mac", fingerprint: id.uuidString)), clip: id)
        }
        let host = NSHostingView(rootView: ClipboardView(model: model, paste: { _,_ in }, settings: {}, connectMac: {}, synchronize: {}))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 992, height: 313), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host; window.orderFront(nil)
        defer { window.orderOut(nil) }
        for dark in [false, true] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for width in [992, 1200] {
                window.setContentSize(NSSize(width: width, height: 313))
                for compact in [false, true] {
                    model.sidebarCollapsed = compact
                    model.filter.type = compact ? .text : .all
                    try await Task.sleep(for: .milliseconds(250))
                    host.layoutSubtreeIfNeeded()
                    XCTAssertEqual(host.bounds.width, CGFloat(width), accuracy: 1, "The toolbar must not force the window wider")
                    let name = "toolbar-\(width)" + (compact ? "-compact" : "-expanded") + (dark ? "-dark" : "")
                    try captureSettingsPreview(host, name: name)
                }
            }
        }
    }

    @MainActor func testToolbarKeyboardHelpShowsCurrentShortcutsWithoutRunningActions() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        let suite = "org.lenta.test.keyboard-help." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }
        let model = AppModel(testDirectory: root, pasteboard: pasteboard, deviceID: "keyboard-help",
                             testVersion: try MediaBuild.load().version, settingsDefaults: defaults)
        let previewKey = KeyBinding(code: 35, modifiers: NSEvent.ModifierFlags.option.rawValue, key: "P")
        try model.shortcuts.set(previewKey, for: .preview)
        var invokedAction = false
        let view = ClipboardView(model: model, paste: { _, _ in invokedAction = true }, settings: {}, connectMac: {},
                                 synchronize: { invokedAction = true })
        let host = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        host.sizingOptions = []
        let panel = ClipboardPanel(contentRect: NSRect(x: 0, y: 0, width: 992, height: 313),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.orderFront(nil)
        defer { panel.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        let help = try XCTUnwrap(accessibilityNodes(from: host).first {
            accessibilityString($0, "accessibilityIdentifier") == "lenta.toolbar.shortcuts"
        })
        XCTAssertTrue(help.responds(to: #selector(NSAccessibilityButton.accessibilityPerformPress)))
        XCTAssertTrue((help as AnyObject).accessibilityPerformPress())

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        repeat {
            try await Task.sleep(for: .milliseconds(50))
            for window in NSApp.windows where window.isVisible && window !== panel {
                guard let content = window.contentView else { continue }
                let labels = accessibilityNodes(from: content).flatMap { node in
                    ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { accessibilityString(node, $0) }
                }
                if labels.contains(where: { $0.contains(ShortcutAction.preview.title) }),
                   labels.contains(where: { $0.contains(previewKey.title) }) {
                    XCTAssertFalse(invokedAction)
                    try captureSettingsPreview(content, name: "toolbar-shortcuts")
                    return
                }
            }
        } while clock.now < deadline
        XCTFail("The shortcuts popover must announce the configured preview binding")
    }

    @MainActor private func accessibilityNodes(from view: NSView) -> [NSObject] {
        var pending: [NSObject] = [view]
        var visited = Set<ObjectIdentifier>()
        var nodes: [NSObject] = []
        while let node = pending.popLast(), nodes.count < 1500 {
            guard visited.insert(ObjectIdentifier(node)).inserted else { continue }
            nodes.append(node)
            let selector = NSSelectorFromString("accessibilityChildren")
            if node.responds(to: selector) {
                pending += node.perform(selector)?.takeUnretainedValue() as? [NSObject] ?? []
            }
        }
        return nodes
    }

    @MainActor private func accessibilityString(_ node: NSObject, _ selectorName: String) -> String? {
        let selector = NSSelectorFromString(selectorName)
        guard node.responds(to: selector) else { return nil }
        return node.perform(selector)?.takeUnretainedValue() as? String
    }

    @MainActor func testUpdateActionsInNarrowContentColumn() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); pasteboard.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: pasteboard, deviceID: "update-language-layout",
                             testVersion: try MediaBuild.load().version)
        model.updates.offeredVersion = "99.0.0"
        model.updates.releaseNotes = L10n.language == .ru ? "Проверка синтетического обновления." : "Synthetic update layout check."
        model.updates.updateReply = { _ in }
        model.updates.cancelUpdate = {}
        let host = NSHostingView(rootView: UpdatePreferencesView(updater: model.updates).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color(nsColor: .windowBackgroundColor)))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host; window.appearance = NSAppearance(named: .aqua); window.orderFront(nil)
        defer { window.orderOut(nil) }
        for stage in ["available", "ready", "downloading"] {
            model.updates.stage = stage
            model.updates.setDriverStatus(L10n.tr("Доступна версия {0}", arguments: ["99.0.0"]))
            model.updates.progress = stage == "downloading" ? 0.5 : nil
            model.updates.downloadedBytes = 512; model.updates.expectedBytes = 1024
            try await Task.sleep(nanoseconds: 250_000_000)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, 360, accuracy: 1)
            try captureSettingsPreview(host, name: "updates-actions-" + stage)
        }
    }

    @MainActor func testSettingsPagesKeepNativeOverlayAtSmallWindowHeight() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let saved = ["sidebar.collapsed", "sidebar.width", "panelPercent", "recordingEnabled",
                     "mouse.enabled", "mouse.reverse", "mouse.smooth", "mouse.response", "mouse.speed",
                     "mouse.minimumStep", "mouse.excluded", "mouse.tuningVersion"].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); pasteboard.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: pasteboard, deviceID: "settings-layout",
                             testVersion: try MediaBuild.load().version)
        try model.saveDeviceName("MacBook")
        XCTAssertTrue(model.excludedApps.isEmpty)
        model.mouse.excludedApps = ""
        model.lastArchiveBackup = nil
        model.lastSettingsBackup = nil
        model.sidebarCollapsed = false
        model.mouse.response = WheelTuning.response
        model.mouse.speed = WheelTuning.speed
        model.mouse.minimumStep = WheelTuning.minimumStep
        let previews = ProcessInfo.processInfo.environment["LENTA_SETTINGS_PREVIEWS"] == "1"
        if previews {
            // A saved order makes the history switch available on the General page.
            let older = UUID(), newer = UUID()
            let now = Date()
            for (id, date) in [(older, now.addingTimeInterval(-1)), (newer, now)] {
                let clip = ClipContent(kind: .text, text: id.uuidString, source: "Fixture", deviceName: "MacBook",
                                       copiedAt: date, fingerprint: id.uuidString)
                XCTAssertTrue(model.change(.insert(clip), clip: id))
            }
            XCTAssertTrue(model.moveCards([older], onto: newer))
            XCTAssertEqual(model.historyOrder, [older, newer])
            await model.waitForPendingEdits()
        }
        for page in PreferencesView.Page.allCases {
            let host = NSHostingView(rootView: PreferencesView(model: model, auth: model.auth, page: page))
            host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host; window.appearance = NSAppearance(named: .aqua); window.orderFront(nil)
            for width in [760, 560] {
                window.setContentSize(NSSize(width: width, height: 620))
                try await Task.sleep(nanoseconds: 250_000_000); host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.bounds.width, CGFloat(width), accuracy: 1, "Localized settings must stay inside the requested window width")
                let scroll = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first { $0.identifier?.rawValue == "lenta.settings.content" })
                XCTAssertEqual(scroll.scrollerStyle, expectedScrollerStyle)
                XCTAssertFalse(scroll.drawsBackground)
                XCTAssertFalse(scroll.contentView.drawsBackground)
                try captureSettingsPreview(host, name: "settings-" + String(PreferencesView.Page.allCases.firstIndex(of: page)!) + "-" + String(width))
                if previews {
                    let pageIndex = String(PreferencesView.Page.allCases.firstIndex(of: page)!)
                    let height = max(620, ceil(scroll.documentView?.bounds.height ?? 620))
                    window.setContentSize(NSSize(width: CGFloat(width), height: height))
                    try await Task.sleep(nanoseconds: 120_000_000)
                    host.layoutSubtreeIfNeeded()
                    try captureSettingsPreview(host, name: "all-" + pageIndex + "-" + String(width))
                    window.appearance = NSAppearance(named: .darkAqua)
                    try await Task.sleep(nanoseconds: 120_000_000)
                    try captureSettingsPreview(host, name: "dark-" + pageIndex + "-" + String(width))
                    if page == .general {
                        model.resetHistoryOrder()
                        try await Task.sleep(for: .milliseconds(150))
                        try captureSettingsPreview(host, name: "dark-history-newest-" + String(width))
                        model.restoreManualOrder(in: "История")
                    }
                    window.appearance = NSAppearance(named: .aqua)
                }
            }
            window.orderOut(nil)
        }
    }

    @MainActor private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
}

@MainActor func captureSettingsPreview(_ host: NSView, name: String) throws {
    let window = try XCTUnwrap(host.window)
    XCTAssertTrue(window.isVisible)
    window.displayIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/qa/sidebar")
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent(L10n.language.rawValue + "-" + name + ".png"))
}
