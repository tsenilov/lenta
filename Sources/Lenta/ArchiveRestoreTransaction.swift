import LentaCore
import Foundation
import Darwin

/// An authenticated intent plus an atomic directory exchange makes a crash
/// between journal and metadata installation recoverable on the next launch.
@MainActor enum ArchiveRestoreTransaction {
    /// Once swapped, absence of the intent alone cannot prove that the old
    /// in-memory session still describes the live directory.
    struct UnconfirmedSwap: Error {}
    private struct Intent: Codable {
        let id: UUID
        let stagingName: String
        let oldCatalog: Data?
        let oldDevices: Data?
        let catalog: Data
        let devices: Data
    }
    /// An unreadable intent must be treated as pending, never as permission to
    /// remove the only rollback directory or continue writing through an old session.
    static func recoveryRequired(store: any SecretStore, generation: JournalGeneration = .original) -> Bool {
        do { return try store.get(generation.restoreAccount) != nil } catch { return true }
    }
    private static func validStagingName(_ name: String) -> Bool {
        name.hasPrefix("Journal-restore-") && UUID(uuidString:String(name.dropFirst(16))) != nil
    }
    private static let marker = ".lenta-restore-id"
    private static let maximumIntentBytes = 16_000_000
    private static func write(_ value: Data?, account: String, store: any SecretStore) throws {
        if let value { try store.set(value, account: account) } else { try store.remove(account) }
    }
    private static func readMarker(in directory: URL) throws -> Data? {
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw HistoryError.corruptRecord }
        do {
            return try BoundedFile.read(directory.appendingPathComponent(marker), maximumBytes: 36)
        } catch let error as NSError {
            guard error.domain == NSCocoaErrorDomain,
                  [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) else { throw error }
            return nil
        }
    }
    static func recover(local: URL, store: any SecretStore, generation: JournalGeneration = .original) throws {
        guard let bytes = try store.get(generation.restoreAccount) else { return }
        guard bytes.count <= maximumIntentBytes else { throw LentaError.message(L10n.tr("Повреждена запись восстановления.")) }
        let intent = try JSONDecoder().decode(Intent.self, from: bytes)
        guard validStagingName(intent.stagingName) else { throw LentaError.message(L10n.tr("Недопустимая папка восстановления.")) }
        let live = local.appendingPathComponent(generation.rawValue), staged = local.appendingPathComponent(intent.stagingName)
        let expectedMarker = Data(intent.id.uuidString.utf8)
        // The marker moves with the incoming journal across RENAME_SWAP. Establish
        // which side holds it before committing metadata or discarding a directory.
        let liveMarker = try readMarker(in: live)
        let stagedMarker = try readMarker(in: staged)
        let installed = liveMarker == expectedMarker
        guard (installed && stagedMarker == nil) || (liveMarker == nil && stagedMarker == expectedMarker) else {
            throw HistoryError.corruptRecord
        }
        try write(installed ? intent.catalog : intent.oldCatalog, account:"collections",store:store)
        try write(installed ? intent.devices : intent.oldDevices, account:"devices",store:store)
        do {
            try store.remove(generation.restoreAccount)
        } catch {
            // The remove may already have taken effect. Without the intent a
            // reverse swap would strand the new metadata beside the old journal.
            guard try store.get(generation.restoreAccount) == nil else { throw error }
        }
        // Only the exact authenticated staging identity is eligible for cleanup.
        try? FileManager.default.removeItem(at:staged)
        try? FileManager.default.removeItem(at:live.appendingPathComponent(marker))
    }
    static func commit(staged: URL, local: URL, catalog: Data, devices: Data, store: any SecretStore, generation: JournalGeneration = .original) throws {
        let live = local.appendingPathComponent(generation.rawValue)
        guard validStagingName(staged.lastPathComponent), staged.deletingLastPathComponent().standardizedFileURL == local.standardizedFileURL else { throw LentaError.message(L10n.tr("Папка восстановления находится вне хранилища.")) }
        guard try store.get(generation.restoreAccount) == nil else { throw HistoryError.corruptRecord }
        // A completed restore can leave its marker behind if cleanup was interrupted.
        // Remove that file before it can move to the rollback side of the next swap.
        if let previous = try readMarker(in: live) {
            guard let text = String(data: previous, encoding: .utf8),
                  UUID(uuidString: text)?.uuidString == text else { throw HistoryError.corruptRecord }
            try FileManager.default.removeItem(at: live.appendingPathComponent(marker))
        }
        let intent = Intent(id:UUID(),stagingName:staged.lastPathComponent,oldCatalog:try store.get("collections"),oldDevices:try store.get("devices"),catalog:catalog,devices:devices)
        let encodedIntent = try JSONEncoder().encode(intent)
        guard encodedIntent.count <= maximumIntentBytes else { throw HistoryError.oversizedRecord }
        try Data(intent.id.uuidString.utf8).write(to:staged.appendingPathComponent(marker),options:.atomic)
        try store.set(encodedIntent,account:generation.restoreAccount)
        guard renamex_np(live.path,staged.path,UInt32(RENAME_SWAP)) == 0 else {
            let error = NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
            try recover(local:local,store:store,generation:generation); throw error
        }
        do { try recover(local:local,store:store,generation:generation) }
        catch {
            // On a synchronous metadata failure restore the old directory. If a
            // second failure prevents rollback, leave the intent for startup.
            guard (try? store.get(generation.restoreAccount)) == encodedIntent else { throw UnconfirmedSwap() }
            guard renamex_np(live.path,staged.path,UInt32(RENAME_SWAP)) == 0 else { throw LentaError.message(L10n.tr("Восстановление требует перезапуска. Оба журнала сохранены.")) }
            try recover(local:local,store:store,generation:generation); throw error
        }
    }
}
