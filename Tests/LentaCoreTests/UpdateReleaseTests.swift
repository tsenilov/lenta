import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import LentaCore

final class UpdateReleaseTests: XCTestCase {
    func testNumericVersionOrdering() {
        XCTAssertLessThan(ReleaseVersion("0.2.9")!, ReleaseVersion("0.2.10")!)
        XCTAssertLessThan(ReleaseVersion("0.9.0")!, ReleaseVersion("1.0.0")!)
        for value in ["", "01.2.3", "1.02.3", "1.2", "1.2.3.4", "v1.2.3", "1.2.3-beta", "1.-2.3", "1.2.x", "1..3"] { XCTAssertNil(ReleaseVersion(value)) }
    }
    func testPublicChannelUsesOnlyCanonicalReleaseAssetAddresses() {
        let releases = "https://api.github.com/repos/tsenilov/lenta/releases"
        XCTAssertEqual(LentaUpdateChannel.latest.absoluteString, releases + "/latest")
        XCTAssertEqual(LentaUpdateChannel.assetURL(123).absoluteString, releases + "/assets/123")
        XCTAssertTrue(LentaUpdateChannel.isAssetURL(LentaUpdateChannel.assetURL(123)))
        for value in ["http://api.github.com/repos/tsenilov/lenta/releases/assets/1",
                      "https://api.github.com.evil.test/repos/tsenilov/lenta/releases/assets/1",
                      "https://api.github.com/repos/another/repo/releases/assets/1",
                      "https://user@api.github.com/repos/tsenilov/lenta/releases/assets/1",
                      "https://api.github.com:443/repos/tsenilov/lenta/releases/assets/1",
                      releases + "/assets/1?download=1", releases + "/assets/1#fragment",
                      releases + "/assets/-1", releases + "/assets/0", releases + "/assets/01",
                      releases + "/assets/%31", releases + "/assets/1/", releases + "/assets/1/other"] {
            XCTAssertFalse(LentaUpdateChannel.isAssetURL(URL(string: value)!), value)
        }
    }

    func testFeedRedirectsAreLimitedToHTTPSAssetHosts() throws {
        let origin = LentaUpdateChannel.assetURL(123)
        let hosts: Set<String> = ["release-assets.githubusercontent.com"]
        let valid = URLRequest(url: URL(string: "https://release-assets.githubusercontent.com/path")!)
        XCTAssertNoThrow(try BoundedHTTP.redirected(valid, from: origin, redirectHosts: hosts))
        for target in ["https://example.org/", "http://release-assets.githubusercontent.com/",
                       "https://release-assets.githubusercontent.com:8080/", "https://user@release-assets.githubusercontent.com/"] {
            XCTAssertThrowsError(try BoundedHTTP.redirected(URLRequest(url: URL(string: target)!), from: origin,
                                                           redirectHosts: hosts))
        }
    }

    func testFeedAndArchiveRequireDistinctAssetIDs() throws {
        assertIncomplete(try makeRelease(feedID: 4, archiveID: 4), "Duplicate asset ID")
    }

    func testOnlyCompletePublishedReleaseCanBecomeAnUpdate() throws {
        let complete = Data("""
        {"tag_name":"v0.2.2","draft":false,"prerelease":false,"assets":[{"id":4,"name":"appcast.xml","size":1500},{"id":5,"name":"Lenta-0.2.2-macOS.zip","size":10000000}]}
        """.utf8)
        let release = try JSONDecoder().decode(GitHubRelease.self, from: complete)
        let assets = try release.updateAssets(); XCTAssertEqual(assets.version, "0.2.2"); XCTAssertEqual(assets.archive.id, 5)
        for broken in [String(data: complete, encoding: .utf8)!.replacingOccurrences(of: "\"draft\":false", with: "\"draft\":true"),
                       String(data: complete, encoding: .utf8)!.replacingOccurrences(of: "\"prerelease\":false", with: "\"prerelease\":true"),
                       String(data: complete, encoding: .utf8)!.replacingOccurrences(of: "appcast.xml", with: "missing.xml"),
                       String(data: complete, encoding: .utf8)!.replacingOccurrences(of: "Lenta-0.2.2", with: "Lenta-0.2.1")] {
            let candidate = try JSONDecoder().decode(GitHubRelease.self, from: Data(broken.utf8))
            XCTAssertThrowsError(try candidate.updateAssets())
        }
    }

    func testUpdateAssetsEnforcesExclusiveSizeBounds() throws {
        for size in [Int64(0), 1_000_000, 1_000_001] {
            let release = try makeRelease(feedSize: size)
            assertIncomplete(release, "Appcast size \(size)")
        }
        for size in [Int64(0), 1_000_000_000, 1_000_000_001] {
            let release = try makeRelease(archiveSize: size)
            assertIncomplete(release, "Archive size \(size)")
        }

        let smallest = try makeRelease(feedSize: 1, archiveSize: 1).updateAssets()
        XCTAssertEqual(smallest.feed.size, 1)
        XCTAssertEqual(smallest.archive.size, 1)

        let largest = try makeRelease(feedSize: 999_999, archiveSize: 999_999_999).updateAssets()
        XCTAssertEqual(largest.feed.size, 999_999)
        XCTAssertEqual(largest.archive.size, 999_999_999)
    }

    func testUpdateAssetsRejectsNonpositiveAssetIDs() throws {
        for id in [Int64(0), -1] {
            let invalidFeed = try makeRelease(feedID: id)
            assertIncomplete(invalidFeed, "Appcast ID \(id)")
            let invalidArchive = try makeRelease(archiveID: id)
            assertIncomplete(invalidArchive, "Archive ID \(id)")
        }
    }

    func testUpdateAssetsRejectsPrereleaseWithValidAssets() throws {
        let release = try makeRelease(prerelease: true)
        assertIncomplete(release, "Prerelease with valid assets")
    }

    func testUpdateAssetsSelectsArchiveForExactTagVersion() throws {
        let data = Data("""
        {"tag_name":"v0.2.10","draft":false,"prerelease":false,"assets":[
            {"id":1,"name":"Lenta-0.2.9-macOS.zip","size":2000},
            {"id":2,"name":"Lenta-0.2.11-macOS.zip","size":2000},
            {"id":3,"name":"Lenta-0.2.10-macOS.zip.sha256","size":64},
            {"id":4,"name":"appcast.xml","size":1500},
            {"id":5,"name":"Lenta-0.2.10-macOS.zip","size":2000}
        ]}
        """.utf8)
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        let assets = try release.updateAssets()
        XCTAssertEqual(assets.version, "0.2.10")
        XCTAssertEqual(assets.feed.id, 4)
        XCTAssertEqual(assets.archive.id, 5)
        XCTAssertEqual(assets.archive.name, "Lenta-0.2.10-macOS.zip")
    }

    private func makeRelease(feedID: Int64 = 4, feedSize: Int64 = 1500,
                             archiveID: Int64 = 5, archiveSize: Int64 = 10_000_000,
                             prerelease: Bool = false) throws -> GitHubRelease {
        let data = Data("""
        {"tag_name":"v0.2.2","draft":false,"prerelease":\(prerelease),"assets":[
            {"id":\(feedID),"name":"appcast.xml","size":\(feedSize)},
            {"id":\(archiveID),"name":"Lenta-0.2.2-macOS.zip","size":\(archiveSize)}
        ]}
        """.utf8)
        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    private func assertIncomplete(_ release: GitHubRelease, _ message: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try release.updateAssets(), message, file: file, line: line) { error in
            guard let releaseError = error as? UpdateReleaseError, case .incomplete = releaseError else {
                XCTFail("\(message): expected UpdateReleaseError.incomplete, got \(error)", file: file, line: line)
                return
            }
        }
    }
}
