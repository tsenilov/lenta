import XCTest
import AppKit
import SwiftUI
import LentaCore
@testable import Lenta

// The main bundle in this process belongs to XCTest, not the packaged application.
struct MediaBuild: Decodable {
    let version: String
    let build: Int

    static func load() throws -> MediaBuild {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let bytes = try Data(contentsOf: root.appendingPathComponent("Config/Version.json"))
        let info = try JSONDecoder().decode(MediaBuild.self, from: bytes)
        XCTAssertNotNil(ReleaseVersion(info.version))
        XCTAssertGreaterThan(info.build, 0)
        return info
    }
}

/// Real native captures in independent ru/en test processes. Never uses the
/// user's clipboard, account, documents or desktop pixels.
final class LocalizedMediaTests: XCTestCase {
    @MainActor func testCaptureLocalizedNativeMedia() async throws {
        guard [.en, .ru].contains(L10n.language) else { throw XCTSkip("Marketing captures require the en or ru fixture") }
        _ = NSApplication.shared
        let language = L10n.language, english = language == .en
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults.standard
        let saved = ["sidebar.collapsed", "sidebar.width", "deviceName", "panelPercent"].map { ($0, defaults.object(forKey:$0)) }
        defer { for (key,value) in saved { defaults.set(value,forKey:key) } }
        let build = try MediaBuild.load()
        let model = AppModel(testDirectory: root, pasteboard: .withUniqueName(), deviceID: "launch-smoke-test",
                             testVersion: build.version)
        XCTAssertEqual(model.updates.currentVersion, build.version)
        model.deviceName = english ? "Personal Mac" : "Личный Mac"
        model.sidebarCollapsed = false; model.setSidebarWidth(230); model.panelPercent = 40; model.paused = false
        try model.createCollection(english ? "Ideas" : "Идеи", select:false)
        let id = UUID()
        model.change(.insert(ClipContent(kind:.text,text:english ? "Good ideas deserve a second look.\nKeep the useful bits close." : "Хорошие идеи стоит сохранить.\nВсё полезное — под рукой.",source:english ? "Notes" : "Заметки",deviceName:model.deviceName,fingerprint:"media-note")),clip:id)
        model.change(.favorite(true),clip:id)
        model.change(.insert(ClipContent(kind:.link,text:"https://example.org/design-notes",source:english ? "Browser" : "Браузер",deviceName:model.deviceName,fingerprint:"media-link")),clip:UUID())
        let image = NSImage(size:NSSize(width:420,height:280))
        image.lockFocus()
        NSColor(calibratedRed:0.97,green:0.83,blue:0.61,alpha:1).setFill(); NSRect(x:0,y:0,width:420,height:280).fill()
        NSColor(calibratedRed:0.91,green:0.44,blue:0.23,alpha:1).setFill(); NSBezierPath(ovalIn:NSRect(x:270,y:150,width:70,height:70)).fill()
        NSColor(calibratedRed:0.22,green:0.39,blue:0.39,alpha:1).setFill()
        let hill = NSBezierPath(); hill.move(to:NSPoint(x:0,y:0)); hill.line(to:NSPoint(x:0,y:100)); hill.curve(to:NSPoint(x:420,y:70),controlPoint1:NSPoint(x:140,y:220),controlPoint2:NSPoint(x:260,y:30)); hill.line(to:NSPoint(x:420,y:0)); hill.close(); hill.fill()
        image.unlockFocus()
        let png = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(image.tiffRepresentation))?.representation(using:.png,properties:[:]))
        model.change(.insert(ClipContent(kind:.image,text:english ? "Evening palette" : "Вечерняя палитра",source:english ? "Preview" : "Просмотр",deviceName:model.deviceName,fingerprint:"media-image",representations:["public.png":png])),clip:UUID())
        model.selected = id
        if let destination = ProcessInfo.processInfo.environment["LENTA_DEMO_STORAGE"] {
            let path = URL(fileURLWithPath: destination).standardizedFileURL.resolvingSymlinksInPath()
            let runner = try XCTUnwrap(ProcessInfo.processInfo.environment["RUNNER_TEMP"])
            let work = path.deletingLastPathComponent().deletingLastPathComponent()
            guard path.lastPathComponent == "smoke-storage",
                  path.deletingLastPathComponent().lastPathComponent == "demo-" + language.rawValue,
                  work.lastPathComponent.hasPrefix("lenta-release."),
                  work.deletingLastPathComponent().path == URL(fileURLWithPath: runner).standardizedFileURL.resolvingSymlinksInPath().path else {
                throw HistoryError.invalidOperation
            }
            try FileManager.default.copyItem(at: root, to: path)
        }
        let output = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("dist/qa")
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let shelf = ClipboardView(model:model,paste:{ _,_ in },settings:{},connectMac:{},synchronize:{})
        try await capture(shelf,to:output.appendingPathComponent("media-"+language.rawValue+"-panel-light.png"),size:NSSize(width:1280,height:360),dark:false)
        try await capture(shelf,to:output.appendingPathComponent("media-"+language.rawValue+"-panel-dark.png"),size:NSSize(width:1280,height:360),dark:true)
        model.sidebarCollapsed = true
        try await capture(shelf,to:output.appendingPathComponent("media-"+language.rawValue+"-panel-compact.png"),size:NSSize(width:1280,height:360),dark:false)
        model.sidebarCollapsed = false
        model.query = "example.org"
        XCTAssertEqual(model.clips.count, 1)
        try await capture(shelf, to: output.appendingPathComponent("search-" + language.rawValue + "-match.png"),
                          size: NSSize(width: 992, height: 313), dark: false)
        model.query = "no-example-93"
        XCTAssertTrue(model.clips.isEmpty)
        try await capture(shelf, to: output.appendingPathComponent("search-" + language.rawValue + "-empty.png"),
                          size: NSSize(width: 992, height: 210), dark: false)
        model.query = ""
        try await capture(PreferencesView(model:model,auth:model.auth),to:output.appendingPathComponent("media-"+language.rawValue+"-settings.png"),size:NSSize(width:760,height:860),dark:false)
        // Keep the installed demo and synthetic marketing views independent.
        let cities = english ? ["Prague → Vienna", "Berlin → Prague", "Hamburg → Berlin"] :
                               ["Прага → Вена", "Берлин → Прага", "Гамбург → Берлин"]
        for (i, city) in cities.enumerated() {
            let item = ClipContent(kind: .text, text: (english ? "Train ticket" : "Билет на поезд") + "\n" + city + "\n\n0\(i + 7):30",
                                   source: english ? "Travel" : "Поездки", deviceName: model.deviceName, fingerprint: "train-\(i)")
            XCTAssertTrue(model.change(.insert(item), clip: UUID()))
        }
        let rule = SmartCollection(name: english ? "Tickets" : "Билеты", query: english ? "ticket" : "Билет", filter: ClipFilter())
        let prefix = "media-" + language.rawValue + "-"
        let editor = SmartCollectionEditor(model: model, draft: rule)
            .frame(width: 424, height: 360).background(Color(nsColor: .windowBackgroundColor))
        try await capture(editor, to: output.appendingPathComponent(prefix + "smart-editor.png"), size: NSSize(width: 424, height: 360), dark: false)
        try model.saveRule(rule)
        XCTAssertEqual(model.clips.count, 3)
        model.query = english ? "Berlin" : "Берлин"
        XCTAssertEqual(model.clips.count, 2)
        try await capture(shelf, to: output.appendingPathComponent(prefix + "smart-search.png"), size: NSSize(width: 992, height: 313), dark: false)
        let gallery = ThemeGallery(selection: .goldenGate) { _ in }.background(Color(nsColor: .windowBackgroundColor))
        try await capture(gallery, to: output.appendingPathComponent(prefix + "themes.png"), size: NSSize(width: 326, height: 198), dark: false)
        let manifest: [String:Any] = ["language":language.rawValue,"capture":"native NSWindow / NSHostingView","synthetic_data":true,"source_state":"unreleased; requires native acceptance","english_entries":L10n.coverage(.en),"catalog_entries":L10n.translatedKeys.count,"fixture_version":model.updates.currentVersion,"fixture_build":build.build]
        try JSONSerialization.data(withJSONObject:manifest,options:[.prettyPrinted,.sortedKeys]).write(to:output.appendingPathComponent("media-"+language.rawValue+"-manifest.json"))
    }
    /// One localized shelf per guide. No account, personal history or desktop capture.
    @MainActor func testLanguageGuideShelf() async throws {
        guard ProcessInfo.processInfo.environment["LENTA_GUIDE_PREVIEW"] == "1" else { return }
        _ = NSApplication.shared
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: path) }
        let model = AppModel(testDirectory: path, pasteboard: board, deviceID: "preview",
                             testVersion: try MediaBuild.load().version)
        model.sidebarCollapsed = false
        model.setSidebarWidth(226)
        model.paused = false
        let sites = ["gallery.example.org/ideas", "guide.example.org/design", "example.org/design-notes", "studio.example.org/design"]
        for (i, site) in sites.enumerated() {
            let item = ClipContent(kind: .link, text: "https://" + site, source: "example.org",
                                   deviceName: "Demo", fingerprint: site)
            let id = UUID()
            XCTAssertTrue(model.change(.insert(item), clip: id))
            if i == 2 { XCTAssertTrue(model.change(.favorite(true), clip: id)) }
        }
        var filter = ClipFilter()
        filter.type = .links
        filter.period = .week
        try model.saveRule(SmartCollection(name: L10n.tr("Ссылки"), query: "", filter: filter))
        XCTAssertEqual(model.clips.count, 4)
        model.query = "design"
        XCTAssertEqual(model.clips.count, 3)
        let shelf = ClipboardView(model: model, paste: { _, _ in }, settings: {}, connectMac: {}, synchronize: {})
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/qa")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await capture(shelf, to: output.appendingPathComponent("guide-" + L10n.language.rawValue + ".png"),
                          size: NSSize(width: 1130, height: 330), dark: false)
    }

    @MainActor func testReviewSettings() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["LENTA_REVIEW_SETTINGS"] == "1", [.ru, .en].contains(L10n.language) else { return }
        guard let home = env["CFFIXED_USER_HOME"], !home.isEmpty,
              home != env["HOME"]
        else { throw XCTSkip("Use an isolated CFFIXED_USER_HOME for settings review") }
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let lastSeen = Date(timeIntervalSince1970: 1_767_268_800)
        let peer = SyncDevice(id: "settings-preview-peer", name: L10n.language == .en ? "Another test Mac" : "Другой тестовый Mac", lastSeen: lastSeen)
        try LocalSecretStore(directory: root.appendingPathComponent("Local"))
            .set(JSONEncoder().encode([peer]), account: "devices")
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "settings-preview",
                             testVersion: try MediaBuild.load().version)
        model.deviceName = L10n.language == .en ? "Test Mac with a long name for the storage layout" : "Тестовый Mac с длинным именем для проверки хранилища"
        model.lastSyncedAt = lastSeen
        let profiles = model.mouse.applicationProfiles
        defer { model.mouse.applicationProfiles = profiles }
        model.mouse.applicationProfiles = ["org.example.preview.application.with.a.long.profile.name": .reverseOnly]
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/qa")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (page, name) in [(PreferencesView.Page.mouse, "mouse"), (.sync, "sync"), (.data, "data")] {
            for width in [620, 800] {
                let file = "review-\(L10n.language.rawValue)-\(name)-\(width).png"
                try await capture(PreferencesView(model: model, auth: model.auth, page: page),
                                  to: output.appendingPathComponent(file),
                                  size: NSSize(width: CGFloat(width), height: 980), dark: false)
            }
        }
    }

    @MainActor func testGoogleSignInPreview() async throws {
        guard [.en, .ru].contains(L10n.language) else { return }
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: root) }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "preview")
        model.deviceName = "MacBook"
        let client = root.appendingPathComponent("GoogleOAuth.json")
        try Data(#"{"installed":{"client_id":"test.apps.googleusercontent.com"}}"#.utf8).write(to: client)
        let auth = GoogleOAuth(loadSavedCredentials: false, bundledClientURL: client, openBrowser: { _ in
            XCTFail("Opening the preview must not start sign-in")
            return false
        })
        XCTAssertTrue(auth.configured)
        let view = PreferencesView(model: model, auth: auth, page: .sync)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/qa")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try await capture(view, to: output.appendingPathComponent("media-" + L10n.language.rawValue + "-sync.png"),
                          size: NSSize(width: 760, height: 710), dark: false)
    }

    @MainActor private func capture<V:View>(_ root: V, to url: URL, size:NSSize, dark:Bool) async throws {
        let host = NSHostingView(rootView:root.environment(\.locale,L10n.locale)); host.sizingOptions = []
        host.frame = NSRect(origin:.zero,size:size)
        let window = NSWindow(contentRect:host.frame,styleMask:[.borderless],backing:.buffered,defer:false)
        window.contentView = host; window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua); window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(nanoseconds:500_000_000); host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in:host.bounds))
        host.cacheDisplay(in:host.bounds,to:bitmap)
        try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:url)
    }
}
