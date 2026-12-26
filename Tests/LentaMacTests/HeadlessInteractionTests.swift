import AppKit
import SwiftUI
import XCTest
import LentaCore
@testable import Lenta

@MainActor
final class HeadlessInteractionTests: XCTestCase {
    func testPlainAndRichCopyRepresentationsWithoutPasteboardService() throws {
        let html = Data("<b>Hello</b>".utf8)
        let card = try clip(.text, text: "Hello", representations: [
            NSPasteboard.PasteboardType.string.rawValue: Data("Hello".utf8),
            NSPasteboard.PasteboardType.html.rawValue: html,
        ])
        let rich = try XCTUnwrap(ClipboardTransfer.pasteboardItems([card]).first)
        XCTAssertEqual(rich.string(forType: .string), "Hello")
        XCTAssertEqual(rich.data(forType: .html), html)
        let plain = try XCTUnwrap(ClipboardTransfer.pasteboardItems([card], plain: true).first)
        XCTAssertEqual(plain.string(forType: .string), "Hello")
        XCTAssertEqual(plain.types, [.string])
    }

    func testPreviewFitsImageIntoOffscreenBitmap() throws {
        let view = FittedPreviewImageView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        view.imageView.image = try XCTUnwrap(NSImage(data: png(width: 20, height: 10)))
        view.layoutSubtreeIfNeeded()
        let output = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: output))
        let cell = try XCTUnwrap(view.imageView.cell)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.clear(view.bounds)
        cell.draw(withFrame: view.imageView.bounds, in: view.imageView)

        XCTAssertEqual(output.colorAt(x: 2, y: 20)?.alphaComponent, 1)
        XCTAssertEqual(output.colorAt(x: 37, y: 20)?.alphaComponent, 1)
        XCTAssertEqual(output.colorAt(x: 20, y: 2)?.alphaComponent, 0)
        XCTAssertEqual(output.colorAt(x: 20, y: 37)?.alphaComponent, 0)
    }

    func testFileCaptureAndCopyWithoutPasteboardOrLaunchServices() throws {
        try ClipboardContentTests.checkFileCaptureAndCopy { items, skipped in
            RichClipboard.read(items: items, fileMetadata: { url in
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                XCTAssertEqual(values.isRegularFile, true)
                let format: RichClipboard.FileFormat?
                switch url.lastPathComponent {
                case "notes.zip": format = nil
                case "scan.pdf": format = .init(identifier: "com.adobe.pdf", isImage: false)
                case "image.png": format = .init(identifier: "public.png", isImage: true)
                default:
                    XCTFail("Unexpected file fixture \(url.lastPathComponent)")
                    format = nil
                }
                return (values.fileSize, format)
            }, skipped: skipped)
        }
    }

    func testContextMenuResolvesAfterSelectingItsCollectionAndFirstCard() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = AppModel(testDirectory: folder, pasteboard: board, deviceID: "context-menu")
        let card = UUID()
        model.change(.insert(ClipContent(kind: .text, text: "target", source: "Test",
            deviceName: "Mac", fingerprint: card.uuidString)), clip: card)
        model.change(.collection("Target"), clip: card)
        model.section = "История"
        model.selected = nil

        let row = SidebarDestination(model: model, title: "Target", icon: "folder", color: .blue, count: 1)
        let view = ObservedMenuView()
        view.select = row.select
        view.onLookup = {
            XCTAssertEqual(model.section, "Target")
            XCTAssertEqual(model.selected, card)
        }
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        _ = view.menu(for: event)
        XCTAssertGreaterThan(view.lookups, 0)
    }

    func testControlDragHidesAtTheUpperEdgeAndOnlyRestoresAfterCancellation() {
        var ordinary = DragPanelVisibility(controlHeld: false)
        func unexpectedPointerRead() -> CGFloat {
            XCTFail("A drag without Control must not sample the global pointer")
            return 110
        }
        XCTAssertFalse(ordinary.shouldHide(pointerY: unexpectedPointerRead(), panelTop: 100))
        XCTAssertFalse(ordinary.shouldRestore(after: []))

        for operation: NSDragOperation in [[], .copy] {
            var control = DragPanelVisibility(controlHeld: true)
            XCTAssertFalse(control.shouldHide(pointerY: 104, panelTop: 100))
            XCTAssertTrue(control.shouldHide(pointerY: 105, panelTop: 100))
            XCTAssertFalse(control.shouldHide(pointerY: 106, panelTop: 100))
            XCTAssertEqual(control.shouldRestore(after: operation), operation.isEmpty)
            XCTAssertFalse(control.shouldRestore(after: []))
            XCTAssertFalse(control.shouldHide(pointerY: 110, panelTop: 100))
        }

        var neverLeft = DragPanelVisibility(controlHeld: true)
        XCTAssertFalse(neverLeft.shouldRestore(after: []))
    }

    private func png(width: Int, height: Int) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let pixels = try XCTUnwrap(bitmap.bitmapData)
        for index in 0..<(bitmap.bytesPerRow * height) { pixels[index] = UInt8(index % 256) }
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    private func clip(_ kind: ClipKind, text: String, representations: [String: Data],
                      name: String? = nil, additionalItems: [ClipItem] = []) throws -> Clip {
        let id = UUID()
        var replica = Replica(device: "drag")
        let content = ClipContent(kind: kind, text: text, source: "Test", deviceName: "Mac",
            fingerprint: id.uuidString, representations: representations, additionalItems: additionalItems, fileName: name)
        replica.apply(HistoryOperation(clipID: id, stamp: Stamp(counter: 1, device: "drag"), change: .insert(content)))
        return try XCTUnwrap(replica.clips[id])
    }

    private func readPromisedFile(_ item: NSPasteboardItem, expectedBytes: Int) throws -> Data {
        let value = try XCTUnwrap(item.string(forType: .fileURL))
        let url = try XCTUnwrap(URL(string: value))
        let parent = url.deletingLastPathComponent()
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        guard url.isFileURL, parent.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == temp,
              parent.lastPathComponent.hasPrefix("LentaDrag-"), UUID(uuidString: String(parent.lastPathComponent.dropFirst(10))) != nil,
              try parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        defer { try? FileManager.default.removeItem(at: parent) }
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true, attributes.fileSize == expectedBytes else { throw CocoaError(.fileReadCorruptFile) }
        let pipe = Pipe()
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/bin/cat")
        reader.arguments = [url.path]
        reader.standardOutput = pipe
        try reader.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        reader.waitUntilExit()
        XCTAssertEqual(reader.terminationStatus, 0)
        return data
    }

    func testRawPNGAndPDFCopyOfferBytesAndOnlyDragPromisesFiles() throws {
        let image = try png(width: 2, height: 1)
        let pdf = Data("%PDF-1.4\n%%EOF".utf8)
        let a = try clip(.image, text: "", representations: ["public.png": image])
        let b = try clip(.files, text: "", representations: ["com.adobe.pdf": pdf])
        defer { ClipReference.localDragIDs = [] }
        for selection in [[a], [b], [a, b]] {
            let copies = try ClipboardTransfer.pasteboardItems(selection)
            let drags = try ClipboardTransfer.dragItems(selection)
            XCTAssertEqual(copies.count, selection.count)
            XCTAssertEqual(drags.count, selection.count)
            for (card, (copy, drag)) in zip(selection, zip(copies, drags)) {
                let type: NSPasteboard.PasteboardType = card.id == a.id ? .png : .pdf
                let bytes = card.id == a.id ? image : pdf
                XCTAssertEqual(copy.data(forType: type), bytes)
                XCTAssertFalse(copy.types.contains(.fileURL))
                XCTAssertNil(copy.data(forType: .fileURL))
                XCTAssertEqual(drag.data(forType: type), bytes)
                XCTAssertEqual(try readPromisedFile(drag, expectedBytes: bytes.count), bytes)
            }
        }
        let file = try clip(.files, text: "", representations: ["com.adobe.pdf": pdf], name: "fixture.pdf")
        let mixed = try ClipboardTransfer.pasteboardItems([a, file])
        XCTAssertEqual(mixed.count, 2)
        XCTAssertFalse(try XCTUnwrap(mixed.first).types.contains(.fileURL))
        XCTAssertEqual(try readPromisedFile(XCTUnwrap(mixed.last), expectedBytes: pdf.count), pdf)
    }

    func testExternalDragPublishesPromisedFilesInSelectionOrder() throws {
        let wide = try png(width: 2, height: 1), tall = try png(width: 1, height: 2)
        let first = try clip(.image, text: "Wide", representations: ["public.png": wide], name: "wide.png")
        let second = try clip(.image, text: "Tall", representations: ["public.png": tall], name: "tall.png")
        let pdf = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: pdf))
        var page = CGRect(x: 0, y: 0, width: 10, height: 10)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &page, nil))
        context.beginPDFPage(nil); context.fill(page); context.endPDFPage(); context.closePDF()
        let pdfData = pdf as Data
        let document = try clip(.files, text: "", representations: ["com.adobe.pdf": pdfData], name: "document.pdf")
        defer { ClipReference.localDragIDs = [] }

        for (selection, expected) in [([first], [wide]), ([second, first], [tall, wide]), ([document], [pdfData])] {
            let items = try ClipboardTransfer.dragItems(selection)
            XCTAssertEqual(items.count, selection.count)
            for (item, bytes) in zip(items, expected) {
                XCTAssertTrue(item.types.contains(.fileURL))
                XCTAssertEqual(try readPromisedFile(item, expectedBytes: bytes.count), bytes)
            }
        }
    }

    func testTextAndRichDragRepresentationsMatchTheirDestinationFormats() throws {
        let a = try clip(.text, text: "First", representations: ["public.utf8-plain-text": Data("First".utf8)])
        let b = try clip(.text, text: "Second", representations: ["public.utf8-plain-text": Data("Second".utf8)])
        defer { ClipReference.localDragIDs = [] }
        let batch = try ClipboardTransfer.dragItems([b, a])
        XCTAssertEqual(batch.count, 1)
        XCTAssertEqual(batch.first?.string(forType: .string), "Second\n\nFirst")

        let rich = try clip(.text, text: "Caption", representations: ["public.utf8-plain-text": Data("Caption".utf8)],
            additionalItems: [ClipItem(representations: ["public.png": try png(width: 2, height: 1)]),
                              ClipItem(representations: ["public.png": try png(width: 1, height: 2)])])
        let item = try XCTUnwrap(ClipboardTransfer.dragItems([rich]).first)
        let bytes = try XCTUnwrap(item.data(forType: RichClipboard.rtfdType))
        let attributed = try XCTUnwrap(NSAttributedString(rtfd: bytes, documentAttributes: nil))
        XCTAssertTrue(attributed.string.hasPrefix("Caption"))
        let images = try RichClipboard.attachmentData(attributed).map { try XCTUnwrap(NSBitmapImageRep(data: $0)) }
        XCTAssertEqual(images.map(\.pixelsWide), [2, 1])
        XCTAssertEqual(images.map(\.pixelsHigh), [1, 2])
    }
}

private final class ObservedMenuView: ClipDropView {
    var onLookup: () -> Void = {}
    private(set) var lookups = 0
    override var menu: NSMenu? {
        get { lookups += 1; onLookup(); return nil }
        set { super.menu = newValue }
    }
}
