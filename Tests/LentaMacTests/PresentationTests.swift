import XCTest
import AppKit
import SwiftUI
import LentaCore
@testable import Lenta

final class PresentationTests: XCTestCase {
    @MainActor func testResetPanelSizeRestoresDefaultAndAppliesItImmediately() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let old = UserDefaults.standard.object(forKey: "panelPercent")
        defer { try? FileManager.default.removeItem(at: root); UserDefaults.standard.set(old, forKey: "panelPercent") }
        let model = AppModel(testDirectory: root); model.panelPercent = 50
        var applied = 0; model.panelSizeChanged = { applied += 1 }
        model.resetPanelSize(visibleHeight: 900)
        XCTAssertEqual(model.panelHeightFraction * 900, 313, accuracy: 0.01)
        XCTAssertEqual(applied, 1)
        XCTAssertEqual(UserDefaults.standard.double(forKey: "panelPercent"), model.panelPercent)
    }

    @MainActor func testSidebarUpdateStateNeverLabelsAnErrorAsCurrent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let version = try MediaBuild.load().version
        let model = AppModel(testDirectory: root, testVersion: version)
        let updates = AppUpdateService(installedVersion: version)
        XCTAssertEqual(SidebarUpdateBadge(updates: updates).text, L10n.tr("Проверить"))
        updates.stage = "current"; XCTAssertEqual(SidebarUpdateBadge(updates: updates).text, L10n.tr("Актуальна")); XCTAssertEqual(SidebarUpdateBadge(updates: updates).symbol,"checkmark.circle.fill"); XCTAssertEqual(SidebarUpdateBadge(updates: updates).color,.green)
        updates.stage = "available"; updates.offeredVersion = "99.0.0"; XCTAssertEqual(SidebarUpdateBadge(updates: updates).symbol,"arrow.down.circle.fill"); XCTAssertEqual(SidebarUpdateBadge(updates: updates).color,.orange)
        XCTAssertEqual(SidebarUpdateBadge(updates: updates).text, L10n.tr("Обновить"))
        updates.stage = "error"; XCTAssertEqual(SidebarUpdateBadge(updates: updates).text, L10n.tr("Повторить")); XCTAssertNotEqual(SidebarUpdateBadge(updates: updates).symbol,"checkmark.circle.fill"); XCTAssertEqual(SidebarUpdateBadge(updates: updates).color,.orange)
        updates.stage = "ready"; XCTAssertEqual(SidebarUpdateBadge(updates: updates).text, L10n.tr("Установить"))
        model.auth.connected = true; model.lastSyncedAt = Date(timeIntervalSince1970: 1794772620)
        let host = NSHostingView(rootView: SidebarStatusView(model: model, updates: updates, settings: {}, connect: {}, showUpdates: {}).background(Color(nsColor: .windowBackgroundColor))); host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 156, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host; window.appearance = NSAppearance(named: .aqua); window.orderFront(nil); defer { window.orderOut(nil) }
        for (stage, name) in [("available", "update-available"), ("current", "current")] {
            updates.updateReply = stage == "available" ? { _ in } : nil
            updates.stage = stage
            try await Task.sleep(nanoseconds: 120_000_000); host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
            try save(bitmap, name: "sidebar-status-" + name)
        }
    }

    @MainActor func testRightClickSelectsCollectionBeforeItsMenu() async throws {
        guard InteractiveTestScreen.require() != nil else { return }
        _ = NSApplication.shared; _ = NSApp.setActivationPolicy(.accessory)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); pasteboard.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: pasteboard, deviceID: "context-menu-ui")
        let id = UUID(), oldSidebar = model.sidebarCollapsed, collection = "Тест"
        defer { model.sidebarCollapsed = oldSidebar }
        model.sidebarCollapsed = false
        guard model.change(.insert(ClipContent(kind: .text, text: "Target collection", source: "Test",
            deviceName: "Mac", fingerprint: id.uuidString)), clip: id),
              model.change(.collection(collection), clip: id) else {
            XCTFail("Unable to write the collection fixture: \(model.error ?? "unknown error")")
            return
        }
        XCTAssertEqual(model.records(in: collection).map(\.id), [id])
        model.section = "История"
        model.selected = nil

        let host = NSHostingView(rootView: ClipboardView(model: model, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {})); host.sizingOptions = []
        let window = ClipboardPanel(contentRect: NSRect(x: 100, y: 100, width: 1100, height: 313), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isFloatingPanel = true; window.level = .floating; window.contentView = host
        window.makeKeyAndOrderFront(nil); window.orderFrontRegardless(); NSApp.activate(ignoringOtherApps: true)
        defer { window.orderOut(nil) }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        var target: ClipDropView?
        let clock = ContinuousClock()
        let layoutDeadline = clock.now + .seconds(3)
        repeat {
            host.layoutSubtreeIfNeeded()
            if window.isKeyWindow {
                target = descendants(host).compactMap { $0 as? ClipDropView }.first {
                    $0.collectionName == collection && $0.window === window && !$0.bounds.isEmpty
                }
            }
            if target == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        } while target == nil && clock.now < layoutDeadline
        let row = try XCTUnwrap(target, "The collection row must be laid out in the key panel before input")
        let rect = window.convertToScreen(row.convert(row.bounds, to: nil))
        let primaryScreen = try XCTUnwrap(NSScreen.screens.first)
        let point = CGPoint(x: rect.midX, y: primaryScreen.frame.maxY - rect.midY)
        let probe = CollectionMenuProbe(model: model)
        let notifications = NotificationCenter.default
        notifications.addObserver(probe, selector: #selector(CollectionMenuProbe.menuDidBeginTracking(_:)),
                                  name: NSMenu.didBeginTrackingNotification, object: nil)
        defer { notifications.removeObserver(probe) }

        let eventSource = CGEventSource(stateID: .combinedSessionState)
        let events = try [CGEventType.mouseMoved, .rightMouseDown, .rightMouseUp].map { type in
            let event = try XCTUnwrap(CGEvent(mouseEventSource: eventSource, mouseType: type,
                mouseCursorPosition: point, mouseButton: .right))
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            return event
        }
        func canPostToRow() async throws -> Bool {
            // AppKit may make a panel key before WindowServer finishes ordering it.
            // Wait for this specific row, and never post to a window covering it.
            let limit = clock.now + .seconds(2)
            let center = NSPoint(x: rect.midX, y: rect.midY)
            repeat {
                guard InteractiveTestScreen.require() != nil else { return false }
                if window.isKeyWindow, row.window === window,
                   window.convertToScreen(row.convert(row.visibleRect, to: nil)).contains(center),
                   NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == window.windowNumber {
                    return true
                }
                try await Task.sleep(for: .milliseconds(25))
            } while clock.now < limit
            XCTFail("The collection row must remain in the foreground before input")
            return false
        }
        guard try await canPostToRow() else { return }
        events[0].post(tap: .cgSessionEventTap)
        try await Task.sleep(nanoseconds: 120_000_000)
        guard try await canPostToRow() else { return }
        events[1].post(tap: .cgSessionEventTap)
        events[2].post(tap: .cgSessionEventTap)
        let deadline = clock.now + .seconds(3)
        while probe.opening == nil && clock.now < deadline {
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(model.section, collection, "The collection row must receive the right click")
        XCTAssertEqual(model.selected, id)
        let opening = try XCTUnwrap(probe.opening, "AppKit did not start tracking the collection context menu")
        XCTAssertTrue(opening.isCollectionMenu, "The right click opened a different menu")
        XCTAssertEqual(opening.section, collection, "The collection must be selected when its menu opens")
        XCTAssertEqual(opening.selected, id, "The first card must be selected when its menu opens")
    }

    @MainActor func testCollectionDragCarriesTheNamedColoredRow() throws {
        let view = ClipDropView(frame: NSRect(x: 0, y: 0, width: 156, height: 30))
        view.collectionName = "Рабочее"; view.collectionColor = .systemPink; view.collectionCount = 12
        let image = view.collectionDragImage()
        XCTAssertEqual(image.size, NSSize(width: 156, height: 30)); XCTAssertFalse(image.isTemplate)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        try save(bitmap, name: "collection-drag-row")
        var colored = 0, text = 0
        for y in 5..<25 { for x in 8..<148 {
            let c = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
            if c.redComponent > 0.6 && c.redComponent > c.greenComponent * 1.5 { colored += 1 }
            if x > 36 && x < 120 && c.redComponent < 0.3 && c.greenComponent < 0.3 && c.blueComponent < 0.3 { text += 1 }
        } }
        XCTAssertGreaterThan(colored, 20); XCTAssertGreaterThan(text, 20)
    }

    @MainActor func testPreviewFitsAllFourCornersOfPortraitAndLandscapePhotos() async throws {
        func hasRaster(_ view: NSView) -> Bool {
            if let fitted = view as? FittedPreviewImageView { return fitted.imageView.image != nil }
            return view.subviews.contains(where: hasRaster)
        }
        for (name, size) in [("portrait", NSSize(width: 1000, height: 3000)), ("landscape", NSSize(width: 3200, height: 800))] {
            let image = NSImage(size: size); image.lockFocus()
            NSColor.gray.setFill(); NSRect(origin: .zero, size: size).fill()
            let mark: CGFloat = 160
            for (rect, color) in [(NSRect(x: 0, y: 0, width: mark, height: mark), NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)),
                (NSRect(x: size.width-mark, y: 0, width: mark, height: mark), NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)),
                (NSRect(x: 0, y: size.height-mark, width: mark, height: mark), NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)),
                (NSRect(x: size.width-mark, y: size.height-mark, width: mark, height: mark), NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1))] { color.setFill(); rect.fill() }
            image.unlockFocus()
            let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
            let content = ClipContent(kind: .image, text: name, source: "Test", deviceName: "Mac", fingerprint: name, representations: ["public.png": png])
            let host = NSHostingView(rootView: ClipPreviewView(content: content, copy: {}, close: {}, fullscreen: {})); host.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 420), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.contentView = host; window.appearance = NSAppearance(named: .aqua); window.orderFront(nil)
            defer { window.orderOut(nil) }
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while !hasRaster(host), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
                host.layoutSubtreeIfNeeded()
            }
            XCTAssertTrue(hasRaster(host), "The decoded preview must be available before capture")
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
            try save(bitmap, name: "quick-preview-" + name)
            var corners = [Int](repeating: 0, count: 4)
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 3) { for x in stride(from: 0, to: bitmap.pixelsWide, by: 3) {
                guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
                // macOS color management can mix channels when it captures a window.
                // Identify the four fixture colors by hue, preserving the neutral background.
                let margin: CGFloat = 0.30
                if r - max(g, b) > margin { corners[0] += 1 }
                if g - max(r, b) > margin { corners[1] += 1 }
                if b - max(r, g) > margin { corners[2] += 1 }
                if min(r, g) - b > margin && abs(r - g) < 0.20 { corners[3] += 1 }
            } }
            XCTAssertTrue(corners.allSatisfy { $0 > 10 }, "All original corners must be visible in \(name): \(corners)")
        }
    }

    @MainActor func testBrandPositionDoesNotChangeWhenSidebarCollapses() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root); let previous = model.sidebarCollapsed
        defer { model.sidebarCollapsed = previous }
        model.sidebarCollapsed = false
        let host = NSHostingView(rootView: ClipboardView(model: model, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {})); host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 313), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host; window.orderFront(nil); defer { window.orderOut(nil) }
        func descendants(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(descendants) }
        try await Task.sleep(nanoseconds: 150_000_000); host.layoutSubtreeIfNeeded()
        let brand = try XCTUnwrap(descendants(host).compactMap { $0 as? BrandImageView }.first)
        let frame = brand.convert(brand.bounds, to: host)
        model.sidebarCollapsed = true
        try await Task.sleep(nanoseconds: 250_000_000); host.layoutSubtreeIfNeeded()
        let after = try XCTUnwrap(descendants(host).compactMap { $0 as? BrandImageView }.first)
        XCTAssertTrue(brand === after, "One persistent brand view must survive collapse")
        XCTAssertEqual(after.convert(after.bounds, to: host).origin.x, frame.origin.x, accuracy: 0.5)
        XCTAssertEqual(after.convert(after.bounds, to: host).origin.y, frame.origin.y, accuracy: 0.5)
    }
    @MainActor private func save(_ bitmap: NSBitmapImageRep, name: String) throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/qa")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(name + ".png"))
    }
}

@MainActor private final class CollectionMenuProbe: NSObject {
    private let model: AppModel
    private weak var trackedMenu: NSMenu?
    private(set) var opening: (isCollectionMenu: Bool, section: String, selected: UUID?)?

    init(model: AppModel) { self.model = model }

    @objc func menuDidBeginTracking(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu, opening == nil else { return }
        opening = (menu.items.contains { $0.title == L10n.tr("Удалить коллекцию…") }, model.section, model.selected)
        // Cancel after AppKit has entered its tracking loop.
        trackedMenu = menu
        RunLoop.main.perform(inModes: [.eventTracking, .default]) { [weak self] in
            MainActor.assumeIsolated { self?.trackedMenu?.cancelTrackingWithoutAnimation() }
        }
    }
}
