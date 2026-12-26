import XCTest
import AppKit
import PDFKit
import LentaCore
@testable import Lenta

final class ThumbnailTests: XCTestCase {
    private final class CountingQueue: OperationQueue, @unchecked Sendable {
        private let submissionsLock = NSLock()
        private var count = 0

        var submissions: Int { submissionsLock.withLock { count } }

        override func addOperation(_ operation: Operation) {
            submissionsLock.withLock { count += 1 }
            super.addOperation(operation)
        }
    }

    @MainActor private func fixture(width: CGFloat, height: CGFloat) throws -> (NSImage,Data) {
        let image = NSImage(size:NSSize(width:width,height:height)); image.lockFocus()
        NSColor.orange.setFill(); NSRect(x:0,y:0,width:width,height:height).fill(); image.unlockFocus()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(image.tiffRepresentation)))
        return (image,try XCTUnwrap(bitmap.representation(using:.png,properties:[:])))
    }
    @MainActor func testAsyncImagePreviewIsBoundedAndFingerprintInvalidatesCache() async throws {
        let id = UUID(), (_,landscape) = try fixture(width:2400,height:1200), (_,portrait) = try fixture(width:400,height:1200)
        var content = ClipContent(kind:.image,text:"Image",source:"Test",deviceName:"Mac",fingerprint:"landscape",representations:["public.png":landscape])
        let firstImage = await ClipThumbnail.image(id:id,content:content)
        let first = try XCTUnwrap(firstImage)
        XCTAssertLessThanOrEqual(max(first.size.width,first.size.height),600)
        XCTAssertEqual(first.size.width/first.size.height,2,accuracy:0.02)
        content.fingerprint = "portrait"; content.representations = ["public.png":portrait]
        let changedImage = await ClipThumbnail.image(id:id,content:content)
        let changed = try XCTUnwrap(changedImage)
        XCTAssertEqual(changed.size.width/changed.size.height,1.0/3.0,accuracy:0.02)
    }

    @MainActor func testLargePreviewUsesItsOwnResolutionAndDoesNotEvictTheThumbnail() async throws {
        let (_, png) = try fixture(width: 6144, height: 256)
        let content = ClipContent(kind: .image, text: "Landscape", source: "Fixture", deviceName: "Test",
                                  fingerprint: "large-preview", representations: ["public.png": png])
        let queue = CountingQueue()
        let decoder = ClipThumbnail(queue: queue)
        let id = UUID()
        let smallResult = await decoder.lookupImage(id: id, content: content)
        let small = try XCTUnwrap(smallResult)
        let previewResult = await decoder.lookupImage(id: id, content: content, resolution: .preview)
        let preview = try XCTUnwrap(previewResult)
        XCTAssertLessThanOrEqual(small.size.width, 600)
        XCTAssertGreaterThan(preview.size.width, small.size.width)
        XCTAssertLessThanOrEqual(preview.size.width, 4096)
        XCTAssertEqual(preview.size.width / preview.size.height, 24, accuracy: 0.2)

        let warmThumbnail = await decoder.lookupImage(id: id, content: content)
        XCTAssertTrue(warmThumbnail === small)
        _ = await decoder.lookupImage(id: id, content: content, resolution: .preview)
        XCTAssertEqual(queue.submissions, 3, "The full preview must not remain in the cache after display")
    }
    @MainActor func testLaterPDFProvidesThumbnailWhenNoBitmapExists() async throws {
        let (pageImage, _) = try fixture(width: 120, height: 40)
        let document = PDFDocument()
        document.insert(try XCTUnwrap(PDFPage(image: pageImage)), at: 0)
        let pdf = try XCTUnwrap(document.dataRepresentation())
        let pdfItem = ClipItem(representations: ["com.adobe.pdf": pdf])
        var content = ClipContent(kind: .text, text: "Caption", source: "Test", deviceName: "Mac",
                                  fingerprint: "caption-and-pdf", additionalItems: [pdfItem])
        let id = UUID()
        var replica = Replica(device: "Mac")
        replica.make(.insert(content), clipID: id)
        var filter = ClipFilter()
        filter.type = .files
        XCTAssertTrue(filter.matches(try XCTUnwrap(replica.clips[id])))
        let preview = await ClipThumbnail.image(id: id, content: content)
        let size = try XCTUnwrap(preview).size
        XCTAssertEqual(size.width / size.height, 3, accuracy: 0.02)

        let (_, bitmap) = try fixture(width: 40, height: 120)
        content.representations = ["public.png": bitmap]
        content.fingerprint = "bitmap-and-pdf"
        let mixed = await ClipThumbnail.image(id: id, content: content)
        let bitmapSize = try XCTUnwrap(mixed).size
        XCTAssertEqual(bitmapSize.width / bitmapSize.height, 1.0 / 3.0, accuracy: 0.02)
    }

    @MainActor func testNegativeThumbnailCacheIsScopedToFingerprint() async throws {
        let id = UUID()
        var content = ClipContent(kind:.image,text:"Malformed",source:"Test",deviceName:"Mac",fingerprint:"bad",representations:["public.png":Data([0x89,0x50,0x4E,0x47,0x00])])
        let failedImage = await ClipThumbnail.image(id:id,content:content)
        XCTAssertNil(failedImage)

        let (_,validPNG) = try fixture(width:32,height:16)
        content.fingerprint = "valid"
        content.representations = ["public.png":validPNG]
        let recoveredImage = await ClipThumbnail.image(id:id,content:content)
        let recovered = try XCTUnwrap(recoveredImage)
        XCTAssertEqual(recovered.size.width/recovered.size.height,2.0,accuracy:0.02)
    }

    @MainActor func testRotatedPDFUsesDisplayedPageDimensions() async throws {
        let (image, _) = try fixture(width: 900, height: 300)
        for rotation in [90, 180, 270] {
            let document = PDFDocument()
            let page = try XCTUnwrap(PDFPage(image: image))
            page.rotation = rotation
            document.insert(page, at: 0)
            let bytes = try XCTUnwrap(document.dataRepresentation())
            let content = ClipContent(kind: .files, text: "Rotated.pdf", source: "Test", deviceName: "Mac",
                                      fingerprint: "pdf-\(rotation)", representations: ["com.adobe.pdf": bytes])
            let result = await ClipThumbnail.image(id: UUID(), content: content)
            let size = try XCTUnwrap(result).size
            XCTAssertEqual(max(size.width, size.height), 600)
            XCTAssertEqual(size.width / size.height, rotation == 180 ? 3 : 1.0 / 3.0, accuracy: 0.02)
        }
    }

    @MainActor func testPDFPreviewFitsAndCancelledRequestCanBeRetried() async throws {
        let id = UUID(), (image,_) = try fixture(width:1200,height:400), document = PDFDocument()
        document.insert(try XCTUnwrap(PDFPage(image:image)),at:0)
        let content = ClipContent(kind:.files,text:"Document.pdf",source:"Test",deviceName:"Mac",fingerprint:"pdf",representations:["com.adobe.pdf":try XCTUnwrap(document.dataRepresentation())])
        let task = Task { @MainActor in await ClipThumbnail.image(id:id,content:content) }
        task.cancel()
        let cancelled = await task.value; XCTAssertNil(cancelled)
        let resultImage = await ClipThumbnail.image(id:id,content:content)
        let result = try XCTUnwrap(resultImage)
        XCTAssertLessThanOrEqual(max(result.size.width,result.size.height),600)
        XCTAssertEqual(result.size.width/result.size.height,3,accuracy:0.02)
    }

    @MainActor func testConcurrentColdRequestsShareOneDecodeAndCancelIndependently() async throws {
        let (_, png) = try fixture(width: 64, height: 32)
        let content = ClipContent(kind: .image, text: "Image", source: "Test", deviceName: "Mac",
                                  fingerprint: "shared", representations: ["public.png": png])
        let queue = CountingQueue()
        queue.isSuspended = true
        defer { queue.isSuspended = false }
        let decoder = ClipThumbnail(queue: queue)
        let id = UUID()
        let joined = expectation(description: "Eight waiting requests")
        joined.expectedFulfillmentCount = 8
        let finished = expectation(description: "One caller returns while the decoder is suspended")
        let callers = (0..<8).map { index in
            Task {
                let image = await decoder.lookupImage(id: id, content: content) { joined.fulfill() }
                if index == 0 { finished.fulfill() }
                return image
            }
        }

        await fulfillment(of: [joined], timeout: 2)
        XCTAssertEqual(queue.submissions, 1)
        callers[0].cancel()
        await fulfillment(of: [finished], timeout: 2)
        queue.isSuspended = false

        let cancelled = await callers[0].value
        XCTAssertNil(cancelled)
        var images: [NSImage] = []
        for caller in callers.dropFirst() {
            if let image = await caller.value { images.append(image) }
        }
        XCTAssertEqual(images.count, 7)
        let warm = await decoder.lookupImage(id: id, content: content)
        XCTAssertTrue(images.allSatisfy { $0 === warm })
        XCTAssertEqual(queue.submissions, 1)
    }

    @MainActor func testLastCancelledWaiterAllowsSameKeyRetry() async throws {
        let (_, png) = try fixture(width: 64, height: 32)
        let content = ClipContent(kind: .image, text: "Image", source: "Test", deviceName: "Mac",
                                  fingerprint: "retry", representations: ["public.png": png])
        let queue = CountingQueue()
        queue.maxConcurrentOperationCount = 1
        queue.isSuspended = true
        defer { queue.isSuspended = false }
        let decoder = ClipThumbnail(queue: queue)
        let id = UUID()
        let joined = expectation(description: "First flight registered")
        let finished = expectation(description: "Last waiter returns while decoding is suspended")
        let first = Task {
            let image = await decoder.lookupImage(id: id, content: content) { joined.fulfill() }
            finished.fulfill()
            return image
        }
        await fulfillment(of: [joined], timeout: 2)
        first.cancel()
        await fulfillment(of: [finished], timeout: 2)

        let retryJoined = expectation(description: "Same-key retry registered")
        let retry = Task { await decoder.lookupImage(id: id, content: content) { retryJoined.fulfill() } }
        await fulfillment(of: [retryJoined], timeout: 2)
        XCTAssertEqual(queue.submissions, 2)
        queue.isSuspended = false
        let abandoned = await first.value
        let recovered = await retry.value
        XCTAssertNil(abandoned)
        XCTAssertNotNil(recovered)
    }

    @MainActor func testDistinctFingerprintsWithTheSameIDReceiveTheirOwnImages() async throws {
        let (_, landscape) = try fixture(width: 64, height: 32)
        let (_, portrait) = try fixture(width: 32, height: 64)
        let old = ClipContent(kind: .image, text: "Image", source: "Test", deviceName: "Mac",
                              fingerprint: "landscape", representations: ["public.png": landscape])
        var updated = old
        updated.fingerprint = "portrait"
        updated.representations = ["public.png": portrait]
        let queue = CountingQueue()
        queue.isSuspended = true
        defer { queue.isSuspended = false }
        let decoder = ClipThumbnail(queue: queue)
        let id = UUID()
        let joined = expectation(description: "Both fingerprints registered")
        joined.expectedFulfillmentCount = 2
        let first = Task { await decoder.lookupImage(id: id, content: old) { joined.fulfill() } }
        let latest = Task { await decoder.lookupImage(id: id, content: updated) { joined.fulfill() } }

        await fulfillment(of: [joined], timeout: 2)
        XCTAssertEqual(queue.submissions, 2)
        queue.isSuspended = false
        let firstImage = await first.value
        let latestImage = await latest.value
        let firstSize = try XCTUnwrap(firstImage).size
        let latestSize = try XCTUnwrap(latestImage).size
        XCTAssertEqual(firstSize.width / firstSize.height, 2, accuracy: 0.02)
        XCTAssertEqual(latestSize.width / latestSize.height, 0.5, accuracy: 0.02)
        let cachedLatest = await decoder.lookupImage(id: id, content: updated)
        XCTAssertTrue(cachedLatest === latestImage)
        XCTAssertEqual(queue.submissions, 2)
    }

    @MainActor func testFailureCapacityKeepsRecentMisses() async {
        let queue = CountingQueue()
        var clock = Date(timeIntervalSince1970: 100)
        let decoder = ClipThumbnail(queue: queue, now: { clock })
        let invalid = ClipContent(kind: .image, text: "Fixture", source: "Test", deviceName: "Mac",
                                  fingerprint: "unreadable", representations: ["public.png": Data([0, 1, 2])])
        let ids = (0...256).map { _ in UUID() }
        for id in ids {
            let image = await decoder.lookupImage(id: id, content: invalid)
            XCTAssertNil(image)
            clock.addTimeInterval(0.125)
        }
        XCTAssertEqual(queue.submissions, 257)

        let recent = await decoder.lookupImage(id: ids[255], content: invalid)
        XCTAssertNil(recent)
        XCTAssertEqual(queue.submissions, 257, "The newest miss must remain cached after the first overflow")

        let oldest = await decoder.lookupImage(id: ids[0], content: invalid)
        XCTAssertNil(oldest)
        XCTAssertEqual(queue.submissions, 258, "The oldest miss makes room for a new entry")
    }

    @MainActor func testFailedDecodeExpiresAtSixtySecondsWithoutBlockingNewFingerprint() async throws {
        let (_, png) = try fixture(width: 32, height: 64)
        let invalid = ClipContent(kind: .image, text: "Image", source: "Test", deviceName: "Mac",
                                  fingerprint: "unreadable", representations: ["public.png": Data([0, 1, 2])])
        var updated = invalid
        updated.fingerprint = "readable"
        updated.representations = ["public.png": png]
        let queue = CountingQueue()
        var clock = Date(timeIntervalSince1970: 100)
        let decoder = ClipThumbnail(queue: queue, now: { clock })
        let id = UUID()

        let missing = await decoder.lookupImage(id: id, content: invalid)
        XCTAssertNil(missing)
        XCTAssertEqual(queue.submissions, 1)
        clock.addTimeInterval(59)
        let cachedMiss = await decoder.lookupImage(id: id, content: invalid)
        XCTAssertNil(cachedMiss)
        XCTAssertEqual(queue.submissions, 1)
        let fresh = await decoder.lookupImage(id: id, content: updated)
        XCTAssertNotNil(fresh)
        XCTAssertEqual(queue.submissions, 2)
        clock.addTimeInterval(1)
        let expiredMiss = await decoder.lookupImage(id: id, content: invalid)
        XCTAssertNil(expiredMiss)
        XCTAssertEqual(queue.submissions, 3)
    }
}
