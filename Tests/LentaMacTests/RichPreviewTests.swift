import AppKit
import XCTest
@testable import Lenta

final class RichPreviewTests: XCTestCase {
    @MainActor func testWidthReflowKeepsUTF16SelectionAndRefitsImage() throws {
        _ = NSApplication.shared
        let view = RichPreviewScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 240))
        let previewText = "Introduction 🐈 plus selected 🧪 text and some more words."
        let selection = (previewText as NSString).range(of: "selected 🧪 text")
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: NSSize(width: 600, height: 100))
        let content = NSMutableAttributedString(string: previewText)
        content.append(NSAttributedString(attachment: attachment))
        view.source = content
        view.fitDocument()
        let attachmentIndex = content.length - 1
        let first = try XCTUnwrap(view.text.textStorage?.attribute(.attachment, at: attachmentIndex,
                                                                   effectiveRange: nil) as? NSTextAttachment)
        view.text.setSelectedRange(selection)
        XCTAssertEqual(view.text.selectedRange(), selection)

        view.frame.size.width = 490
        view.layout()
        let resized = try XCTUnwrap(view.text.textStorage?.attribute(.attachment, at: attachmentIndex,
                                                                     effectiveRange: nil) as? NSTextAttachment)
        XCTAssertGreaterThan(resized.bounds.width, first.bounds.width)
        XCTAssertLessThan(resized.bounds.width, 600)
        XCTAssertEqual(view.text.selectedRange(), selection)
    }

    @MainActor func testReplacementDocumentDoesNotReusePreviousSelection() {
        _ = NSApplication.shared
        let view = RichPreviewScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 240))
        view.source = NSAttributedString(string: "Select a section from this first document.")
        view.fitDocument()
        let old = NSRange(location: 7, length: 9)
        view.text.setSelectedRange(old)

        let newText = "A separate document long enough to retain the old range if misapplied."
        view.source = NSAttributedString(string: newText)
        view.fitDocument()
        XCTAssertEqual(view.text.string, newText)
        XCTAssertEqual(view.text.selectedRange().length, 0)
    }
}
