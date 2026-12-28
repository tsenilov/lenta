import AppKit
import VisionKit
import XCTest
@testable import Lenta

@MainActor final class LiveTextFallbackTests: XCTestCase {
    private func fixture() -> NSImage {
        let image = NSImage(size: NSSize(width: 800, height: 220))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: image.size).fill()
        ("LENTA PREVIEW" as NSString).draw(at: NSPoint(x: 40, y: 75),
            withAttributes: [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black])
        image.unlockFocus()
        return image
    }

    func testNativeErrorReturnsExactSelectableTextBelowImage() async throws {
        let result = try await NativeTextRecognition.analyze(fixture()) { _ in
            throw NSError(domain: "E5RT", code: 13)
        }
        XCTAssertNil(result.native)
        XCTAssertTrue(result.hasResults(for: .text))
        XCTAssertFalse(result.hasResults(for: .machineReadableCode))
        XCTAssertEqual(result.transcript, "LENTA PREVIEW")

        let view = FittedPreviewImageView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        view.showTranscript(result.transcript)
        view.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(view.subviews.compactMap { $0 as? NSScrollView }.first)
        let editor = try XCTUnwrap(scroll.documentView as? NSTextView)
        XCTAssertEqual(editor.string, "LENTA PREVIEW")
        XCTAssertTrue(editor.isSelectable)
        XCTAssertFalse(editor.isEditable)
        XCTAssertGreaterThan(scroll.frame.height, 0)
        XCTAssertLessThanOrEqual(scroll.frame.maxY, view.imageView.frame.minY)
        let coordinator = LiveTextPreviewImage.Coordinator()
        coordinator.view = view
        coordinator.reset()
        XCTAssertNil(scroll.superview)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.imageView.frame, view.bounds)
    }

    func testTimeoutIgnoresUncooperativeNativeRequest() async throws {
        let result = try await NativeTextRecognition.analyze(fixture(), timeout: .milliseconds(50)) { _ in
            try await Task.sleep(for: .seconds(10))
            throw CocoaError(.featureUnsupported)
        }
        XCTAssertNil(result.native)
        XCTAssertEqual(result.transcript, "LENTA PREVIEW")
    }

    func testClosingPreviewCancelsWithoutFallback() async throws {
        let image = fixture()
        let task = Task {
            try await NativeTextRecognition.analyze(image) { _ in
                try await Task.sleep(for: .seconds(10))
                throw CocoaError(.featureUnsupported)
            }
        }
        await Task.yield()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled preview returned a result")
        } catch is CancellationError {}
    }
}
