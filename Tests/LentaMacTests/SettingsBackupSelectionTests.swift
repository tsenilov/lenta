import Foundation
import XCTest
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
