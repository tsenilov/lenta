import XCTest
@testable import LentaCore

final class GoogleDriveFailureTests: XCTestCase {
    private func failure(_ reason: String, status: Int = 403) throws -> GoogleDriveFailure {
        let body = try JSONSerialization.data(withJSONObject: ["error": ["errors": [["reason": reason]], "message": "private-file-and-token"]])
        return GoogleDriveFailure(statusCode: status, body: body)
    }
    func test403DistinguishesPermissionsStorageAndRequestLimits() throws {
        let permissions = try failure("insufficientFilePermissions")
        XCTAssertFalse(permissions.retryable)
        XCTAssertTrue(permissions.localizedDescription.contains(L10n.tr("Нет доступа к файлу или выбранной папке. Проверьте права и повторно выберите эту папку в настройках синхронизации.")))
        XCTAssertFalse(permissions.localizedDescription.contains("401"))
        XCTAssertTrue(try failure("storageQuotaExceeded").localizedDescription.contains(L10n.tr("На Google Drive закончилось место. Проверьте свободное место в аккаунте.")))
        XCTAssertTrue(try failure("userRateLimitExceeded").retryable)
        XCTAssertTrue(try failure("rateLimitExceeded").retryable)
        XCTAssertFalse(try failure("dailyLimitExceeded").retryable)
        XCTAssertFalse(try failure("appNotAuthorizedToFile").retryable)
    }
    func testStructuredScopeErrorAnd401HaveDifferentActions() throws {
        let body = Data(#"{"error":{"details":[{"reason":"ACCESS_TOKEN_SCOPE_INSUFFICIENT"}]}}"#.utf8)
        let scope = GoogleDriveFailure(statusCode: 403, body: body)
        XCTAssertEqual(scope.reason, "ACCESS_TOKEN_SCOPE_INSUFFICIENT")
        XCTAssertFalse(scope.requiresReauthorization)
        XCTAssertTrue(scope.localizedDescription.contains(L10n.tr("Google не выдал нужное разрешение. Подключите прежний аккаунт заново и подтвердите запрошенный доступ; для обычной папки повторите её выбор.")))
        let unauthorized = GoogleDriveFailure(statusCode: 401, body: Data())
        XCTAssertTrue(unauthorized.localizedDescription.contains(L10n.tr("Авторизация истекла или отозвана. Подключите прежний Google-аккаунт заново в настройках синхронизации.")))
        XCTAssertFalse(unauthorized.retryable)
        XCTAssertTrue(unauthorized.requiresReauthorization)
    }
    func testMalformedAndUnknownErrorsNeverEchoResponseContents() throws {
        for body in [Data("private-token".utf8), Data(#"{"error":{"message":"private-token","errors":[{"reason":"private-token"}]}}"#.utf8)] {
            let error = GoogleDriveFailure(statusCode: 403, body: body)
            XCTAssertNil(error.reason)
            XCTAssertFalse(error.localizedDescription.contains("private-token"))
            XCTAssertTrue(error.localizedDescription.contains(L10n.tr("Google отклонил запрос. Проверьте доступ к выбранной папке и ограничения аккаунта; точная причина в ответе не указана.")))
        }
    }
    func testRetryDelayRejectsNonfiniteNegativeAndUnboundedValues() {
        for text in ["nan", "NaN", "inf", "Infinity", "-1", "not-a-number"] {
            XCTAssertEqual(GoogleDriveFailure.retryDelay(retryAfter: text, attempt: 2), 4)
        }
        XCTAssertEqual(GoogleDriveFailure.retryDelay(retryAfter: "1e100", attempt: 0), 30)
        XCTAssertEqual(GoogleDriveFailure.retryDelay(retryAfter: "0", attempt: 0), 1)
        XCTAssertEqual(GoogleDriveFailure.retryDelay(retryAfter: nil, attempt: Int.max), 30)
        XCTAssertTrue(GoogleDriveFailure(statusCode: 503, body: Data()).retryable)
        XCTAssertTrue(GoogleDriveFailure(statusCode: 429, body: Data()).retryable)
    }

    func testRetryDelayAcceptsEquivalentHTTPDateForms() {
        let now = Date(timeIntervalSince1970: 784_111_757)
        for header in ["20", "Sun, 06 Nov 1994 08:49:37 GMT", "Sunday, 06-Nov-94 08:49:37 GMT",
                       "Sun Nov  6 08:49:37 1994", "Sun Nov 06 08:49:37 1994"] {
            XCTAssertEqual(GoogleDriveFailure.retryDelay(retryAfter: header, attempt: 0, now: { now }), 20, header)
        }
        for header in ["Sun Nov 6 08:49:37 1994", "Monday, 06-Nov-94 08:49:37 GMT",
                       "Sun Nov  6 08:49:37 1994!", "Sunday, 31-Feb-94 08:49:37 GMT"] {
            XCTAssertEqual(GoogleDriveFailure.retryDelay(retryAfter: header, attempt: 2, now: { now }), 4, header)
        }
    }

    func testRFC850TwoDigitYearUsesTheFullFiftyYearBoundary() {
        // At midnight and at a fractional second, the boundary still falls between these two whole seconds.
        for timestamp in [1_772_409_600.0, 1_772_409_600.75] {
            let now = Date(timeIntervalSince1970: timestamp) // 2 March 2026, GMT.
            func delay(_ header: String) -> TimeInterval {
                GoogleDriveFailure.retryDelay(retryAfter: header, attempt: 2, now: { now })
            }
            XCTAssertEqual(delay("Monday, 02-Mar-76 00:00:00 GMT"), 30) // 2076.
            XCTAssertEqual(delay("Tuesday, 02-Mar-76 00:00:01 GMT"), 1) // 1976.
            XCTAssertEqual(delay("Monday, 02-Mar-76 00:00:01 GMT"), 4) // Wrong weekday for 1976.
        }
    }

    func testHTTPDateAtUTCLeapSecond() {
        let now = Date(timeIntervalSince1970: 1_483_228_780) // 23:59:40 GMT before the 2016 leap second.
        for header in ["Sat, 31 Dec 2016 23:59:60 GMT", "Saturday, 31-Dec-16 23:59:60 GMT",
                       "Sat Dec 31 23:59:60 2016"] {
            XCTAssertEqual(GoogleDriveFailure.retryDelay(retryAfter: header, attempt: 0, now: { now }), 20, header)
        }
    }

    func testRetryDelayUsesHTTPDateWithTheExistingClamps() {
        let now = Date(timeIntervalSince1970: 1_445_412_480)
        func delay(_ value: String?, attempt: Int = 2) -> TimeInterval {
            GoogleDriveFailure.retryDelay(retryAfter: value, attempt: attempt, now: { now })
        }

        XCTAssertEqual(delay("Wed, 21 Oct 2015 07:28:20 GMT", attempt: 0), 20)
        XCTAssertEqual(delay("Wed, 21 Oct 2015 07:27:59 GMT"), 1)
        XCTAssertEqual(delay("Wed, 21 Oct 2015 07:28:00 GMT"), 1)
        XCTAssertEqual(delay("Wed, 21 Oct 2015 07:28:31 GMT"), 30)
        XCTAssertEqual(delay("7"), 7)
        XCTAssertEqual(delay("0"), 1)
        XCTAssertEqual(delay("31"), 30)
        XCTAssertEqual(delay(nil), 4)
        for malformed in [
            "not-a-number", "Wed, 21 Oct 2015 07:28:20 UTC",
            "Wed, 21 Oct 2015 07:28:20 GMT extra", "Thu, 21 Oct 2015 07:28:20 GMT"
        ] {
            XCTAssertEqual(delay(malformed), 4, malformed)
        }
    }
}
