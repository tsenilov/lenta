import AppKit
import XCTest
@testable import Lenta

@MainActor final class ClipboardReadCostTests: XCTestCase {
    // All items stay in memory. A replacement can be simulated independently
    // of task scheduling, without involving the system pasteboard service.
    @MainActor private final class Source: ClipboardReadSource {
        var version = 73
        var replacementAt: Int?
        var versionReads = 0
        var itemReads = 0
        var items: [NSPasteboardItem] = []
        var changeCount: Int {
            versionReads += 1
            if replacementAt == versionReads { version += 1 }
            return version
        }
        var pasteboardItems: [NSPasteboardItem]? {
            itemReads += 1
            return items
        }

        init(count: Int) {
            items = (0..<count).map { index in
                let item = NSPasteboardItem()
                item.setString("fixture-\(index)", forType: .string)
                return item
            }
        }
    }

    func testOneVersionReadPerInlineCheckpoint() async {
        for count in [0, 1, 32] {
            let source = Source(count: count)
            var checks = 0
            let capture = await RichClipboard.readAsync(source, isCurrent: { version in
                checks += 1
                return version == 73
            }, skipped: { _ in XCTFail() })
            XCTAssertEqual(capture?.items.compactMap(\.text), (0..<count).map { "fixture-\($0)" })
            XCTAssertEqual(source.itemReads, 1)
            XCTAssertEqual(source.versionReads, count + 2, "Entry, each item and final validation")
            XCTAssertEqual(checks, source.versionReads)
        }
    }

    func testStaleReadAtEntryNeverAsksForItems() async {
        let source = Source(count: 1)
        let capture = await RichClipboard.readAsync(source, isCurrent: { $0 == 72 }, skipped: { _ in XCTFail() })
        XCTAssertNil(capture)
        XCTAssertEqual(source.versionReads, 1)
        XCTAssertEqual(source.itemReads, 0)
    }

    func testReplacementOrRevokedPermissionAtEveryInlineBoundaryRejectsBatch() async {
        for boundary in 2...4 {
            for replace in [true, false] {
                let source = Source(count: 2)
                if replace { source.replacementAt = boundary }
                var checks = 0
                let capture = await RichClipboard.readAsync(source, isCurrent: { _ in
                    checks += 1
                    return replace || checks != boundary
                }, skipped: { _ in XCTFail("No notices for a rejected batch") })
                XCTAssertNil(capture)
                XCTAssertEqual(source.versionReads, boundary)
            }
        }
    }

    func testFileAddsOneCheckBeforeAndAfterWorker() async {
        let source = Source(count: 0)
        let file = NSPasteboardItem()
        file.setString("file:///tmp/fixture.pdf", forType: .fileURL)
        source.items = [file]
        let capture = await RichClipboard.readAsync(source, fileMetadata: { _ in (nil, nil) },
                                                    isCurrent: { $0 == 73 }, skipped: { _ in })
        XCTAssertEqual(capture?.skippedCount, 1)
        XCTAssertEqual(source.versionReads, 5)
    }
}
