import Foundation
import XCTest
import LentaCore
@testable import Lenta

final class SettingsBackupSelectionTests: XCTestCase {
    func testInvalidReplacementFileClearsPreviousConfirmationAndAllowsRetry() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first.json")
        let second = directory.appendingPathComponent("second.json")
        try backup(device: "First", panelPercent: 30).data().write(to: first)
        try Data("{".utf8).write(to: second)
        var selection = SettingsBackupSelection()
        try selection.selectFile(first)
        XCTAssertEqual(selection.pending?.deviceName, "First")

        XCTAssertThrowsError(try selection.selectFile(second))
        XCTAssertNil(selection.pending)

        try backup(device: "Second", panelPercent: 45).data().write(to: second)
        try selection.selectFile(second)
        XCTAssertEqual(selection.pending?.deviceName, "Second")
        XCTAssertEqual(selection.pending?.panelPercent, 45)
    }

    func testUnreadableLocalChoiceInvalidatesLateCloudSuccessAndFailure() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cloud = try backup(device: "Cloud fixture", panelPercent: 28)
        for result in [Optional(cloud), nil] {
            var selection = SettingsBackupSelection()
            let request = selection.beginCloudDownload()
            XCTAssertThrowsError(try selection.selectFile(missing))
            XCTAssertFalse(selection.completeCloudDownload(result, request: request))
            XCTAssertNil(selection.pending)
        }
    }

    func testLateCloudSuccessOrFailureKeepsTheExplicitlySelectedLocalBackup() throws {
        let cloud = try backup(device: "Cloud fixture", panelPercent: 28)
        let local = try backup(device: "Local fixture", panelPercent: 47)
        for result in [Optional(cloud), nil] {
            var selection = SettingsBackupSelection()
            let request = selection.beginCloudDownload()
            selection.select(local)

            XCTAssertFalse(selection.completeCloudDownload(result, request: request))
            XCTAssertEqual(selection.pending?.deviceName, local.deviceName)
            XCTAssertEqual(selection.pending?.panelPercent, local.panelPercent)
        }
    }

    func testCurrentCloudDownloadReplacesThePreviousChoiceOnlyWhenReady() throws {
        let cloud = try backup(device: "Cloud fixture", panelPercent: 28)
        var selection = SettingsBackupSelection()
        selection.select(try backup(device: "Local fixture", panelPercent: 47))

        let request = selection.beginCloudDownload()
        XCTAssertNil(selection.pending)
        XCTAssertTrue(selection.completeCloudDownload(cloud, request: request))
        XCTAssertEqual(selection.pending?.deviceName, cloud.deviceName)
        XCTAssertEqual(selection.pending?.panelPercent, cloud.panelPercent)
    }

    func testPasswordArchiveContainsOnlyTheSettingsSnapshot() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".lentasettings")
        defer { try? FileManager.default.removeItem(at: url) }
        let password = "Synthetic settings password"
        let snapshot = try backup(device: "Settings fixture Mac", panelPercent: 37)
        try await LocalSettingsArchive.export(snapshot, to: url, password: password)
        let bytes = try Data(contentsOf: url)
        XCTAssertNil(bytes.range(of: Data(snapshot.deviceName.utf8)))
        XCTAssertNil(bytes.range(of: Data(password.utf8)))
        let header = try StreamingArchive.header(at: url)
        let cipher = try PortableBackupFile.key(password: password, header: header)
        let manifest = try StreamingArchive.read(from: url, expectedHeader: header, cipher: cipher) { _ in
            XCTFail("Unexpected history record")
        }
        XCTAssertEqual(manifest.operationCount, 0)
        XCTAssertTrue(manifest.catalog.isEmpty)
        XCTAssertTrue(manifest.devices.isEmpty)
        XCTAssertEqual(manifest.settings, try snapshot.data())
        let restored = try await LocalSettingsArchive.open(url, password: password)
        XCTAssertEqual(restored.deviceName, snapshot.deviceName)
        XCTAssertEqual(restored.panelPercent, snapshot.panelPercent)

        await expectRejected(url, password: "A different synthetic password")
        try (bytes + Data([0])).write(to: url)
        await expectRejected(url, password: password)
        try Data(bytes.dropLast()).write(to: url)
        await expectRejected(url, password: password)
    }

    func testSettingsArchiveRejectsInvalidPasswordAndSizesWithoutReplacingOutput() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let snapshot = try backup(device: "Fixture", panelPercent: 42)
        let original = try snapshot.data()
        try original.write(to: url)
        for password in ["short", String(repeating: "a", count: 1025)] {
            do {
                try await LocalSettingsArchive.export(snapshot, to: url, password: password)
                XCTFail("Expected password policy rejection")
            } catch {}
            XCTAssertEqual(try Data(contentsOf: url), original)
        }
        await expectRejected(url, password: "Synthetic settings password")
        try Data(repeating: 0, count: 9_002_000).write(to: url)
        XCTAssertThrowsError(try StreamingArchive.readSettings(from: url) { _ in
            XCTFail("Oversized input must stop before key derivation")
            throw HistoryError.invalidOperation
        }) { error in
            guard case HistoryError.oversizedRecord = error else { return XCTFail("Expected size rejection") }
        }
        var selection = SettingsBackupSelection()
        selection.select(snapshot)
        XCTAssertThrowsError(try selection.selectFile(url))
        XCTAssertNil(selection.pending)
    }

    func testSettingsArchiveRejectsHistoryMetadataOperationsAndInvalidSettings() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let password = "Synthetic settings password"
        let data = try backup(device: "Fixture", panelPercent: 35).data()
        var replica = Replica(device: "fixture")
        let operation = replica.make(.title("Test title"), clipID: UUID())
        for manifest in [
            ArchiveManifest(operationCount: 0, catalog: Data("{}".utf8), settings: data, devices: Data()),
            ArchiveManifest(operationCount: 0, catalog: Data(), settings: data, devices: Data("[]".utf8)),
            ArchiveManifest(operationCount: 1, catalog: Data(), settings: data, devices: Data()),
            ArchiveManifest(operationCount: 0, catalog: Data(), settings: Data("{}".utf8), devices: Data())
        ] {
            try await PortableBackupFile.export(to: url, password: password, manifest: manifest,
                                                operations: manifest.operationCount == 0 ? [] : [operation])
            await expectRejected(url, password: password)
        }
    }

    private func expectRejected(_ url: URL, password: String, line: UInt = #line) async {
        do {
            _ = try await LocalSettingsArchive.open(url, password: password)
            XCTFail("Unexpected settings import", line: line)
        } catch {}
    }

    private func backup(device: String, panelPercent: Double) throws -> SettingsSnapshot {
        let json = """
        {
          "format": 1, "createdAt": 0, "applicationVersion": "0.5.16",
          "panelPercent": \(panelPercent), "sidebarCollapsed": false, "deviceName": "\(device)",
          "retentionDays": 7, "excludedApps": "", "mouseEnabled": false, "mouseReverse": false,
          "mouseSmooth": false, "mouseResponse": 0.1, "mouseExcluded": "",
          "automaticUpdates": false, "automaticBackups": false, "collectionsByName": false,
          "shortcuts": {}, "cardOrders": {}, "chronologicalSections": []
        }
        """
        return try SettingsSnapshot.decode(Data(json.utf8))
    }
}
