import CryptoKit
import Foundation
import LentaCore

/// Archive parts always use the authenticated sender of the index. Ordinary
/// Drive backups remain readable, but the protected path never writes to v1.
@MainActor struct ProtectedCloudBackups {
    static let marker = "protected-v2:"
    private struct Archive: Codable {
        let name: String
        let index: CloudArchiveIndex
    }
    struct SettingsCopy: Codable {
        let payload: ProtectedPreferenceState.Payload
        let date: Date
    }

    let transport: ProtectedDriveTransport

    private static func objectID(_ name: String) -> UUID {
        SHA256.hash(data: Data(name.utf8)).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    private func identifier(_ object: ProtectedDriveTransport.Object) -> String {
        Self.marker + object.sender.id.base64EncodedString() + ":" + object.id.uuidString
    }

    static func contains(_ id: String) -> Bool { id.hasPrefix(marker) }

    func uploadArchive(file: URL, deviceID: String, deviceName: String, progress: (String) -> Void) async throws {
        let date = Date()
        let stem = ArchiveCloud.devicePrefix(deviceID) +
            String(format: "%013lld", Int64(date.timeIntervalSince1970 * 1000)) + "-" + UUID().uuidString
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        guard try input.seekToEnd() <= CloudArchiveIndex.maximumArchiveBytes else { throw HistoryError.oversizedRecord }
        try input.seek(toOffset: 0)
        var parts: [CloudArchiveIndex.Part] = []
        while let data = try input.read(upToCount: CloudArchiveIndex.partSize), !data.isEmpty {
            try Task.checkCancellation()
            guard parts.count < CloudArchiveIndex.maximumParts else { throw HistoryError.oversizedRecord }
            let name = stem + String(format: "-%05d.bin", parts.count)
            let part = CloudArchiveIndex.Part(name: name, size: data.count, sha256: await ArchiveCloud.hash(data))
            progress(L10n.tr("Отправляем часть {0}…", arguments: [String(parts.count + 1)]))
            try await transport.write(data, id: Self.objectID(name), kind: .archivePart)
            parts.append(part)
        }
        let name = stem + ".json"
        let index = CloudArchiveIndex(device: deviceName, createdAt: date, parts: parts)
        try index.validate(name: name)
        let bytes = try ProtectedCloudSync.encode(Archive(name: name, index: index))
        try await transport.write(bytes, id: Self.objectID(name), kind: .archiveIndex)
    }

    private func decodeArchive(_ row: ProtectedDriveTransport.Object, bytes: Data) throws -> CloudArchiveCopy {
        guard bytes.count <= CloudArchiveIndex.maximumManifestBytes,
              let deviceID = row.sender.historyDeviceID else { throw HistoryError.invalidOperation }
        let archive = try JSONDecoder().decode(Archive.self, from: bytes)
        guard Self.objectID(archive.name) == row.id, archive.name.hasPrefix(ArchiveCloud.devicePrefix(deviceID))
        else { throw HistoryError.identityCollision }
        try archive.index.validate(name: archive.name)
        return CloudArchiveCopy(object: RemoteObject(id: identifier(row), name: archive.name), index: archive.index)
    }

    func listArchives() async throws -> [CloudArchiveCopy] {
        let objects = try await transport.list(.archiveIndex)
        var copies: [CloudArchiveCopy] = []
        var seen = Set<String>()
        for object in objects.sorted(by: { $0.generation > $1.generation }) {
            guard !seen.contains(identifier(object)), let bytes = try await transport.readIfAddressed(object) else { continue }
            copies.append(try decodeArchive(object, bytes: bytes))
            seen.insert(identifier(object))
        }
        return copies.sorted { $0.index.createdAt > $1.index.createdAt }
    }

    func downloadArchive(_ copy: CloudArchiveCopy, to file: URL) async throws {
        let indexes = try await transport.list(.archiveIndex)
        var publisher: ProtectedDriveTransport.Object?
        for candidate in indexes where identifier(candidate) == copy.id {
            guard let bytes = try await transport.readIfAddressed(candidate) else { continue }
            guard try decodeArchive(candidate, bytes: bytes).object.name == copy.object.name else {
                throw HistoryError.identityCollision
            }
            publisher = candidate
            break
        }
        guard let publisher, let bytes = try await transport.readIfAddressed(publisher) else {
            throw HistoryError.invalidOperation
        }
        let index = try decodeArchive(publisher, bytes: bytes).index
        let objects = try await transport.list(.archivePart).filter {
            $0.sender == publisher.sender && $0.generation == publisher.generation
        }
        let byID = Dictionary(grouping: objects, by: \.id)
        guard !FileManager.default.fileExists(atPath: file.path),
              FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw HistoryError.corruptRecord }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        for part in index.parts {
            try Task.checkCancellation()
            guard let matches = byID[Self.objectID(part.name)], matches.count == 1,
                  let bytes = try await transport.readIfAddressed(matches[0]),
                  bytes.count == part.size, await ArchiveCloud.hash(bytes) == part.sha256
            else { throw HistoryError.corruptRecord }
            try handle.write(contentsOf: bytes)
        }
        try handle.synchronize()
    }

    func saveSettings(_ copy: SettingsCopy) async throws {
        try await transport.write(try ProtectedCloudSync.encode(copy), id: UUID(), kind: .backup)
    }

    func listSettings() async throws -> [SettingsBackupRecord] {
        var result: [SettingsBackupRecord] = []
        var seen = Set<String>()
        for object in try await transport.list(.backup).sorted(by: { $0.generation > $1.generation }) {
            let id = identifier(object)
            guard !seen.contains(id), let data = try await transport.readIfAddressed(object) else { continue }
            let copy = try JSONDecoder().decode(SettingsCopy.self, from: data)
            guard copy.payload.author == ProtectedCloudSync.author(for: object.sender),
                  copy.date.timeIntervalSince1970.isFinite else { throw HistoryError.identityCollision }
            result.append(SettingsBackupRecord(id: id, name: object.id.uuidString,
                                               date: copy.date, device: "Mac"))
            seen.insert(id)
        }
        return result.sorted { $0.date > $1.date }
    }

    func readSettings(_ record: SettingsBackupRecord) async throws -> SettingsCopy {
        for object in try await transport.list(.backup) where identifier(object) == record.id {
            guard let data = try await transport.readIfAddressed(object) else { continue }
            let copy = try JSONDecoder().decode(SettingsCopy.self, from: data)
            guard copy.payload.author == ProtectedCloudSync.author(for: object.sender),
                  copy.date.timeIntervalSince1970.isFinite else { throw HistoryError.identityCollision }
            return copy
        }
        throw HistoryError.invalidOperation
    }
}
