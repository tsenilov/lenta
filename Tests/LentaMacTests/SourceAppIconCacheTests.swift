import AppKit
import XCTest
@testable import Lenta

final class SourceAppIconCacheTests: XCTestCase {
    @MainActor
    func testCapacityEvictsOnlyTheLeastRecentlyUsedMiss() {
        let cache = SourceAppIconCache()
        let date = Date(timeIntervalSince1970: 0)
        var lookups: [String: Int] = [:]
        func lookup(_ key: String) {
            XCTAssertNil(cache.icon(for: key, now: { date }) {
                lookups[key, default: 0] += 1
                return nil
            })
        }

        for number in 0..<256 { lookup("app-\(number)") }
        lookup("app-0")
        lookup("new-app")
        lookup("app-0")
        lookup("new-app")
        lookup("app-255")
        lookup("app-1")

        XCTAssertEqual(lookups["app-0"], 1)
        XCTAssertEqual(lookups["app-255"], 1)
        XCTAssertEqual(lookups["new-app"], 1)
        XCTAssertEqual(lookups["app-1"], 2)
        XCTAssertEqual(lookups.values.reduce(0, +), 258)
    }

    @MainActor
    func testCacheHitsDoNotExtendTheLifetimeOfAFailedLookup() {
        let cache = SourceAppIconCache()
        var date = Date(timeIntervalSince1970: 0)
        var receivedIcon: NSImage?
        var lookups = 0
        func lookup() -> NSImage? {
            cache.icon(for: "app", now: { date }) {
                lookups += 1
                return receivedIcon
            }
        }

        XCTAssertNil(lookup())
        date = Date(timeIntervalSince1970: 59)
        XCTAssertNil(lookup())
        XCTAssertEqual(lookups, 1)

        date = Date(timeIntervalSince1970: 60)
        XCTAssertNil(lookup())
        XCTAssertEqual(lookups, 2)
        receivedIcon = NSImage(size: NSSize(width: 32, height: 32))

        date = Date(timeIntervalSince1970: 119)
        XCTAssertNil(lookup())
        XCTAssertEqual(lookups, 2)
        date = Date(timeIntervalSince1970: 120)
        XCTAssertTrue(lookup() === receivedIcon)
        XCTAssertTrue(lookup() === receivedIcon)
        XCTAssertEqual(lookups, 3)
    }

    @MainActor
    func testExpiredMissRefreshAtCapacityPreservesOtherMisses() {
        let cache = SourceAppIconCache()
        var date = Date(timeIntervalSince1970: 0)
        var lookups = 0
        func lookup(_ key: String) {
            XCTAssertNil(cache.icon(for: key, now: { date }) {
                lookups += 1
                return nil
            })
        }

        lookup("old-miss")
        date = Date(timeIntervalSince1970: 1)
        for number in 1..<256 { lookup("app-\(number)") }

        date = Date(timeIntervalSince1970: 60)
        lookup("old-miss")
        lookup("old-miss")
        lookup("app-1")
        lookup("app-255")
        XCTAssertEqual(lookups, 257)
    }
}
