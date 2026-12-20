import SwiftUI
import XCTest
@testable import Lenta

final class ExcludedApplicationsViewTests: XCTestCase {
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
