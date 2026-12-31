import Foundation
import CryptoKit
import LentaCore

@MainActor protocol ArchiveCloudTransport {
    func archiveObjects(prefix: String) async throws -> [RemoteObject]
    func archiveRead(_ object: RemoteObject) async throws -> Data
    func archiveWrite(name: String, bytes: Data) async throws
    func archiveRemove(_ object: RemoteObject) async throws
}
enum ArchiveCloudReadError: Error { case oversizedManifest }

struct CloudArchiveIndex: Codable {
    static let maximumManifestBytes = 2_000_000
    static let partSize = 16 * 1024 * 1024
    static let maximumParts = 4096
    static let maximumArchiveBytes = UInt64(partSize) * UInt64(maximumParts)
    struct Part: Codable { let name: String; let size: Int; let sha256: String }
    var format = 1
    let device: String
    let createdAt: Date
    let parts: [Part]
    var bytes: Int { parts.reduce(0) { $0 + $1.size } }
    static func validName(_ name: String) -> Bool {
        name.range(of:"^lenta-archive-v1-[a-f0-9]{64}-[0-9]{13}-[A-F0-9-]{36}(\\.json|-[0-9]{5}\\.bin)$",options:.regularExpression) != nil
    }
    func validate(name: String) throws {
        guard Self.validName(name), name.hasSuffix(".json"), format == 1, !device.isEmpty, device.count <= 80,
              createdAt.timeIntervalSince1970.isFinite, !parts.isEmpty, parts.count <= Self.maximumParts else { throw HistoryError.corruptRecord }
        let stem = String(name.dropLast(5))
        for (i,part) in parts.enumerated() {
            guard part.name == stem + String(format:"-%05d.bin",i), (1...Self.partSize).contains(part.size),
                  part.sha256.count == 64, part.sha256.allSatisfy({ "0123456789abcdef".contains($0) }) else { throw HistoryError.corruptRecord }
        }
    }
}
struct CloudArchiveCopy: Identifiable {
    let object: RemoteObject
    let index: CloudArchiveIndex
    var id: String { object.id }
}
@MainActor enum ArchiveCloud {
    static let partSize = CloudArchiveIndex.partSize
    static func devicePrefix(_ device: String) -> String { "lenta-archive-v1-" + CloudVault.identity(Data(device.utf8)) + "-" }
    static func hash(_ data: Data) async -> String {
        await Task.detached(priority:.utility) { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }.value
    }
    private static func indexByName(_ objects: [RemoteObject]) throws -> [String: [RemoteObject]] {
        try Dictionary(grouping: objects) { object in
            try Task.checkCancellation()
            return object.name
        }
    }
    static func copies(on transport: any ArchiveCloudTransport,
                       prefix: String = "lenta-archive-v1-",
                       invalidManifest: (Error) throws -> Void = { throw $0 }) async throws -> [CloudArchiveCopy] {
        let objects = try await transport.archiveObjects(prefix: prefix)
        var result: [CloudArchiveCopy] = []
        for object in objects where object.name.hasPrefix(prefix) && object.name.hasSuffix(".json") && CloudArchiveIndex.validName(object.name) {
            try Task.checkCancellation()
            let bytes: Data
            do {
                bytes = try await transport.archiveRead(object)
            } catch ArchiveCloudReadError.oversizedManifest {
                try Task.checkCancellation()
                try invalidManifest(HistoryError.oversizedRecord)
                continue
            }
            try Task.checkCancellation()
            do {
                guard bytes.count <= CloudArchiveIndex.maximumManifestBytes else { throw HistoryError.oversizedRecord }
                let index = try JSONDecoder().decode(CloudArchiveIndex.self, from: bytes)
                try index.validate(name: object.name)
                result.append(CloudArchiveCopy(object: object, index: index))
            } catch {
                try invalidManifest(error)
            }
        }
        return result.sorted { $0.index.createdAt > $1.index.createdAt }
    }
    static func upload(file: URL, deviceID: String, deviceName: String, to transport: any ArchiveCloudTransport,
                       verifyAccess: @MainActor () async throws -> Void = {},
                       progress: (String) -> Void = { _ in }) async throws {
        guard !deviceName.isEmpty, deviceName.count <= 80 else { throw HistoryError.invalidOperation }
        let prefix = devicePrefix(deviceID), stem = prefix + String(format:"%013lld",Int64(Date().timeIntervalSince1970*1000)) + "-" + UUID().uuidString
        let input = try FileHandle(forReadingFrom:file); defer { try? input.close() }
        guard try input.seekToEnd() <= CloudArchiveIndex.maximumArchiveBytes else { throw HistoryError.oversizedRecord }
        try input.seek(toOffset: 0)
        var parts: [CloudArchiveIndex.Part] = []
        while let data = try input.read(upToCount:partSize), !data.isEmpty {
            try Task.checkCancellation()
            // The source may have grown since the size check.
            guard parts.count < CloudArchiveIndex.maximumParts else { throw HistoryError.oversizedRecord }
            let part = CloudArchiveIndex.Part(name:stem+String(format:"-%05d.bin",parts.count),size:data.count,sha256:await hash(data))
            try Task.checkCancellation()
            progress(L10n.tr("Отправляем часть {0}…", arguments: [String(describing: parts.count+1)]))
            try await transport.archiveWrite(name:part.name,bytes:data); parts.append(part)
        }
        let index = CloudArchiveIndex(device:deviceName,createdAt:Date(),parts:parts), name = stem + ".json"
        try index.validate(name:name)
        let remoteByName = try indexByName(await transport.archiveObjects(prefix: stem))
        for part in parts {
            try Task.checkCancellation()
            guard let matches = remoteByName[part.name], matches.count == 1 else {
                throw LentaError.message(L10n.tr("Часть резервной копии отсутствует или продублирована. Старые копии сохранены."))
            }
            let downloaded = try await transport.archiveRead(matches[0])
            guard downloaded.count == part.size, await hash(downloaded) == part.sha256 else { throw HistoryError.corruptRecord }
        }
        try Task.checkCancellation()
        let encoded = try JSONEncoder().encode(index)
        // The policy or device roster can change while uploading and checking parts.
        // A failed check must stop both publication and retention.
        try await verifyAccess()
        try Task.checkCancellation()
        try await transport.archiveWrite(name:name,bytes:encoded)
        let published = try await transport.archiveObjects(prefix:stem).filter { $0.name == name }
        guard published.count == 1, try await transport.archiveRead(published[0]) == encoded else { throw HistoryError.corruptRecord }
        // Cleanup starts only after a fully verified manifest is published.
        do {
            // A damaged index on another Mac must not block retention on this one.
            let deviceCopies = try await copies(on: transport, prefix: prefix)
            guard deviceCopies.contains(where: { $0.object == published[0] }) else { throw HistoryError.corruptRecord }
            // Keep this upload even if this Mac's clock moved back. Equal names share one set of parts.
            var names: Set<String> = [name]
            let old = deviceCopies.filter { names.insert($0.object.name).inserted }.dropFirst(2)
            for copy in old {
                let stem = String(copy.object.name.dropLast(5))
                let group = try await transport.archiveObjects(prefix: stem)
                let roots = group.filter { $0.name == copy.object.name }
                guard roots.count == 1, roots[0].id == copy.object.id else { continue }
                // Unpublish first. If this fails, all referenced parts stay intact.
                // If a later part deletion fails, orphan cleanup can finish safely.
                try Task.checkCancellation(); try await transport.archiveRemove(copy.object)
                let remaining = try await transport.archiveObjects(prefix: stem)
                guard !remaining.contains(where: { $0.name == copy.object.name }) else { continue }
                let owned = Set(copy.index.parts.map(\.name))
                for object in group where owned.contains(object.name) { try Task.checkCancellation(); try await transport.archiveRemove(object) }
            }
            try await removeOldOrphans(deviceID:deviceID,on:transport)
            progress(L10n.tr("Полная копия проверена и сохранена на Google Drive."))
        } catch {
            progress(L10n.tr("Полная копия сохранена и проверена. Очистка старых файлов не завершена; повторим при следующей копии."))
        }
    }
    static func removeOldOrphans(deviceID: String, on transport: any ArchiveCloudTransport, now: Date = Date()) async throws {
        let prefix = devicePrefix(deviceID), objects = try await transport.archiveObjects(prefix:prefix)
        let published = Set(objects.filter { $0.name.hasSuffix(".json") }.map(\.name))
        for object in objects where object.name.hasPrefix(prefix) && object.name.hasSuffix(".bin") && CloudArchiveIndex.validName(object.name) {
            let stem = String(object.name.dropLast(10))
            guard !published.contains(stem+".json"), let milliseconds = Double(stem.dropFirst(prefix.count).prefix(13)),
                  now.timeIntervalSince1970 - milliseconds/1000 > 7*86400 else { continue }
            try Task.checkCancellation(); try await transport.archiveRemove(object)
        }
    }
    static func download(_ copy: CloudArchiveCopy, to file: URL, from transport: any ArchiveCloudTransport) async throws {
        try copy.index.validate(name:copy.object.name)
        let manager = FileManager.default, stage = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        guard manager.createFile(atPath:stage.path,contents:nil,attributes:[.posixPermissions:0o600]) else { throw HistoryError.corruptRecord }
        defer { try? manager.removeItem(at:stage) }
        let output = try FileHandle(forWritingTo:stage); defer { try? output.close() }
        let objectsByName = try indexByName(await transport.archiveObjects(prefix: String(copy.object.name.dropLast(5))))
        for part in copy.index.parts {
            try Task.checkCancellation()
            guard let matches = objectsByName[part.name], matches.count == 1 else { throw HistoryError.corruptRecord }
            let data = try await transport.archiveRead(matches[0])
            guard data.count == part.size, await hash(data) == part.sha256 else { throw HistoryError.corruptRecord }
            try Task.checkCancellation(); try output.write(contentsOf:data)
        }
        try output.synchronize(); try output.close()
        guard !manager.fileExists(atPath:file.path) else { throw LentaError.message(L10n.tr("Файл назначения уже существует.")) }
        try Task.checkCancellation(); try manager.moveItem(at:stage,to:file)
    }
}
