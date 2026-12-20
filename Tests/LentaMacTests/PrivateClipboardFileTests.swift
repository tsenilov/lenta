import AppKit
import XCTest
import LentaCore
@testable import Lenta

@MainActor
final class PrivateClipboardFileTests: XCTestCase {
    private func item(_ value: String) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString(value, forType: .fileURL))
        XCTAssertTrue(item.setString(value, forType: .URL))
        XCTAssertTrue(item.setString(value, forType: .string))
        return item
    }

    private func capture(_ items: [NSPasteboardItem], limit: Int = 1024) -> [ClipItem] {
        RichClipboard.read(items: items, maximumBytes: limit, fileMetadata: { _ in
            XCTFail("Private file metadata must not be requested")
            return (nil, nil)
        }, skipped: { _ in }).items
    }

    func testUsesInlineImageWithoutLookingUpTemporaryFileOrKeepingItsPath() throws {
        let source = item("file:///Users/example/Library/Containers/org.example.chat/Data/tmp/clips/private.jpg")
        let bytes = Data([0xff, 0xd8, 0xff, 0xd9])
        XCTAssertTrue(source.setData(bytes, forType: .init("public.jpeg")))
        XCTAssertEqual(capture([source]), [ClipItem(representations: ["public.jpeg": bytes])])
    }

    func testContainerURLAloneIsSkippedAndNextTextSurvives() {
        let text = NSPasteboardItem()
        XCTAssertTrue(text.setString("next", forType: .string))
        let paths = [
            "file:///Users/example/Library/Containers/org.example.chat/Data/tmp/file.jpg",
            "file:///Users/example/Library/Group%20Containers/org.example.group/file.pdf",
            "file:///Users/example/LIBRARY/./CONTAINERS/org.example.chat/image.png",
            "file:///Users/example/Library/other/../%43ontainers/app/Data/tmp/file.png"
        ]
        for path in paths {
            let cards = capture([item(path), text])
            XCTAssertEqual(cards.count, 1)
            XCTAssertEqual(cards.first?.text, "next")
        }
    }

    func testInlinePDFRespectsSizeLimit() {
        let source = item("file:///Users/example/Library/Group%20Containers/group.app/data.pdf")
        let bytes = Data("%PDF-1.4\n%%EOF".utf8)
        XCTAssertTrue(source.setData(bytes, forType: .init("com.adobe.pdf")))
        XCTAssertEqual(capture([source], limit: bytes.count), [ClipItem(representations: ["com.adobe.pdf": bytes])])
        XCTAssertTrue(capture([source], limit: bytes.count - 1).isEmpty)
    }

    func testOrdinaryDocumentsStillUseTheFileReader() {
        for value in ["file:///Users/example/Documents/Containers/file.png",
                      "file:///Users/example/Library/Containers-backup/file.png"] {
            var inspected = [URL]()
            _ = RichClipboard.read(items: [item(value)], fileMetadata: { url in
                inspected.append(url)
                return (nil, nil)
            }, skipped: { _ in })
            XCTAssertEqual(inspected.map(\.absoluteString), [value])
        }
    }
}
