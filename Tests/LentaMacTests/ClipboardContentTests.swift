import XCTest
import AppKit
import PDFKit
import SwiftUI
import LentaCore
@testable import Lenta

final class ConvertedClipboardLimitTests: XCTestCase {
    @MainActor
    func testConvertedPNGSizeLimit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = dir.appendingPathComponent("pixel.bmp")
        let pdf = dir.appendingPathComponent("next.pdf")

        // 1×1, 24-bit BMP: 54-byte header and one padded black pixel.
        let bmp = Data([0x42, 0x4d, 58, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0,
                        40, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 24, 0]
                       + [UInt8](repeating: 0, count: 28))
        try bmp.write(to: image)
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdf)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: bmp))
        let limit = try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).count
        XCTAssertLessThan(bmp.count, limit)

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([image as NSURL, pdf as NSURL]))
        var messages: [String] = []
        let exact = RichClipboard.read(board, maximumBytes: limit) { messages.append($0) }
        XCTAssertEqual(exact.items.first?.representations["public.png"]?.count, limit)
        XCTAssertTrue(messages.isEmpty)

        let over = RichClipboard.read(board, maximumBytes: limit - 1) { messages.append($0) }
        XCTAssertEqual(over.items.map(\.fileName), [pdf.lastPathComponent])
        XCTAssertEqual(messages, [L10n.tr("Файл «{0}» превышает лимит истории в 100 МБ.",
                                          arguments: ["#1"])])
    }
}

private final class ObservedImageAttachment: NSTextAttachment {
    var onRead: (() -> Void)?
    var fallback: NSImage?
    override var fileWrapper: FileWrapper? {
        get { onRead?(); return super.fileWrapper }
        set { super.fileWrapper = newValue }
    }
    override var image: NSImage? {
        get { fallback }
        set { fallback = newValue }
    }
}

final class ClipboardContentTests: XCTestCase {
    @MainActor
    private func syntheticClipboardItems(_ count: Int) -> [NSPasteboardItem] {
        (0..<count).map { index in
            let item = NSPasteboardItem()
            if index < 32 {
                item.setString("item-\(index)", forType: .string)
            } else {
                item.setString("file:///tmp/private-tail-\(index).pdf", forType: .fileURL)
            }
            return item
        }
    }

    @MainActor
    func testClipboardItemLimitPreservesOrderAt32AndReportsOnlyTheUnreadTail() {
        for count in [32, 33, 75] {
            let items = syntheticClipboardItems(count)
            var notices: [String] = []
            let capture = RichClipboard.read(items: items, fileMetadata: { _ in
                XCTFail("The unread tail must not trigger file metadata lookups")
                return (nil, nil)
            }) { notices.append($0) }

            XCTAssertEqual(capture.items.map(\.text), (0..<32).map { "item-\($0)" })
            XCTAssertEqual(capture.unresolvedImages, 0)
            let expected = count == 32 ? [] : [L10n.tr("Пропущено элементов буфера сверх лимита в 32: {0}.", arguments: [String(count - 32)])]
            XCTAssertEqual(notices, expected)
        }
    }

    @MainActor
    func testClipboardItemLimitCountsUnreadTailSeparatelyFromOversizedFile() {
        var items = syntheticClipboardItems(39)
        let oversized = NSPasteboardItem()
        oversized.setString("file:///tmp/oversized.pdf", forType: .fileURL)
        items[7] = oversized
        var lookups: [String] = []
        var notices: [String] = []
        let capture = RichClipboard.read(items: items, maximumBytes: 64, fileMetadata: { url in
            lookups.append(url.lastPathComponent)
            return (65, RichClipboard.FileFormat(identifier: "com.adobe.pdf", isImage: false))
        }) { notices.append($0) }

        XCTAssertEqual(lookups, ["oversized.pdf"])
        XCTAssertEqual(capture.items.map(\.text), (0..<32).filter { $0 != 7 }.map { "item-\($0)" })
        XCTAssertEqual(notices, [
            L10n.tr("Файл «{0}» превышает лимит истории в 100 МБ.", arguments: ["#8"]),
            L10n.tr("Пропущено элементов буфера сверх лимита в 32: {0}.", arguments: ["7"])
        ])
    }

    @MainActor private static func tinyPNG(_ index: Int) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let pixel = try XCTUnwrap(bitmap.bitmapData)
        pixel[0] = UInt8(index)
        pixel[1] = 0
        pixel[2] = 0
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    @MainActor func testFileCaptureExplainsSkippedFilesAndKeepsSupportedImages() throws {
        try Self.checkFileCaptureAndCopy { items, skipped in
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            XCTAssertTrue(board.writeObjects(items))
            return RichClipboard.read(board, skipped: skipped)
        }
    }

    @MainActor static func checkFileCaptureAndCopy(
        read: ([NSPasteboardItem], (String) -> Void) throws -> RichClipboard.Capture
    ) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let unsupported = root.appendingPathComponent("notes.zip")
        let oversized = root.appendingPathComponent("scan.pdf")
        let supported = root.appendingPathComponent("image.png")
        try Data().write(to: unsupported)
        try Data().write(to: oversized)
        let file = try FileHandle(forWritingTo: oversized)
        try file.truncate(atOffset: UInt64(OperationCodec.maximumRepresentationBytes) + 1)
        try file.close()
        let image = try tinyPNG(1)
        try image.write(to: supported)

        let items = [unsupported, oversized, supported].map { url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            return item
        }
        var messages: [String] = []
        let capture = try read(items) { messages.append($0) }
        XCTAssertEqual(messages, [
            L10n.tr("Файл «{0}» пропущен. Поддерживаются только файлы изображений и PDF.", arguments: ["#1"]),
            L10n.tr("Файл «{0}» превышает лимит истории в 100 МБ.", arguments: ["#2"])
        ])
        XCTAssertEqual(capture.items.map(\.fileName), [supported.lastPathComponent])
        let source = try XCTUnwrap(capture.items.first)
        XCTAssertEqual(source.representations, ["public.png": image])

        let id = UUID()
        var replica = Replica(device: "file-copy-test")
        let content = ClipContent(kind: .image, text: "", source: "Test", deviceName: "Mac",
            fingerprint: id.uuidString, representations: source.representations, fileName: source.fileName)
        replica.apply(HistoryOperation(clipID: id, stamp: Stamp(counter: 1, device: replica.device), change: .insert(content)))
        let clip = try XCTUnwrap(replica.clips[id])
        let copies = try ClipboardTransfer.pasteboardItems([clip])
        XCTAssertEqual(copies.count, 1)
        let copy = try XCTUnwrap(copies.first)
        XCTAssertEqual(copy.data(forType: .png), image)
        XCTAssertTrue(copy.types.contains(.fileURL))
    }

    @MainActor func testConvertedOversizedImageKeepsBothNeighboringFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pngURL = directory.appendingPathComponent("first.png")
        let bmpURL = directory.appendingPathComponent("expanded.bmp")
        let pdfURL = directory.appendingPathComponent("last.pdf")
        let png = try Self.tinyPNG(1)

        // A 48×48, 24-bit BMP with seeded pixels keeps its PNG representation larger than the source.
        var bmp = Data([0x42, 0x4d, 0x36, 0x1b, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0,
                        40, 0, 0, 0, 48, 0, 0, 0, 48, 0, 0, 0, 1, 0, 24, 0]
                       + [UInt8](repeating: 0, count: 24))
        var pixelState: UInt32 = 1
        for _ in 0..<(48 * 48 * 3) {
            pixelState = pixelState &* 1_664_525 &+ 1_013_904_223
            bmp.append(UInt8(truncatingIfNeeded: pixelState >> 24))
        }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: bmp))
        let converted = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))

        let document = PDFDocument()
        let pageImage = try XCTUnwrap(NSImage(data: png))
        document.insert(try XCTUnwrap(PDFPage(image: pageImage)), at: 0)
        let pdf = try XCTUnwrap(document.dataRepresentation())
        XCTAssertEqual(PDFDocument(data: pdf)?.pageCount, 1)
        let limit = max(png.count, bmp.count, pdf.count)
        XCTAssertGreaterThan(converted.count, limit)

        for (url, data) in [(pngURL, png), (bmpURL, bmp), (pdfURL, pdf)] { try data.write(to: url) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([pngURL as NSURL, bmpURL as NSURL, pdfURL as NSURL]))

        var messages: [String] = []
        let capture = RichClipboard.read(board, maximumBytes: limit) { messages.append($0) }
        XCTAssertEqual(capture.items.map(\.fileName), [pngURL.lastPathComponent, pdfURL.lastPathComponent])
        XCTAssertEqual(capture.items.map(\.representations), [["public.png": png], ["com.adobe.pdf": pdf]])
        XCTAssertEqual(messages, [L10n.tr("Файл «{0}» превышает лимит истории в 100 МБ.",
                                          arguments: ["#2"])])
    }

    @MainActor func testImageAttachmentPresenceStopsAtFirstValidWrapper() throws {
        let images = try (0..<32).map(Self.tinyPNG)
        XCTAssertEqual(Set(images).count, 32)
        let document = NSMutableAttributedString(string: "")
        var reads: [Int] = []
        for (index, bytes) in images.enumerated() {
            let image = ObservedImageAttachment(fileWrapper: FileWrapper(regularFileWithContents: bytes))
            image.onRead = { reads.append(index) }
            document.append(NSAttributedString(attachment: image))
        }
        reads = []
        XCTAssertTrue(RichClipboard.hasImageAttachment(document))
        XCTAssertEqual(reads, [0])
        reads = []
        XCTAssertEqual(RichClipboard.attachmentData(document), images)
        XCTAssertEqual(reads, Array(0..<32))
    }

    @MainActor func testImageAttachmentPresenceSkipsInvalidAndAcceptsTIFFFallback() throws {
        let png = try Self.tinyPNG(1)
        let invalid = ObservedImageAttachment(fileWrapper: FileWrapper(regularFileWithContents: Data([0])))
        let fallback = ObservedImageAttachment(fileWrapper: FileWrapper(regularFileWithContents: Data([0])))
        fallback.fallback = try XCTUnwrap(NSImage(data: png))
        let tiff = try XCTUnwrap(fallback.fallback?.tiffRepresentation)
        let valid = ObservedImageAttachment(fileWrapper: FileWrapper(regularFileWithContents: png))
        let document = NSMutableAttributedString(attachment: invalid)
        XCTAssertFalse(RichClipboard.hasImageAttachment(document))
        XCTAssertTrue(RichClipboard.attachmentData(document).isEmpty)
        document.append(NSAttributedString(attachment: fallback))
        document.append(NSAttributedString(attachment: valid))
        var reads: [Int] = []
        for (index, item) in [invalid, fallback, valid].enumerated() {
            item.onRead = { reads.append(index) }
        }
        XCTAssertTrue(RichClipboard.hasImageAttachment(document))
        XCTAssertEqual(reads, [0, 1])
        reads = []
        XCTAssertEqual(RichClipboard.attachmentData(document), [tiff, png])
        XCTAssertEqual(reads, [0, 1, 2])
    }

    @MainActor func testOldDefaultMigratesOnceButLaterCustomShortcutIsPreserved() throws {
        let defaults = UserDefaults.standard, key = "keyboard.shortcuts", flag = "keyboard.controlCommandV.defaultMigrated"
        let old = defaults.object(forKey: key), oldFlag = defaults.object(forKey: flag)
        defer { defaults.set(old, forKey: key); defaults.set(oldFlag, forKey: flag) }
        let binding = KeyBinding(code: 9, modifiers: NSEvent.ModifierFlags.command.union(.shift).rawValue, key: "М")
        defaults.set(try JSONEncoder().encode([ShortcutAction.open.rawValue: binding]), forKey: key); defaults.set(false, forKey: flag)
        let migrated = KeyboardShortcuts(); XCTAssertEqual(migrated.binding(.open), ShortcutAction.open.initial)
        try migrated.set(binding, for: .open)
        XCTAssertEqual(KeyboardShortcuts().binding(.open).flags, binding.flags, "Changing it back after migration is an explicit user choice")
        XCTAssertEqual(KeyboardShortcuts().binding(.open).key, "V")
    }
    @MainActor private func png(_ color: NSColor) throws -> Data {
        let image = NSImage(size: NSSize(width: 180, height: 100)); image.lockFocus(); color.setFill(); NSRect(x: 0, y: 0, width: 180, height: 100).fill(); image.unlockFocus()
        return try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
    }
    @MainActor func testTextAndTwoPhotosRoundTripTogetherAndSurviveReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), pb = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); pb.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: pb); model.paused = false
        let text = NSPasteboardItem(); text.setString("Описание двух фотографий", forType: .string)
        let a = NSPasteboardItem(), b = NSPasteboardItem(), red = try png(.red), blue = try png(.blue)
        a.setData(red, forType: .png); b.setData(blue, forType: .png)
        pb.clearContents(); XCTAssertTrue(pb.writeObjects([text, a, b])); model.capture(sourceApplication: nil)
        XCTAssertEqual(model.clips.count, 1)
        let clip = try XCTUnwrap(model.clips.first), content = try XCTUnwrap(clip.content?.value)
        XCTAssertTrue(content.isComposite); XCTAssertEqual(content.items.count, 3); XCTAssertEqual(content.plainText, "Описание двух фотографий")
        XCTAssertEqual(RichClipboard.imageBytes(content), [red, blue]); XCTAssertTrue(model.copy(clip))
        XCTAssertEqual(pb.pasteboardItems?.count, 3); XCTAssertEqual(pb.pasteboardItems?[1].data(forType: .png), red)
        XCTAssertEqual(pb.pasteboardItems?[2].data(forType: .png), blue)
        let loaded = AppModel(testDirectory: root, pasteboard: .withUniqueName())
        XCTAssertEqual(loaded.clips.first?.content?.value, content)
        XCTAssertTrue(model.copy(clip, plain: true)); XCTAssertEqual(pb.string(forType: .string), content.plainText)
    }
    @MainActor func testRTFDAndEmbeddedHTMLKeepImagesAndShowMissingExternalImages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), pb = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); pb.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: pb); model.paused = false
        let red = try png(.red), blue = try png(.blue), rich = NSMutableAttributedString(string: "Снимки до и после\n")
        rich.append(NSAttributedString(attachment: RichClipboard.attachment(red, type: "public.png")))
        rich.append(NSAttributedString(string: "\nВторой снимок\n"))
        rich.append(NSAttributedString(attachment: RichClipboard.attachment(blue, type: "public.png")))
        let data = try XCTUnwrap(rich.rtfd(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]))
        pb.clearContents(); pb.setData(data, forType: RichClipboard.rtfdType); model.capture(sourceApplication: nil)
        let clip = try XCTUnwrap(model.clips.first), content = try XCTUnwrap(clip.content?.value)
        XCTAssertTrue(content.isComposite); XCTAssertEqual(RichClipboard.imageBytes(content), [red, blue])
        XCTAssertTrue(content.plainText.contains("Второй снимок")); XCTAssertTrue(model.copy(clip))
        XCTAssertEqual(pb.data(forType: RichClipboard.rtfdType), data)
        let host = NSHostingView(rootView: ClipPreviewView(content: content, copy: {}, close: {}, fullscreen: {})); host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 580), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host; window.orderFront(nil); defer { window.orderOut(nil) }
        try await Task.sleep(nanoseconds: 150_000_000); host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: bitmap)
        let qa = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/qa")
        try FileManager.default.createDirectory(at: qa, withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: qa.appendingPathComponent("mixed-text-two-photos.png"))
        let html = "<html><body><p>Встроенное фото</p><img src=\"data:image/png;base64,\(red.base64EncodedString())\"/><img src=\"https://example.invalid/private.jpg\"/></body></html>"
        pb.clearContents(); pb.setData(Data(html.utf8), forType: .html); model.capture(sourceApplication: nil)
        let htmlContent = try XCTUnwrap(model.clips.first?.content?.value)
        XCTAssertEqual(RichClipboard.imageBytes(htmlContent).count, 1); XCTAssertEqual(htmlContent.unresolvedImages, 1)
        XCTAssertTrue(htmlContent.plainText.contains("Встроенное фото"), htmlContent.plainText)
    }

    @MainActor func testRTFDCaptureAndPastePreserveExplicitPlainText() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(testDirectory: folder, pasteboard: board)
        model.paused = false
        let explicit = "    copied code\n"
        let rich = NSMutableAttributedString(string: "Formatted preview")
        rich.append(NSAttributedString(attachment: RichClipboard.attachment(try png(.red), type: "public.png")))
        let rtfd = try XCTUnwrap(rich.rtfd(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]))
        let item = NSPasteboardItem()
        item.setString(explicit, forType: .string)
        item.setData(rtfd, forType: RichClipboard.rtfdType)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
        model.capture(sourceApplication: nil)
        let clip = try XCTUnwrap(model.clips.first)
        XCTAssertEqual(clip.content?.value.plainText, explicit)
        XCTAssertTrue(model.copy(clip))
        XCTAssertEqual(board.data(forType: RichClipboard.rtfdType), rtfd)
        XCTAssertEqual(board.string(forType: .string), explicit)
        XCTAssertTrue(model.copy(clip, plain: true))
        XCTAssertEqual(board.string(forType: .string), explicit)
    }
    @MainActor func testSourceWithTextAndImageOnOneItemDoesNotLoseEither() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), pb = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); pb.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: pb); model.paused = false
        let image = try png(.green), item = NSPasteboardItem(); item.setString("Подпись", forType: .string); item.setData(image, forType: .png)
        pb.clearContents(); pb.writeObjects([item]); model.capture(sourceApplication: nil)
        let clip = try XCTUnwrap(model.clips.first)
        XCTAssertTrue(clip.content!.value.isComposite); XCTAssertTrue(model.copy(clip))
        XCTAssertEqual(pb.data(forType: .png), image); XCTAssertEqual(pb.string(forType: .string), "Подпись")
    }
    @MainActor func testRussianShortcutUsesLatinPhysicalKeyAndNewDefault() throws {
        let button = RecorderButton(); _ = button.sendAction(button.action, to: button.target)
        var recorded: KeyBinding?; button.changed = { recorded = $0 }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .control], timestamp: 0, windowNumber: 0, context: nil, characters: "м", charactersIgnoringModifiers: "м", isARepeat: false, keyCode: 9))
        button.keyDown(with: event)
        XCTAssertEqual(recorded?.key, "V"); XCTAssertEqual(recorded?.title, "⌃⌘V")
        XCTAssertEqual(ShortcutAction.open.initial.title, "⌃⌘V")
        XCTAssertEqual(KeyBinding(code: 9, modifiers: NSEvent.ModifierFlags.command.rawValue, key: "М").title, "⌘V", "Old saved labels are normalized without losing the physical shortcut")
    }
    @MainActor func testCollectionRenameKeepsIdentityColorManualOrderAndSync() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = AppModel(testDirectory: root.appendingPathComponent("a"), pasteboard: isolatedPasteboard(), deviceID: "a"), b = AppModel(testDirectory: root.appendingPathComponent("b"), pasteboard: isolatedPasteboard(), deviceID: "b")
        let cloud = AccountCloud(); a.provider = cloud; b.provider = cloud; a.auth.connected = true; b.auth.connected = true
        let ids = [UUID(), UUID()]
        for id in ids { a.change(.insert(ClipContent(kind: .text, text: id.uuidString, source: "Test", deviceName: "Mac", fingerprint: id.uuidString)), clip: id); a.change(.collection("Проект"), clip: id) }
        a.section = "Проект"; XCTAssertTrue(a.moveCards([ids[0]], adjacentTo: ids[1], after: false))
        let order = a.clips.map(\.id), color = a.collectionCatalog.resolvedColors()["Проект"]
        await a.synchronize(); await b.synchronize(); await a.synchronize(); await b.synchronize(); await a.synchronize()
        try a.renameCollection("Проект", to: "Рабочее")
        XCTAssertEqual(a.section, "Рабочее"); XCTAssertEqual(a.clips.map(\.id), order)
        XCTAssertEqual(a.clips.first?.collection?.value, "Проект", "Stored identity remains stable for offline peers")
        XCTAssertEqual(a.collectionCatalog.resolvedColors()["Проект"], color)
        let offline = UUID(); b.change(.insert(ClipContent(kind: .text, text: "Offline", source: "Test", deviceName: "Mac", fingerprint: offline.uuidString)), clip: offline); b.change(.collection("Проект"), clip: offline)
        await b.synchronize(); await a.synchronize(); await b.synchronize(); await a.synchronize()
        XCTAssertTrue(b.collections.contains("Рабочее")); XCTAssertFalse(b.collections.contains("Проект"))
        XCTAssertEqual(a.records(in: "Рабочее").count, 3)
        let reopened = AppModel(testDirectory: root.appendingPathComponent("a"), pasteboard: isolatedPasteboard(), deviceID: "a"); reopened.section = "Рабочее"
        XCTAssertTrue(reopened.collections.contains("Рабочее")); XCTAssertEqual(reopened.savedOrder(in: "Рабочее"), order)
        XCTAssertThrowsError(try a.renameCollection("Рабочее", to: "История"))
    }
}
