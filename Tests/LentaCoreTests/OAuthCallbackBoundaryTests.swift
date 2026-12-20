import XCTest
@testable import LentaCore

final class OAuthCallbackBoundaryTests: XCTestCase {
    private func request(_ query: String, padding: String = "") -> String {
        "GET /callback?\(query) HTTP/1.1\r\nHost: 127.0.0.1:12345\r\nX-Padding: \(padding)\r\n\r\n"
    }

    func testRequestLimitCountsUTF8Bytes() throws {
        let query = "state=nonce&code=valid"
        let multibyte = "я"
        let remaining = 16384 - request(query, padding: multibyte).utf8.count
        let padding = multibyte + String(repeating: "a", count: remaining)
        let atLimit = request(query, padding: padding)
        let overLimit = request(query, padding: padding + "a")

        XCTAssertEqual(atLimit.utf8.count, 16384)
        XCTAssertEqual(overLimit.utf8.count, 16385)
        XCTAssertLessThanOrEqual(overLimit.count, 16384)
        XCTAssertEqual(try OAuthCallback.parse(atLimit, port: 12345, expectedState: "nonce"), .code("valid"))
        XCTAssertThrowsError(try OAuthCallback.parse(overLimit, port: 12345, expectedState: "nonce")) {
            XCTAssertEqual($0 as? HistoryError, .invalidOperation)
        }
    }

    func testPickedFolderIDLengthLimit() throws {
        let id = String(repeating: "a", count: 256)
        let query = "state=nonce&code=valid&picked_file_ids="
        XCTAssertEqual(try OAuthCallback.pickedFileIDs(request(query + id), port: 12345, expectedState: "nonce"), [id])
        XCTAssertThrowsError(try OAuthCallback.pickedFileIDs(request(query + id + "a"), port: 12345, expectedState: "nonce")) {
            XCTAssertEqual($0 as? HistoryError, .invalidOperation)
        }
    }

    func testRejectsMixedResultAndDuplicateParametersAfterDecoding() {
        for query in ["state=nonce&code=valid&%65rror=access_denied",
                      "state=nonce&%73tate=nonce&code=valid",
                      "state=nonce&code=valid&%63ode=valid"] {
            XCTAssertThrowsError(try OAuthCallback.parse(request(query), port: 12345, expectedState: "nonce"), query) {
                XCTAssertEqual($0 as? HistoryError, .invalidOperation)
            }
        }
    }

    func testRejectsDuplicatePickedFolderParameterAfterDecoding() {
        let query = "state=nonce&code=valid&picked_file_ids=folder&picked%5Ffile%5Fids=folder"
        XCTAssertThrowsError(try OAuthCallback.pickedFileIDs(request(query), port: 12345, expectedState: "nonce")) {
            XCTAssertEqual($0 as? HistoryError, .invalidOperation)
        }
    }
}
