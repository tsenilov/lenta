import AppKit
import XCTest

extension XCTestCase {
    func isolatedPasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard.withUniqueName()
        addTeardownBlock { pasteboard.releaseGlobally() }
        return pasteboard
    }
}
