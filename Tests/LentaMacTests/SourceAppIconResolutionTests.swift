import Foundation
import XCTest
@testable import Lenta

final class SourceAppIconResolutionTests: XCTestCase {
    @MainActor func testKnownBundleIDResolvesByIdentifier() {
        let expected = URL(fileURLWithPath: "/Synthetic/Original.app")
        let result = SourceAppIcon.resolveURL(
            source: "Editor",
            bundleID: "test.original.editor",
            lookupByBundleID: { bundleID in
                XCTAssertEqual(bundleID, "test.original.editor")
                return expected
            },
            lookupByName: { _ in
                XCTFail("A known bundle ID must skip name lookup")
                return nil
            }
        )
        XCTAssertEqual(result, expected)
    }

    @MainActor func testMissingBundleIDMatchDoesNotUseSameNameFromDifferentBundle() {
        let otherApp = (
            name: "Editor",
            bundleID: "test.other.editor",
            url: URL(fileURLWithPath: "/Synthetic/Other.app")
        )
        let originalBundleID = "test.original.editor"
        var lookedUpName = false
        let result = SourceAppIcon.resolveURL(
            source: otherApp.name,
            bundleID: originalBundleID,
            lookupByBundleID: { bundleID in
                XCTAssertEqual(bundleID, originalBundleID)
                return bundleID == otherApp.bundleID ? otherApp.url : nil
            },
            lookupByName: { name in
                lookedUpName = true
                return name == otherApp.name ? otherApp.url : nil
            }
        )
        XCTAssertNil(result)
        XCTAssertFalse(lookedUpName)
    }

    @MainActor func testLegacySourceWithoutBundleIDResolvesByName() {
        let expected = URL(fileURLWithPath: "/Synthetic/Legacy.app")
        let result = SourceAppIcon.resolveURL(
            source: "Legacy Editor",
            bundleID: nil,
            lookupByBundleID: { _ in
                XCTFail("A legacy source has no bundle ID to look up")
                return nil
            },
            lookupByName: { name in
                XCTAssertEqual(name, "Legacy Editor")
                return expected
            }
        )
        XCTAssertEqual(result, expected)
    }
}
