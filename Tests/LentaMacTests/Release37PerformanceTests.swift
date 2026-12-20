import Foundation
import XCTest
import LentaCore
@testable import Lenta

final class Release37PerformanceTests: XCTestCase {
    func testLargeHistorySmartFiltersAndDuplicateScan() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var replica = Replica(device: "mac")
        var protectedIDs = Set<UUID>()
        var expectedAll = Set<UUID>(), expectedAny = Set<UUID>()
        var expectedCopies = [UUID: Set<UUID>]()
        let cases = [
            ("docs.example.org", "A", true, true),
            ("notexample.org", "B", false, true),
            ("example.net", "C", false, true),
            ("ads.example.org", "A", false, false),
            ("example.org", "D", false, false)
        ]
        for index in 0..<4_000 {
            let (host, source, all, any) = cases[index % cases.count]
            let text = "https://\(host)/item/\(index)"
            let ids = [UUID(), UUID(), UUID()]
            for (offset, id) in ids.enumerated() {
                let content = ClipContent(kind: .link, text: text, source: "Browser", deviceName: "Mac",
                                          copiedAt: now.addingTimeInterval(Double(offset) - 3),
                                          fingerprint: text, representations: ["public.url": Data(text.utf8)],
                                          sourceBundleID: source)
                replica.make(.insert(content), clipID: id)
                if all { expectedAll.insert(id) }
                if any { expectedAny.insert(id) }
            }
            if index.isMultiple(of: 2) {
                protectedIDs.insert(ids[0])
                expectedCopies[ids[0]] = [ids[1], ids[2]]
            } else {
                expectedCopies[ids[2]] = [ids[0], ids[1]]
            }
        }

        let history = Array(replica.clips.values)
        XCTAssertEqual(history.count, 12_000)
        var rule = SmartCollection(name: "Links", query: "", filter: ClipFilter())
        rule.conditions.sources = ["A", "B"]
        rule.conditions.excludedSources = ["D"]
        rule.conditions.domains = "example.org, example.net"
        rule.conditions.excludedDomains = "ads.example.org"
        let clock = ContinuousClock()
        for any in [false, true] {
            rule.conditions.any = any
            let filter = rule.smartFilter
            XCTAssertTrue(filter.valid)
            let start = clock.now
            let matches = history.filter { filter.matches($0, now: now) }
            print("SmartFilter any=\(any), \(history.count) clips, \(matches.count) matches in \(start.duration(to: clock.now))")
            XCTAssertEqual(Set(matches.map(\.id)), any ? expectedAny : expectedAll)
        }

        let start = clock.now
        let groups = try await HistoryStorage.DuplicateGroup.scan(history, device: "mac", protectedIDs: protectedIDs)
        print("Duplicate scan, \(history.count) clips, \(groups.count) groups in \(start.duration(to: clock.now))")
        XCTAssertEqual(groups.count, expectedCopies.count)
        for group in groups {
            XCTAssertEqual(group.count, 3)
            XCTAssertEqual(group.copies.count, 2)
            XCTAssertEqual(Set(group.copies.map(\.id)), try XCTUnwrap(expectedCopies.removeValue(forKey: group.id)))
        }
        XCTAssertTrue(expectedCopies.isEmpty)
    }
}
