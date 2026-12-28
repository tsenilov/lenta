import Foundation
import XCTest
@testable import Lenta

final class DictationModelsTests: XCTestCase {
    private static let archive = Data(base64Encoded: "H4sIAAAAAAAC/0vLrCgpLUpVyM1PSc0BAAtwDjQNAAAA")!
    private static let pack = DictationModels.Pack(
        size: 33, sha256: "24d56c400f621fff6c1e0dece8765cbfde4a09c4c922d3887ac92cd7aa884b87",
        expandedSize: 13, expandedSHA256: "c7a3a8c7435ef8e4cf1ca2d261f7e09ca85de6cdb70f7c689a836680523a180c")
    private static let catalog = ["en-ru-uk.tzf": pack, "silero_vad.onnx": pack]

    func testPinnedCatalogMatchesFixtures() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Tests/Fixtures/Dictation")
        let rows = try String(contentsOf: root.appending(path: "languages.tsv"), encoding: .utf8)
            .split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }
        XCTAssertEqual(DictationModels.languages, rows.map { $0[0] })
        XCTAssertEqual(Set(DictationModels.packs.keys), Set(rows.map { $0[1] } + ["silero_vad.onnx"]))
        let models = try String(contentsOf: root.appending(path: "models.tsv"), encoding: .utf8)
        for row in models.split(separator: "\n") {
            let fields = row.split(separator: "\t").map(String.init)
            let pack = try XCTUnwrap(DictationModels.packs[fields[0]])
            XCTAssertEqual(pack.size, Int(fields[1]))
            XCTAssertEqual(pack.sha256, fields[2])
            XCTAssertTrue((1...96 * 1024 * 1024).contains(pack.expandedSize))
            XCTAssertEqual(pack.expandedSHA256.count, 64)
        }
    }

    func testBoundedInflationVerifiesBothHashes() throws {
        let source = Self.archive, pack = Self.pack
        XCTAssertEqual(try DictationModels.unpack(source, pack: pack), Data("fixture model".utf8))
        var corrupt = source
        corrupt[0] ^= 1
        XCTAssertThrowsError(try DictationModels.unpack(corrupt, pack: pack))
        XCTAssertThrowsError(try DictationModels.unpack(source + Data([0]), pack: pack))
        for size in [12, 14] {
            let wrong = DictationModels.Pack(size: pack.size, sha256: pack.sha256, expandedSize: size,
                                            expandedSHA256: pack.expandedSHA256)
            XCTAssertThrowsError(try DictationModels.unpack(source, pack: wrong))
        }
        let wrong = DictationModels.Pack(size: pack.size, sha256: pack.sha256, expandedSize: 13, expandedSHA256: "")
        XCTAssertThrowsError(try DictationModels.unpack(source, pack: wrong))
    }

    func testExplicitDownloadSharedOfflineCacheAndCorruption() async throws {
        let cache = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cache) }
        @Sendable func offline(_ url: URL, _ size: Int) throws -> Data {
            XCTFail("Unexpected network access")
            throw DictationModels.Failure.unavailable
        }
        for language in ["ru", "../unknown"] {
            do {
                _ = try await DictationModels.prepare(language, download: language != "ru", directory: cache,
                                                       catalog: Self.catalog, fetch: offline)
                XCTFail("Unexpected install")
            } catch is DictationModels.Failure {}
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        let files = try await DictationModels.prepare("ru", download: true, directory: cache, catalog: Self.catalog) { url, size in
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "raw.githubusercontent.com")
            XCTAssertEqual(size, Self.archive.count)
            return Self.archive
        }
        let shared = try await DictationModels.prepare("en", download: false, directory: cache,
                                                        catalog: Self.catalog, fetch: offline)
        XCTAssertEqual(files.model, shared.model)
        XCTAssertEqual(files.vad, shared.vad)
        let damaged = Data(repeating: 0, count: 13)
        try damaged.write(to: files.model)
        do {
            _ = try await DictationModels.prepare("ru", download: false, directory: cache, catalog: Self.catalog, fetch: offline)
            XCTFail("Accepted same-length corruption")
        } catch DictationModels.Failure.unavailable {}
        try FileManager.default.removeItem(at: files.vad)
        do {
            _ = try await DictationModels.prepare("ru", download: true, directory: cache, catalog: Self.catalog) { url, _ in
                url.lastPathComponent == "silero_vad.onnx.gz" ? Data() : Self.archive
            }
            XCTFail("Expected corrupt detector")
        } catch DictationModels.Failure.invalid {}
        XCTAssertEqual(try Data(contentsOf: files.model), damaged)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cache.path), [files.model.lastPathComponent])
    }
}
