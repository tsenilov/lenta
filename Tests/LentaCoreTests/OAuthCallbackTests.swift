import XCTest
@testable import LentaCore

final class OAuthCallbackTests: XCTestCase {
    private func request(_ target: String, host: String = "127.0.0.1:12345", method: String = "GET") -> String {
        "\(method) \(target) HTTP/1.1\r\nHost: \(host)\r\n\r\n"
    }
    func testAcceptsOneCodeAndDecodesPercentEncoding() throws {
        XCTAssertEqual(try OAuthCallback.parse(request("/callback?state=nonce&code=a%2Bb%2Fc"), port: 12345, expectedState: "nonce"), .code("a+b/c"))
    }
    func testValidStateDenialIsNotAnAuthorizationCode() throws {
        XCTAssertEqual(try OAuthCallback.parse(request("/callback?state=nonce&error=access_denied"), port: 12345, expectedState: "nonce"), .denied)
    }
    func testRejectsWrongStateAndAmbiguousQuery() {
        for target in ["/callback?state=other&code=c", "/callback?state=nonce&state=other&code=c",
                       "/callback?state=nonce&code=a&code=b", "/callback?state=nonce&code=a&error=denied",
                       "/callback?state=nonce&code=", "/callback?code=a"] {
            XCTAssertThrowsError(try OAuthCallback.parse(request(target), port: 12345, expectedState: "nonce"))
        }
    }
    func testRejectsUnexpectedOriginPathAndMethod() {
        for value in [request("/callback?state=nonce&code=c", host: "evil.invalid:12345"),
                      request("/callback?state=nonce&code=c", host: "127.0.0.1:12344"),
                      request("/callback?state=nonce&code=c", method: "POST"),
                      request("/other?state=nonce&code=c"),
                      request("https://evil.invalid/callback?state=nonce&code=c"),
                      request("/callback?state=nonce&code=c", host: "127.0.0.1:12345\r\nHost: other")] {
            XCTAssertThrowsError(try OAuthCallback.parse(value, port: 12345, expectedState: "nonce"))
        }
    }
    func testNativePickerRequiresValidCallbackAndSingleSafeFolderID() throws {
        let valid = "GET /callback?state=s&code=c&picked_file_ids=folder_123 HTTP/1.1\r\nHost: 127.0.0.1:9999\r\n\r\n"
        XCTAssertEqual(try OAuthCallback.pickedFileIDs(valid, port: 9999, expectedState: "s"), ["folder_123"])
        XCTAssertThrowsError(try OAuthCallback.pickedFileIDs(valid, port: 9999, expectedState: "wrong"))
        XCTAssertThrowsError(try OAuthCallback.pickedFileIDs(valid.replacingOccurrences(of: "folder_123", with: "one,two"), port: 9999, expectedState: "s"))
        XCTAssertThrowsError(try OAuthCallback.pickedFileIDs(valid.replacingOccurrences(of: "folder_123", with: "../path"), port: 9999, expectedState: "s"))
    }

}
