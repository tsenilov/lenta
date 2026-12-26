import XCTest
import AppKit
import UniformTypeIdentifiers
import LentaCore
@testable import Lenta

final class DragExportExpiryTests: XCTestCase {
    func testRestartResumesExpiryWithoutRemovingFilesEarlyOrDeletingReplacements() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let now = Date()
        func directory(_ name: String, age: TimeInterval) throws -> URL {
            let url = root.appendingPathComponent(name)
            try manager.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try manager.setAttributes([.creationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
            return url
        }
        let expired = try directory("LentaDrag-" + UUID().uuidString, age: 601)
        let recent = try directory("LentaDrag-" + UUID().uuidString, age: 250)
        let replaced = try directory("LentaDrag-" + UUID().uuidString, age: 210)
        let unrelated = try directory("User folder", age: 900)
        var scheduled: [(delay: TimeInterval, action: @Sendable () -> Void)] = []
        DragExportFile.resumeExpiry(in: root, now: now) { delay, action in scheduled.append((delay, action)) }
        XCTAssertFalse(manager.fileExists(atPath: expired.path))
        XCTAssertTrue(manager.fileExists(atPath: recent.path))
        XCTAssertTrue(manager.fileExists(atPath: unrelated.path))
        XCTAssertEqual(scheduled.count, 2)
        let actions = scheduled.sorted { $0.delay < $1.delay }
        XCTAssertEqual(try XCTUnwrap(actions.first).delay, 350, accuracy: 1)

        try manager.removeItem(at: replaced)
        _ = try directory(replaced.lastPathComponent, age: 0)
        for action in actions { action.action() }
        XCTAssertFalse(manager.fileExists(atPath: recent.path))
        XCTAssertTrue(manager.fileExists(atPath: replaced.path))
        XCTAssertTrue(manager.fileExists(atPath: unrelated.path))
    }

    func testConcurrentReadersReuseRematerializedExport() async throws {
        let manager = FileManager.default
        let bytes = Data([0x4c, 0x00, 0xff])
        let export = DragExportFile(data: bytes, type: UTType.png.identifier, name: "Fixture.png")
        let first = try export.url()
        var urls: [URL] = []
        defer {
            for file in Set([first] + urls) {
                if let directory = try? exportDirectory(of: file) {
                    try? manager.removeItem(at: directory)
                }
            }
        }
        try manager.removeItem(at: exportDirectory(of: first))

        let readers = 8
        let start = ReaderStart()
        await withThrowingTaskGroup(of: (URL, Data?).self) { group in
            for _ in 0..<readers {
                group.addTask {
                    await start.wait(for: readers)
                    let url = try export.url()
                    return (url, try? Data(contentsOf: url))
                }
            }
            while let result = await group.nextResult() {
                switch result {
                case .success(let (url, contents)):
                    urls.append(url)
                    XCTAssertEqual(contents, bytes)
                case .failure(let error):
                    XCTFail("Reading the expired export failed: \(error)")
                }
            }
        }

        XCTAssertEqual(urls.count, readers)
        let replacement = try XCTUnwrap(urls.first)
        XCTAssertNotEqual(replacement, first)
        XCTAssertEqual(Set(urls), [replacement])
        let reused = try export.url()
        urls.append(reused)
        XCTAssertEqual(reused, replacement)
        XCTAssertEqual(try Data(contentsOf: reused), bytes)
    }

    func testConcurrentSameNameExportsRematerializeOnlyExpiredFile() async throws {
        let manager = FileManager.default
        let name = "Fixture.png"
        let bytesA = Data([0x41, 0x00]), bytesB = Data([0x42, 0xff])
        let a = DragExportFile(data: bytesA, type: UTType.png.identifier, name: name)
        let b = DragExportFile(data: bytesB, type: UTType.png.identifier, name: name)
        var initial: [URL] = [], urlsA: [URL] = [], urlsB: [URL] = []
        defer {
            for file in Set(initial + urlsA + urlsB) {
                if let directory = try? exportDirectory(of: file) {
                    try? manager.removeItem(at: directory)
                }
            }
        }

        let firstA = try a.url()
        initial.append(firstA)
        let firstB = try b.url()
        initial.append(firstB)
        let dirA = try exportDirectory(of: firstA)
        let dirB = try exportDirectory(of: firstB)
        guard dirA.path != dirB.path else { return XCTFail("A and B share an export directory") }
        XCTAssertEqual(firstA.lastPathComponent, name)
        XCTAssertEqual(firstB.lastPathComponent, name)
        try manager.removeItem(at: dirA)

        let rounds = 8
        let start = ReaderStart()
        await withThrowingTaskGroup(of: (expired: Bool, url: URL, data: Data?).self) { group in
            for _ in 0..<rounds {
                for (expired, export) in [(true, a), (false, b)] {
                    group.addTask {
                        await start.wait(for: rounds * 2)
                        let url = try export.url()
                        return (expired, url, try? Data(contentsOf: url))
                    }
                }
            }
            while let result = await group.nextResult() {
                switch result {
                case .success(let read):
                    if read.expired { urlsA.append(read.url) } else { urlsB.append(read.url) }
                    XCTAssertEqual(read.data, read.expired ? bytesA : bytesB)
                case .failure(let error):
                    XCTFail("Reading the same-name exports failed: \(error)")
                }
            }
        }

        XCTAssertEqual(urlsA.count, rounds)
        XCTAssertEqual(urlsB.count, rounds)
        let freshA = try XCTUnwrap(urlsA.first)
        XCTAssertEqual(freshA.lastPathComponent, firstB.lastPathComponent)
        XCTAssertNotEqual(freshA.deletingLastPathComponent().path, dirA.path)
        XCTAssertNotEqual(freshA.deletingLastPathComponent().path, dirB.path)
        XCTAssertEqual(Set(urlsA), [freshA])
        XCTAssertEqual(Set(urlsB), [firstB])
        XCTAssertEqual(try Data(contentsOf: freshA), bytesA)
        XCTAssertEqual(try Data(contentsOf: firstB), bytesB)
    }

    // Suspend early readers until all of them can request the missing file.
    private actor ReaderStart {
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func wait(for count: Int) async {
            if waiting.count == count - 1 {
                for reader in waiting { reader.resume() }
                waiting.removeAll()
            } else {
                await withCheckedContinuation { waiting.append($0) }
            }
        }
    }

    func testExpiredExportIsRematerializedWithoutAffectingAnotherExport() throws {
        let manager = FileManager.default
        let bytes = Data([0x4c, 0x00, 0xff])
        let export = DragExportFile(data: bytes, type: UTType.png.identifier, name: "Fixture.png")
        let unrelatedBytes = Data("Independent export".utf8)
        let unrelated = DragExportFile(data: unrelatedBytes, type: UTType.plainText.identifier, name: "Other.txt")

        let first = try export.url()
        let firstDirectory = try exportDirectory(of: first)
        defer { try? manager.removeItem(at: firstDirectory) }
        let unrelatedURL = try unrelated.url()
        let unrelatedDirectory = try exportDirectory(of: unrelatedURL)
        defer { try? manager.removeItem(at: unrelatedDirectory) }
        XCTAssertNotEqual(firstDirectory, unrelatedDirectory)
        XCTAssertEqual(try export.url(), first)
        XCTAssertEqual(try Data(contentsOf: first), bytes)

        // Simulate expiry of just this export. Its timer still owns the same old directory.
        try manager.removeItem(at: firstDirectory)
        let restored = try export.url()
        let restoredDirectory = try exportDirectory(of: restored)
        defer { try? manager.removeItem(at: restoredDirectory) }
        XCTAssertNotEqual(restoredDirectory, firstDirectory)
        XCTAssertNotEqual(restoredDirectory, unrelatedDirectory)
        XCTAssertFalse(manager.fileExists(atPath: first.path))
        XCTAssertEqual(restored.lastPathComponent, "Fixture.png")
        XCTAssertEqual(try Data(contentsOf: restored), bytes)
        XCTAssertEqual(try Data(contentsOf: unrelatedURL), unrelatedBytes)
        XCTAssertEqual(try export.url(), restored)
        XCTAssertEqual(try unrelated.url(), unrelatedURL)
        XCTAssertEqual(try permissions(restoredDirectory), 0o700)
        XCTAssertEqual(try permissions(restored), 0o600)
    }

    private func permissions(_ url: URL) throws -> Int {
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
        return try XCTUnwrap(mode as? NSNumber).intValue
    }

    private func exportDirectory(of file: URL) throws -> URL {
        let directory = file.deletingLastPathComponent()
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let parent = directory.deletingLastPathComponent().resolvingSymlinksInPath()
        let name = directory.lastPathComponent
        let prefix = "LentaDrag-"
        let isFixture = parent.path == root.path && name.hasPrefix(prefix)
            && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
        return try XCTUnwrap(isFixture ? directory : nil)
    }
}

final class BatchTransferTests: XCTestCase {
    private final class CountedPasteboardItem: NSPasteboardItem {
        static let referenceType = NSPasteboard.PasteboardType(UTType.lentaClipReference.identifier)
        private(set) var referenceReads = 0

        override func data(forType type: NSPasteboard.PasteboardType) -> Data? {
            if type == Self.referenceType { referenceReads += 1 }
            return super.data(forType: type)
        }
    }

    private func countedItem(_ payload: Data) -> CountedPasteboardItem {
        let item = CountedPasteboardItem()
        XCTAssertTrue(item.setData(payload, forType: CountedPasteboardItem.referenceType))
        return item
    }

    private func fixedIDs(_ count: Int) -> [UUID] {
        (0..<count).map { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012x", $0))! }
    }

    @MainActor func testDragReferenceStopsReadingItemsWhenDistinctLimitIsReached() throws {
        let ids = fixedIDs(258)
        let first = countedItem(try JSONEncoder().encode(ids.prefix(256).map(ClipReference.init(id:))))
        let second = countedItem(try JSONEncoder().encode(ClipReference(id: ids[256])))
        let third = countedItem(try JSONEncoder().encode(ClipReference(id: ids[257])))

        XCTAssertEqual(ClipReference.read(items: [first, second, third]), Array(ids.prefix(256)))
        XCTAssertEqual([first.referenceReads, second.referenceReads, third.referenceReads], [1, 0, 0])
    }

    @MainActor func testDragReferenceFillsDistinctLimitAfterDuplicateAndTextFallback() throws {
        let ids = fixedIDs(257)
        let batch = (Array(ids.prefix(255)) + [ids[0]]).map(ClipReference.init(id:))
        let first = countedItem(try JSONEncoder().encode(batch))
        let fallback = CountedPasteboardItem()
        XCTAssertTrue(fallback.setString("org.lenta.clip-reference:" + ids[255].uuidString, forType: .string))
        let remaining = countedItem(try JSONEncoder().encode(ClipReference(id: ids[256])))

        XCTAssertEqual(ClipReference.read(items: [first, fallback, remaining]), Array(ids.prefix(256)))
        XCTAssertEqual([first.referenceReads, fallback.referenceReads, remaining.referenceReads], [1, 1, 0])
    }

    @MainActor private func card(_ content:ClipContent) -> Clip {
        _ = NSApplication.shared
        var replica = Replica(device:"batch")
        let id = UUID(); replica.apply(HistoryOperation(clipID:id,stamp:Stamp(counter:1,device:"batch"),change:.insert(content)))
        return replica.clips[id]!
    }
    @MainActor private func text(_ value:String) -> Clip {
        card(ClipContent(kind:.text,text:value,source:"Test",deviceName:"Mac",fingerprint:value,representations:["public.utf8-plain-text":Data(value.utf8)]))
    }
    @MainActor func testTransferStopsReadingAtFirstExcessSourceItem() throws {
        let single = text("Single")
        let extra = ClipItem(representations: [:], text: "Extra")
        let compound = card(ClipContent(kind: .text, text: "Primary", source: "Test", deviceName: "Mac",
            fingerprint: "compound", additionalItems: Array(repeating: extra, count: 254)))
        for plain in [false, true] {
            let accepted = try ClipboardTransfer.validatedContents([compound, single], plain: plain)
            XCTAssertEqual(accepted.map(\.text), ["Primary", "Single"])

            var reads = 0
            let selection = (0..<10_000).lazy.map { index -> Clip in
                reads += 1
                return index == 0 ? compound : single
            }
            XCTAssertThrowsError(try ClipboardTransfer.validatedContents(selection, plain: plain))
            XCTAssertEqual(reads, 3)

            reads = 0
            let singles = (0..<10_000).lazy.map { _ -> Clip in
                reads += 1
                return single
            }
            XCTAssertThrowsError(try ClipboardTransfer.validatedContents(singles, plain: plain))
            XCTAssertEqual(reads, 257)
        }
    }

    @MainActor func testExcessSourceItemsPreserveClipboardAndDoNotPublishDragReferences() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        let previousIDs = ClipReference.localDragIDs
        defer {
            ClipReference.localDragIDs = previousIDs
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: root)
        }
        let model = AppModel(testDirectory: root, pasteboard: board)
        let extra = ClipItem(representations: [:], text: "Extra")
        let compound = card(ClipContent(kind: .text, text: "Primary", source: "Test", deviceName: "Mac",
            fingerprint: "compound", additionalItems: Array(repeating: extra, count: 255)))
        let cards = [text("First"), compound]
        XCTAssertTrue(board.setString("Keep existing clipboard", forType: .string))
        let changeCount = board.changeCount
        XCTAssertFalse(model.copyRecords(cards))
        XCTAssertEqual(board.changeCount, changeCount)
        XCTAssertEqual(board.string(forType: .string), "Keep existing clipboard")
        ClipReference.localDragIDs = []
        XCTAssertThrowsError(try ClipboardTransfer.dragItems(cards))
        XCTAssertTrue(ClipReference.localDragIDs.isEmpty)
    }

    @MainActor func testBatchTextPastesIntoNativeTextViewAndDragsAsOneJoinedFragment() throws {
        let cards = [text("Third"),text("Second"),text("First")], pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally(); ClipReference.localDragIDs = [] }
        XCTAssertTrue(pb.writeObjects(try ClipboardTransfer.pasteboardItems(cards)))
        XCTAssertEqual(pb.pasteboardItems?.count,1)
        XCTAssertNil(pb.data(forType:.rtf),"Plain text keeps the destination’s formatting")
        let receiver = NSTextView(frame:NSRect(x:0,y:0,width:500,height:200)); receiver.isRichText = true
        XCTAssertTrue(receiver.readSelection(from:pb))
        XCTAssertEqual(receiver.string,"Third\n\nSecond\n\nFirst")
        pb.clearContents(); XCTAssertTrue(pb.writeObjects(try ClipboardTransfer.dragItems(cards)))
        XCTAssertEqual(ClipReference.read(pb),cards.map(\.id))
        XCTAssertEqual(pb.string(forType:.string),"Third\n\nSecond\n\nFirst")
        XCTAssertFalse(pb.string(forType:.string)?.contains("org.lenta") ?? true)
    }
    @MainActor func testGroupedPlainTextPreservesOrderAndInternalLines() throws {
        let clips = [text("A\nB"), text("C"), text("D")]
        for separator in ["\n", ", ", "\t"] {
            let item = try XCTUnwrap(ClipboardTransfer.pasteboardItems(clips, plain: true, separator: separator).first)
            XCTAssertEqual(item.string(forType: .string), ["A\nB", "C", "D"].joined(separator: separator))
        }
        XCTAssertEqual(try ClipboardTransfer.pasteboardItems(clips, plain: true).first?.string(forType: .string), "A\nB\n\nC\n\nD")
    }

    @MainActor func testBatchPastePreservesImageEmbeddedOnlyInRTFD() throws {
        let first = text("First")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.setColor(.red, atX: 0, y: 0)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let rich = NSMutableAttributedString(string: "Before")
        rich.append(NSAttributedString(attachment: RichClipboard.attachment(png, type: "public.png")))
        rich.append(NSAttributedString(string: "After"))
        let rtfd = try XCTUnwrap(rich.rtfd(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]))
        let second = card(ClipContent(kind: .text, text: "BeforeAfter", source: "Test", deviceName: "Mac",
            fingerprint: "embedded", representations: [:], rtfd: rtfd))

        let items = try ClipboardTransfer.pasteboardItems([first, second])
        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.string(forType: .string), "First\n\nBeforeAfter")
        let data = try XCTUnwrap(item.data(forType: RichClipboard.rtfdType))
        let document = try XCTUnwrap(NSAttributedString(rtfd: data, documentAttributes: nil))
        XCTAssertEqual(document.string, "First\n\nBefore\u{fffc}After")
        XCTAssertEqual(RichClipboard.attachmentData(document), [png])
    }

    @MainActor func testTwoImagesAreSeparateFileDragsAndMixedTextKeepsBothAttachments() throws {
        func image(_ color:NSColor) throws -> Clip {
            let image = NSImage(size:NSSize(width:40,height:40)); image.lockFocus()
            color.setFill(); NSRect(x:0,y:0,width:40,height:40).fill(); image.unlockFocus()
            let png = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(image.tiffRepresentation))?.representation(using:.png,properties:[:]))
            return card(ClipContent(kind:.image,text:"Image",source:"Test",deviceName:"Mac",fingerprint:UUID().uuidString,representations:["public.png":png]))
        }
        let images = [try image(.red),try image(.blue)], pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally(); ClipReference.localDragIDs = [] }
        XCTAssertTrue(pb.writeObjects(try ClipboardTransfer.dragItems(images)))
        let urls = try XCTUnwrap(pb.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL])
        defer { for url in urls { try? FileManager.default.removeItem(at:url.deletingLastPathComponent()) } }
        XCTAssertEqual(urls.count,2)
        for (url,clip) in zip(urls,images) { XCTAssertEqual(try Data(contentsOf:url),clip.content?.value.representations["public.png"]) }
        XCTAssertEqual(ClipReference.read(pb),images.map(\.id))
        pb.clearContents(); XCTAssertTrue(pb.writeObjects(try ClipboardTransfer.pasteboardItems([text("Caption")]+images)))
        let data = try XCTUnwrap(pb.data(forType:RichClipboard.rtfdType))
        let document = try XCTUnwrap(NSAttributedString(rtfd:data,documentAttributes:nil))
        XCTAssertEqual(RichClipboard.attachmentData(document).count,2)
        XCTAssertTrue(document.string.hasPrefix("Caption"))
    }
    @MainActor func testCommandToggleKeepsFocusPreviewAndPasteInVisibleSelection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); board.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: board, deviceID: "batch")
        let a = UUID(), b = UUID(), c = UUID()
        for (id, value) in [(c, "C"), (b, "B"), (a, "A")] {
            model.change(.insert(try XCTUnwrap(text(value).content?.value)), clip: id)
        }
        let order = model.clips.map(\.id)
        XCTAssertEqual(Set(order), [a, b, c])
        model.selectCard(a)
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [a])
        model.selectCard(b, modifiers: .command)
        XCTAssertEqual(model.marked, [a, b])
        XCTAssertEqual(model.focusedClip?.id, b)
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), order.filter { $0 != c })
        model.selectCard(b, modifiers: .command)
        XCTAssertEqual(model.marked, [a])
        XCTAssertEqual(model.selected, a)
        XCTAssertEqual(model.focusedClip?.id, a)
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [a])
        XCTAssertEqual(model.clipsForDrag(try XCTUnwrap(model.focusedClip)).map(\.id), [a])

        model.selectCard(c, modifiers: .command)
        model.selectCard(b, modifiers: .command)
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), order)
        model.selectCard(b, modifiers: .command)
        let remaining = order.filter { $0 != b }
        XCTAssertEqual(model.selected, remaining.first)
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), remaining)
        model.focusCard(c)
        model.selectCard(a, modifiers: .command)
        XCTAssertEqual(model.selected, c)
        XCTAssertEqual(model.marked, [c])
        model.selectCard(c, modifiers: .command)
        XCTAssertTrue(model.marked.isEmpty)
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [c])

        model.selectCard(b, modifiers: .command)
        XCTAssertTrue(model.cancelMarkedSelection())
        XCTAssertFalse(model.cancelMarkedSelection())
        XCTAssertTrue(model.marked.isEmpty)
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [b])
        model.markAll()
        model.resetResultSelection()
        XCTAssertTrue(model.marked.isEmpty)
        XCTAssertEqual(model.selected, order.first)
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), Array(order.prefix(1)))
        XCTAssertEqual(model.clips.map(\.id), order)
    }

    @MainActor func testSearchAndFilterResetMultiSelectionBeforeKeyboardPaste() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: root); board.releaseGlobally() }
        let model = AppModel(testDirectory: root, pasteboard: board)
        let a = UUID(), b = UUID()
        model.change(.insert(try XCTUnwrap(text("apple orange").content?.value)), clip: a)
        model.change(.insert(try XCTUnwrap(text("orange").content?.value)), clip: b)
        model.markAll()
        model.query = "orange"
        XCTAssertTrue(model.marked.isEmpty)
        XCTAssertEqual(model.clipsForSelectedPaste.count, 1)
        model.markAll()
        model.filter.type = .text
        XCTAssertTrue(model.marked.isEmpty)
        XCTAssertEqual(model.clipsForSelectedPaste.count, 1)
        model.marked = [a]
        let confirmed = model.markedClips.map(\.id)
        model.marked = [b]
        model.changeMarked(.delete, confirmedIDs: confirmed)
        XCTAssertTrue(model.replica.clips[a]?.deleted == true)
        XCTAssertEqual(model.marked, [b])
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id), [b])
    }

    @MainActor func testTransferFailurePreservesExistingClipboardAndSelectionOrderIsShared() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), pb = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at:root); pb.releaseGlobally() }
        let model = AppModel(testDirectory:root,pasteboard:pb)
        for value in ["First","Second","Third"] { model.change(.insert(try XCTUnwrap(text(value).content?.value)),clip:UUID()) }
        model.markAll(); let order = model.markedClips.map(\.id)
        XCTAssertEqual(model.clipsForSelectedPaste.map(\.id),order)
        XCTAssertEqual(model.clipsForDrag(try XCTUnwrap(model.markedClips.first)).map(\.id),order)
        pb.setString("Keep existing clipboard",forType:.string)
        var unavailable = text("Deleted"); unavailable.deleted = true
        XCTAssertFalse(model.copyRecords([unavailable]))
        XCTAssertEqual(pb.string(forType:.string),"Keep existing clipboard")
    }
}
