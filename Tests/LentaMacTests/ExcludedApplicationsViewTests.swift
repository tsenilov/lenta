import SwiftUI
import XCTest
@testable import Lenta

final class ExcludedApplicationsViewTests: XCTestCase {
    @MainActor func testManualDraftKeepsConcurrentRulesAndExplicitRemovals() {
        let a = "org.example.a", b = "org.example.b", c = "org.example.c"
        let remote = [a, b].joined(separator: "\n")
        func merged(_ rows: [String]) -> String {
            ExcludedApplicationsView.proposedList(rows, current: remote, since: a)
        }
        XCTAssertEqual(merged([a]), remote)
        XCTAssertEqual(merged([" " + a, c, c]), remote + "\n" + c)
        XCTAssertEqual(merged([c]), b + "\n" + c)
        XCTAssertEqual(merged([]), b)
        XCTAssertEqual(ExcludedApplicationsView.proposedList([a, c], current: "", since: a), c)
    }

    func testListValidationMatchesPortablePreferences() {
        let rows = (0..<128).map { String(format: "%03d", $0) + String(repeating: "a", count: 252) }
        let limit = rows.joined(separator: "\n")
        XCTAssertEqual(limit.utf8.count, 32767)
        XCTAssertFalse(SharedPreferences.validApplicationID("org.example.one\norg.example.two"))
        XCTAssertTrue(SharedPreferences.validIDs("org.example.one\norg.example.two"))
        XCTAssertTrue(SharedPreferences.validIDs(limit))
        XCTAssertFalse(SharedPreferences.validIDs(limit + "\n"))
        XCTAssertFalse(SharedPreferences.validIDs("app.\u{0}hidden"))
        XCTAssertFalse(SharedPreferences.validIDs("app.\u{202e}hidden"))
    }

    @MainActor private func evaluate(_ view: ExcludedApplicationsView) {
        let host = NSHostingView(rootView: view)
        XCTAssertGreaterThan(host.fittingSize.height, 0)
    }

    @MainActor func testEachExcludedIdentifierResolvesOncePerViewEvaluation() {
        let identifiers = (0..<128).map { "com.example.fixture.app\($0)" }
        var resolutions: [String] = []
        let source = (identifiers + ["  " + identifiers[0] + "  ", ""]).joined(separator: "\n")
        let view = ExcludedApplicationsView(value: .constant(source), resolveApplication: { identifier in
            resolutions.append(identifier)
            return nil
        })

        evaluate(view)
        XCTAssertEqual(resolutions.count, identifiers.count)
        XCTAssertEqual(Set(resolutions), Set(identifiers))
    }

    @MainActor func testReevaluationUsesTheCurrentBindingInsteadOfAnOldCatalog() {
        var value = "com.example.fixture.first"
        var resolutions: [String] = []
        let view = ExcludedApplicationsView(value: Binding(get: { value }, set: { value = $0 }),
                                           resolveApplication: { identifier in
            resolutions.append(identifier)
            return nil
        })

        evaluate(view)
        XCTAssertEqual(resolutions, ["com.example.fixture.first"])
        value = "com.example.fixture.second"
        resolutions.removeAll()
        evaluate(view)
        XCTAssertEqual(resolutions, ["com.example.fixture.second"])
    }
}
