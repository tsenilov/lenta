import Darwin
import Foundation
import XCTest

final class StorageBookmarkReplacementTests: XCTestCase {
    func testRenameDeniedAfterStagingKeepsOriginalSecurityScopedBookmark() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try files.createDirectory(at: destination, withIntermediateDirectories: false)
        let selected = destination.appendingPathComponent("storage.bookmark")
        let staged = root.appendingPathComponent("storage.pending")

        func bookmark(for directory: URL, marker: String) throws -> Data {
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data(marker.utf8).write(to: directory.appendingPathComponent("marker.txt"))
            return try directory.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        }

        func reopen(_ path: URL) throws -> String {
            var stale = false
            let directory = try URL(resolvingBookmarkData: Data(contentsOf: path),
                                    options: [.withSecurityScope, .withoutUI, .withoutMounting], relativeTo: nil,
                                    bookmarkDataIsStale: &stale)
            XCTAssertFalse(stale)
            let opened = directory.startAccessingSecurityScopedResource()
            XCTAssertTrue(opened)
            defer { if opened { directory.stopAccessingSecurityScopedResource() } }
            return try String(contentsOf: directory.appendingPathComponent("marker.txt"), encoding: .utf8)
        }

        let original = try bookmark(for: root.appendingPathComponent("original"), marker: "original storage")
        try original.write(to: selected)
        let replacement = try bookmark(for: root.appendingPathComponent("replacement"), marker: "new storage")
        try replacement.write(to: staged)
        XCTAssertEqual(try reopen(staged), "new storage")
        XCTAssertEqual(try reopen(selected), "original storage")

        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: destination.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: destination.path) }
        let status = rename(staged.path, selected.path)
        let permissionError = errno
        XCTAssertEqual(status, -1)
        XCTAssertEqual(permissionError, EACCES)
        XCTAssertEqual(try Data(contentsOf: selected), original)
        XCTAssertEqual(try reopen(selected), "original storage")
        XCTAssertEqual(try Data(contentsOf: staged), replacement)

        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: destination.path)
        XCTAssertEqual(rename(staged.path, selected.path), 0)
        XCTAssertEqual(try Data(contentsOf: selected), replacement)
        XCTAssertEqual(try reopen(selected), "new storage")
        XCTAssertFalse(files.fileExists(atPath: staged.path))
    }
}
