import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LentaCore

final class BoundedHTTPRedirectPortTests: XCTestCase {
    private func downloadRequest(to url: URL) -> URLRequest {
        var request = URLRequest(url:url)
        request.httpMethod = "GET"
        request.setValue("Bearer fixture",forHTTPHeaderField:"Authorization")
        request.setValue("session=fixture",forHTTPHeaderField:"Cookie")
        request.setValue("application/octet-stream",forHTTPHeaderField:"Accept")
        return request
    }

    func testHostCaseAndExplicitDefaultHTTPSPortPreserveRequest() throws {
        let implicit = URL(string:"https://UPDATES.example.test/release")!
        let explicit = URL(string:"https://updates.example.test:443/release")!
        for (origin, destination) in [(implicit, explicit), (explicit, implicit)] {
            let request = downloadRequest(to:destination)
            let headers = request.allHTTPHeaderFields
            for strict in [false, true] {
                let redirected = try BoundedHTTP.redirected(request,from:origin,sameOriginOnly:strict)
                XCTAssertEqual(redirected.url,destination)
                XCTAssertEqual(redirected.httpMethod,"GET")
                XCTAssertEqual(redirected.allHTTPHeaderFields,headers)
            }
            XCTAssertEqual(request.url,destination)
            XCTAssertEqual(request.httpMethod,"GET")
            XCTAssertEqual(request.allHTTPHeaderFields,headers)
        }
    }

    func testHTTPSPortChangeStripsOnlyPrivateHeadersWithoutMutatingRequest() throws {
        let origin = URL(string:"https://updates.example.test/release")!
        let destination = URL(string:"https://updates.example.test:8443/release")!
        let request = downloadRequest(to:destination)
        let headers = request.allHTTPHeaderFields

        let redirected = try BoundedHTTP.redirected(request,from:origin)
        XCTAssertEqual(redirected.url,destination)
        XCTAssertEqual(redirected.httpMethod,"GET")
        XCTAssertNil(redirected.value(forHTTPHeaderField:"Authorization"))
        XCTAssertNil(redirected.value(forHTTPHeaderField:"Cookie"))
        XCTAssertEqual(redirected.value(forHTTPHeaderField:"Accept"),"application/octet-stream")
        XCTAssertEqual(request.allHTTPHeaderFields,headers)

        XCTAssertThrowsError(try BoundedHTTP.redirected(request,from:origin,sameOriginOnly:true)) { error in
            XCTAssertEqual((error as? URLError)?.code,.redirectToNonExistentLocation)
        }
        XCTAssertEqual(request.url,destination)
        XCTAssertEqual(request.httpMethod,"GET")
        XCTAssertEqual(request.allHTTPHeaderFields,headers)
    }
}
