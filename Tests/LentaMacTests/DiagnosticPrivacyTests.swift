import AppKit
import XCTest
import Sparkle
import LentaCore
@testable import Lenta

final class DiagnosticPrivacyTests: XCTestCase {
    private let payload = "clipboard-fixture\nAuthorization: Bearer bearer-fixture\nrefresh_token=refresh-fixture&code=oauth-fixture"

    private func assertPrivate(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        for marker in ["clipboard-fixture", "Authorization", "bearer-fixture", "refresh-fixture", "oauth-fixture"] {
            XCTAssertFalse(text.contains(marker), file: file, line: line)
        }
    }

    @MainActor func testUpdateMessagesAndReceiptOnlyIncludeDiagnosticCodes() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let service = AppUpdateService(installedVersion: "0.5.36")
        let nested = NSError(domain: payload, code: 14, userInfo: [NSLocalizedDescriptionKey: payload])
        let error = NSError(domain: SUSparkleErrorDomain, code: 77,
                            userInfo: [NSUnderlyingErrorKey: nested, NSLocalizedDescriptionKey: payload])
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: service, delegate: service)
        service.updater(updater, didAbortWithError: error)
        assertPrivate(service.status)
        XCTAssertTrue(service.status.contains("sparkle/77,other/14"))
        service.showUpdaterError(error) {}
        assertPrivate(service.status)
        XCTAssertTrue(service.status.contains("sparkle/77,other/14"))

        var lines: [String] = []
        let exercise = UpdateExercise(service: service, expected: payload, output: file,
                                      downloadOnly: true, diagnostic: { lines.append($0) })
        service.setDriverStatus(payload)
        for stage in ["error", payload] {
            service.stage = stage
            let success = await exercise.finishDownloadOnly()
            XCTAssertFalse(success)
            let data = try Data(contentsOf: file)
            assertPrivate(String(decoding: data, as: UTF8.self))
            let report = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(report["status"] as? String, stage == "error" ? "sparkle/77,other/14" : "unknown")
            XCTAssertEqual(report["expectedVersion"] as? String, "unknown")
            XCTAssertEqual(report["fromVersion"] as? String, "0.5.36")
        }
        assertPrivate(lines.joined())
    }

    @MainActor func testClipboardFileErrorHidesNameAndDescription() {
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString("file:///tmp/clipboard-fixture.pdf", forType: .fileURL))
        var notices: [String] = []
        let result = RichClipboard.read(items: [item], fileMetadata: { _ in
            throw NSError(domain: NSCocoaErrorDomain, code: 257, userInfo: [NSLocalizedDescriptionKey: payload])
        }) { notices.append($0) }
        XCTAssertEqual(result.skippedCount, 1)
        XCTAssertTrue(notices.joined().contains("cocoa/257"))
        assertPrivate(notices.joined())
    }

    @MainActor func testPermissionCopyReplacesClipboardWithMarkedDiagnostics() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setString(payload, forType: .string))
        let permission = PastePermission(accessibility: { false }, preflight: { true })
        permission.copyDiagnostics(to: board)
        XCTAssertEqual(board.string(forType: .string), permission.diagnosticText)
        XCTAssertEqual(board.string(forType: .init("org.lenta.internal")), "1")
        XCTAssertTrue(permission.diagnosticText.contains("EventPosting: true"))
        assertPrivate(permission.diagnosticText)
    }

    func testDriveResponseKeepsOnlyKnownReasonAndStatus() throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "error": ["message": payload, "errors": [["reason": payload], ["reason": "rateLimitExceeded"]]]
        ])
        let failure = GoogleDriveFailure(statusCode: 403, body: body)
        assertPrivate(failure.localizedDescription)
        XCTAssertTrue(failure.localizedDescription.contains("403"))
        XCTAssertTrue(failure.localizedDescription.contains("rateLimitExceeded"))
    }
}
