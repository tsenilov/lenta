import XCTest
@testable import Lenta

final class UpdateDownloadProgressTests: XCTestCase {
    @MainActor func testArchiveSizeLimitCancelsOversizedHeadersAndUnboundedResponses() {
        for header in [true, false] {
            let service = AppUpdateService()
            var cancelled = false
            service.showDownloadInitiated { cancelled = true }
            if header {
                service.showDownloadDidReceiveExpectedContentLength(1_000_000_000)
            } else {
                service.showDownloadDidReceiveData(ofLength: 999_999_999)
                XCTAssertFalse(cancelled)
                service.showDownloadDidReceiveData(ofLength: UInt64.max)
            }
            XCTAssertTrue(cancelled)
            XCTAssertFalse(service.hasInstallOffer)
        }
    }

    @MainActor func testRevisedExpectedLengthImmediatelyUpdatesDeterminateProgress() throws {
        let service = AppUpdateService()
        service.showDownloadInitiated { }
        service.showDownloadDidReceiveExpectedContentLength(100)
        service.showDownloadDidReceiveData(ofLength: 50)
        XCTAssertEqual(try XCTUnwrap(service.progress), 0.5, accuracy: 0.000001)

        service.showDownloadDidReceiveExpectedContentLength(200)
        XCTAssertEqual(try XCTUnwrap(service.progress), 0.25, accuracy: 0.000001)
        XCTAssertEqual(service.downloadedBytes, 50)

        service.showDownloadDidReceiveExpectedContentLength(40)
        XCTAssertEqual(service.progress, 1)
    }

    @MainActor func testUnknownExpectedLengthClearsProgressUntilTotalReturns() throws {
        let service = AppUpdateService()
        service.showDownloadInitiated { }
        service.showDownloadDidReceiveExpectedContentLength(100)
        service.showDownloadDidReceiveData(ofLength: 50)

        service.showDownloadDidReceiveExpectedContentLength(0)
        XCTAssertNil(service.progress)
        service.showDownloadDidReceiveData(ofLength: 25)
        XCTAssertNil(service.progress)

        service.showDownloadDidReceiveExpectedContentLength(200)
        XCTAssertEqual(try XCTUnwrap(service.progress), 0.375, accuracy: 0.000001)
        XCTAssertEqual(service.downloadedBytes, 75)
        XCTAssertEqual(service.stage, "downloading")
    }
}
