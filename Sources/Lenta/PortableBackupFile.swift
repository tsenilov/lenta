import Foundation
import CryptoKit
import CommonCrypto
import LentaCore

/// Portable backups use a password-derived key, independent of device secrets.
/// No OAuth token, pairing private key or runtime vault key enters the backup.
enum PortableBackupFile {
    struct Staged: Sendable { let directory: URL; let manifest: ArchiveManifest }
    static func key(password: String, header: ArchiveHeader) throws -> Vault {
        try header.validate()
        guard password.count >= 12 && password.utf8.count <= 1024 else { throw LentaError.message(L10n.tr("Пароль резервной копии: не менее 12 символов, не более 1024 байт. Он потребуется для восстановления на другом Mac.")) }
        let bytes = Data(password.utf8), salt = header.salt
        var output = Data(repeating:0,count:32)
        let result = output.withUnsafeMutableBytes { out in
            bytes.withUnsafeBytes { passwordBytes in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes.baseAddress!.assumingMemoryBound(to:CChar.self), bytes.count,
                        saltBytes.baseAddress!.assumingMemoryBound(to:UInt8.self), salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), header.rounds, out.baseAddress!.assumingMemoryBound(to:UInt8.self), 32)
                }
            }
        }
        guard result == kCCSuccess else { throw LentaError.message(L10n.tr("Не удалось подготовить шифрование резервной копии.")) }
        return try Vault(rawKey:output)
    }
    static func export(to url: URL, password: String, manifest: ArchiveManifest, operations: [HistoryOperation]) async throws {
        let work = Task.detached(priority:.utility) {
            guard manifest.operationCount == operations.count else { throw HistoryError.invalidOperation }
            // A deletion is permanent for the clip ID. Preserve the original
            // tombstones (including purge lists) for merges with older journals,
            // even if an insert or a title arrived after the deletion.
            let deleted = Set(operations.compactMap { operation -> UUID? in
                switch operation.change {
                case .delete, .purge: return operation.clipID
                default: return nil
                }
            })
            let archived = operations.filter { operation in
                switch operation.change {
                case .delete, .purge: return true
                default: return !deleted.contains(operation.clipID)
                }
            }.sorted { $0.stamp < $1.stamp }
            var filtered = manifest
            filtered.operationCount = archived.count
            try Task.checkCancellation()
            let header = ArchiveHeader(salt:Data(try Vault.randomKey().prefix(16)))
            let cipher = try key(password:password,header:header)
            try Task.checkCancellation()
            try StreamingArchive.write(to:url,header:header,manifest:filtered,operations:archived,cipher:cipher)
        }
        try await withTaskCancellationHandler(operation:{ try await work.value },onCancel:{ work.cancel() })
    }
    /// Build a merged encrypted journal beside the active one. The caller must
    /// validate metadata and commit the directory only after this returns.
    static func stage(from url: URL, password: String, existingDirectory: URL, localKey: Data,
                      purgedIDs: Set<UUID>, prior: Replica? = nil) async throws -> Staged {
        let work = Task.detached(priority:.utility) { () throws -> Staged in
            let header = try StreamingArchive.header(at:url), archiveCipher = try key(password:password,header:header), local = try Vault(rawKey:localKey)
            let staging = existingDirectory.deletingLastPathComponent().appendingPathComponent("Journal-restore-" + UUID().uuidString)
            let manager = FileManager.default
            do {
                try Task.checkCancellation()
                try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                for entry in try manager.contentsOfDirectory(at: existingDirectory, includingPropertiesForKeys: nil) {
                    try Task.checkCancellation()
                    let name = entry.lastPathComponent
                    if let id = OperationCodec.identity(from: name), purgedIDs.contains(id) { continue }
                    try manager.copyItem(at: entry, to: staging.appendingPathComponent(name))
                }
                let manifest = try StreamingArchive.read(from:url,expectedHeader:header,cipher:archiveCipher) { operation in
                    if purgedIDs.contains(operation.id) { return }
                    let name = OperationCodec.filename(operation.id), destination = staging.appendingPathComponent(name)
                    if manager.fileExists(atPath:destination.path) {
                        guard try manager.attributesOfItem(atPath:destination.path)[.type] as? FileAttributeType == .typeRegular,
                              try OperationCodec.decode(BoundedFile.read(destination,maximumBytes:OperationCodec.maximumBytes),name:name,cipher:local) == operation else { throw HistoryError.identityCollision }
                    } else {
                        // Older archives can carry a payload whose operation
                        // ID was unknown when a newer deletion was restored.
                        // Preserve all deletion evidence and collision checks.
                        if prior?.clips[operation.clipID]?.deleted == true {
                            switch operation.change {
                            case .delete, .purge: break
                            default: return
                            }
                        }
                        try OperationCodec.encode(operation,cipher:local).write(to:destination,options:.atomic)
                        try manager.setAttributes([.posixPermissions:0o600],ofItemAtPath:destination.path)
                    }
                }
                try Task.checkCancellation()
                return Staged(directory:staging,manifest:manifest)
            } catch { try? manager.removeItem(at:staging); throw error }
        }
        return try await withTaskCancellationHandler(operation:{ try await work.value },onCancel:{ work.cancel() })
    }
}
