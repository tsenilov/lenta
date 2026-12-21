import CoreSpotlight
import XCTest
@testable import Lenta

final class SpotlightNavigationTests: XCTestCase {
    private func activity(_ identifier: Any, type: String = CSSearchableItemActionType) -> NSUserActivity {
        let activity = NSUserActivity(activityType: type)
        activity.userInfo = [CSSearchableItemActivityIdentifier: identifier]
        return activity
    }

    @MainActor func testColdLaunchResolvesOnlyLatestIDWhenHistoryBecomesReady() {
        let navigation = SpotlightNavigation()
        let first = UUID(), last = UUID()
        XCTAssertTrue(navigation.willContinue(CSSearchableItemActionType))
        XCTAssertTrue(navigation.receive(activity(SpotlightIndex.identifier(for: first))))
        XCTAssertTrue(navigation.receive(activity(SpotlightIndex.identifier(for: last))))
        var requests: [UUID] = []
        let fromSpotlight = navigation.start { id in
            requests.append(id)
            return false // Deleted or no longer permitted by the current scope.
        }
        XCTAssertTrue(fromSpotlight)
        XCTAssertEqual(requests, [last])
    }

    @MainActor func testLaunchBetweenAppKitCallbacksWaitsForItemWithoutOpeningHistoryPanel() {
        let navigation = SpotlightNavigation()
        let id = UUID()
        XCTAssertTrue(navigation.willContinue(CSSearchableItemActionType))
        var requests: [UUID] = []
        XCTAssertTrue(navigation.start { requests.append($0); return true })
        XCTAssertTrue(requests.isEmpty)
        XCTAssertTrue(navigation.receive(activity(SpotlightIndex.identifier(for: id))))
        XCTAssertEqual(requests, [id])
    }

    @MainActor func testWarmSelectionRechecksEligibilityEveryTime() {
        let navigation = SpotlightNavigation()
        let id = UUID()
        let selection = activity(SpotlightIndex.identifier(for: id))
        var eligible: UUID? = id
        var previews: [UUID] = []
        XCTAssertFalse(navigation.start { candidate in
            guard eligible == candidate else { return false }
            previews.append(candidate)
            return true
        })
        XCTAssertTrue(navigation.receive(selection))
        eligible = nil
        XCTAssertFalse(navigation.receive(selection))
        XCTAssertEqual(previews, [id])
    }

    @MainActor func testForeignAndMalformedActivitiesNeverRequestPreview() {
        let navigation = SpotlightNavigation()
        let identifier = SpotlightIndex.identifier(for: UUID())
        XCTAssertFalse(navigation.receive(activity(identifier, type: "org.example.other")))
        XCTAssertFalse(navigation.start { _ in XCTFail("Unexpected preview"); return true })
        XCTAssertFalse(navigation.receive(NSUserActivity(activityType: CSSearchableItemActionType)))
        XCTAssertFalse(navigation.receive(activity(42)))
        XCTAssertFalse(navigation.receive(activity("org.example.other.\(UUID().uuidString)")))
        XCTAssertFalse(navigation.receive(activity(identifier + "/extra")))
    }
}
