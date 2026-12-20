import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LentaCore

private final class LimitTestHTTP: URLProtocol {
    enum Fixture: String {
        case advertisedOversize, actualOversize, exactLimit, delayed

        func request(status: Int = 200) -> URLRequest {
            URLRequest(url:URL(string:"https://example.test/\(status)/\(rawValue)")!)
        }
    }

    override class func canInit(with request:URLRequest)->Bool { true }
    override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
    override func startLoading() {
        if let domain = request.value(forHTTPHeaderField: "Fixture-Domain"),
           let raw = request.value(forHTTPHeaderField: "Fixture-Code"), let code = Int(raw) {
            let details: [String:Any] = [
                NSLocalizedDescriptionKey: "clipboard-fixture refresh_token=refresh-fixture",
                NSLocalizedFailureReasonErrorKey: "Authorization: Bearer bearer-fixture",
                NSURLErrorFailingURLStringErrorKey: "https://example.test/callback?code=oauth-fixture",
                NSUnderlyingErrorKey: NSError(domain:"clipboard-fixture",code:1,userInfo:nil)
            ]
            client?.urlProtocol(self, didFailWithError: NSError(domain: domain, code: code, userInfo: details))
            return
        }
        guard let url = request.url,
              let status = Int(url.deletingLastPathComponent().lastPathComponent),
              let fixture = Fixture(rawValue:url.lastPathComponent) else {
            client?.urlProtocol(self,didFailWithError:URLError(.badURL))
            return
        }
        let headers: [String:String]
        let body: Data
        switch fixture {
        case .advertisedOversize:
            headers = ["Content-Length":"1000"]
            body = Data([1])
        case .actualOversize:
            headers = [:]
            body = Data(repeating:1,count:9)
        case .exactLimit:
            headers = [:]
            body = Data(repeating:2,count:8)
        case .delayed:
            Thread.sleep(forTimeInterval:0.2)
            headers = [:]
            body = Data([1])
        }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers)!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:body); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
final class BoundedHTTPTests: XCTestCase {
    private func transport() -> BoundedHTTP {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [LimitTestHTTP.self]
        return BoundedHTTP(configuration:config)
    }
    func testBoundsAdvertisedAndUnknownLengthBodiesAndAllowsExactLimit() async throws {
        let http = transport()
        do { _ = try await http.data(for:LimitTestHTTP.Fixture.actualOversize.request(),maximumBytes:8); XCTFail("Unknown-length body must stop at the byte budget") } catch { XCTAssertEqual(error as? HistoryError,.oversizedRecord) }
        do { _ = try await http.data(for:LimitTestHTTP.Fixture.advertisedOversize.request(),maximumBytes:8); XCTFail("Advertised excess must be rejected") } catch { XCTAssertEqual(error as? HistoryError,.oversizedRecord) }
        let (data,_) = try await http.data(for:LimitTestHTTP.Fixture.exactLimit.request(),maximumBytes:8); XCTAssertEqual(data.count,8)
    }
    func testOversizedSuccessErrorAppliesOnlyToSuccessfulResponses() async throws {
        enum DocumentError: Error, Equatable { case tooLarge }

        let http = transport()
        for status in [201, 404, 503] {
            for fixture in [LimitTestHTTP.Fixture.advertisedOversize, .actualOversize] {
                let context = "HTTP \(status), \(fixture.rawValue)"
                do {
                    _ = try await http.data(for:fixture.request(status:status), maximumBytes:8,
                                            oversizedSuccessError:DocumentError.tooLarge)
                    XCTFail("Expected a size error for \(context)")
                } catch {
                    if status == 201 {
                        XCTAssertEqual(error as? DocumentError,.tooLarge,context)
                    } else {
                        XCTAssertEqual(error as? HistoryError,.oversizedRecord,context)
                    }
                }

                let (data,response) = try await http.data(for:LimitTestHTTP.Fixture.exactLimit.request(), maximumBytes:8,
                                                         oversizedSuccessError:DocumentError.tooLarge)
                XCTAssertEqual(data,Data(repeating:2,count:8),"Follow-up after \(context)")
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode,200,"Follow-up after \(context)")
            }
        }
    }
    func testTransportFailuresKeepCodesWithoutPrivateDiagnosticPayloads() async throws {
        let http = transport()
        let markers = ["clipboard-fixture", "refresh-fixture", "oauth-fixture", "bearer-fixture"]
        for (domain, code) in [(NSURLErrorDomain, URLError.timedOut.rawValue), ("oauth-fixture", 731)] {
            var request = LimitTestHTTP.Fixture.exactLimit.request()
            request.setValue(domain, forHTTPHeaderField: "Fixture-Domain")
            request.setValue(String(code), forHTTPHeaderField: "Fixture-Code")
            do {
                _ = try await http.data(for:request,maximumBytes:8)
                XCTFail("The transport failure must reach the caller")
            } catch {
                let failure = error as NSError
                XCTAssertEqual(failure.code,code)
                if domain == NSURLErrorDomain { XCTAssertEqual(failure.domain,NSURLErrorDomain) }
                XCTAssertTrue(failure.userInfo.isEmpty)
                let diagnostics = [error.localizedDescription, String(describing:error), String(reflecting:error), failure.domain]
                for marker in markers {
                    XCTAssertFalse(diagnostics.contains { $0.contains(marker) })
                }
            }
        }
    }
    func testCancellationFinishesRequestInsteadOfKeepingContinuationAlive() async throws {
        let http = transport(), request = LimitTestHTTP.Fixture.delayed.request()
        let task = Task { try await http.data(for:request,maximumBytes:8) }
        try await Task.sleep(nanoseconds:20_000_000); task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled request should throw") } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
    }
    func testInitialHTTPIsRejectedBeforeURLProtocolSeesCredentials() async throws {
        var request = URLRequest(url:URL(string:"http://example.test/200/exactLimit")!)
        request.setValue("Bearer must-not-leave",forHTTPHeaderField:"Authorization")
        do {
            _ = try await transport().data(for:request,maximumBytes:8)
            XCTFail("The bounded credential transport must require HTTPS on its initial hop")
        } catch let error as URLError {
            XCTAssertEqual(error.code,.appTransportSecurityRequiresSecureConnection)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
    func testCrossOriginRedirectStripsCredentialsAndRejectsHTTP() throws {
        var request = URLRequest(url:URL(string:"https://other.test/media")!)
        request.setValue("Bearer private",forHTTPHeaderField:"Authorization"); request.setValue("private-cookie",forHTTPHeaderField:"Cookie")
        let redirected = try BoundedHTTP.redirected(request,from:URL(string:"https://source.test/file"))
        XCTAssertNil(redirected.value(forHTTPHeaderField:"Authorization")); XCTAssertNil(redirected.value(forHTTPHeaderField:"Cookie"))
        let same = try BoundedHTTP.redirected(request,from:URL(string:"https://other.test/file"))
        XCTAssertEqual(same.value(forHTTPHeaderField:"Authorization"),"Bearer private")
        request.url = URL(string:"http://other.test/media")
        XCTAssertThrowsError(try BoundedHTTP.redirected(request,from:URL(string:"https://source.test/file")))
    }
    func testCredentialPostsAndStrictRequestsCannotRedirectToAnotherOrigin() throws {
        let original = URL(string:"https://oauth.test/token")!
        var request = URLRequest(url:URL(string:"https://another.test/token")!)
        request.httpMethod = "POST"; request.httpBody = Data("refresh_token=fixture".utf8)
        XCTAssertThrowsError(try BoundedHTTP.redirected(request,from:original))
        request.url = URL(string:"https://oauth.test/new-token")
        XCTAssertEqual(try BoundedHTTP.redirected(request,from:original,sameOriginOnly:true).httpBody,request.httpBody)
        request.httpMethod = "GET"; request.httpBody = nil
        request.url = URL(string:"https://another.test/profile")
        XCTAssertThrowsError(try BoundedHTTP.redirected(request,from:original,sameOriginOnly:true))
        request.url = URL(string:"https://oauth.test:8443/profile")
        XCTAssertThrowsError(try BoundedHTTP.redirected(request,from:original,sameOriginOnly:true))
    }
}
