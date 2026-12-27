import Foundation
import CryptoKit
import LentaCore

struct DriveLocation: Codable, Equatable {
    var folderID: String?
    var name: String
    static let hidden = DriveLocation(folderID: nil, name: L10n.tr("Скрытая папка Lenta"))
    var valid: Bool {
        guard !name.isEmpty, name.count <= 256 else { return false }
        guard let folderID else { return true }
        return !folderID.isEmpty && folderID.count <= 256 && folderID.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}
struct StorageObject: Hashable {
    let id: String
    let name: String
    // Provider revision changes whenever the file changes, including metadata.
    let version: String
}
@MainActor protocol MigrationTransport {
    func migrationObjects() async throws -> [StorageObject]
    func migrationRead(_ object: StorageObject) async throws -> Data
    func migrationWrite(name: String, bytes: Data) async throws
}
@MainActor enum VerifiedStorageMigration {
    static func copy(from source: any MigrationTransport, to target: any MigrationTransport, progress: (Int, Int) throws -> Void) async throws {
        let sourceFiles = try await source.migrationObjects(), existing = try await target.migrationObjects()
        guard sourceFiles.count <= 30000, existing.count <= 30000,
              Set(sourceFiles.map(\.name)).count == sourceFiles.count, Set(existing.map(\.name)).count == existing.count else { throw LentaError.message(L10n.tr("В хранилище есть дубликаты. Перенос остановлен, исходные данные сохранены.")) }
        let indexed = Dictionary(uniqueKeysWithValues: existing.map { ($0.name, $0) })
        try progress(0, sourceFiles.count)
        // Check collisions before writing. Never overwrite a different archive.
        for object in sourceFiles where indexed[object.name] != nil {
            try progress(0, sourceFiles.count)
            let left = try await source.migrationRead(object), right = try await target.migrationRead(indexed[object.name]!)
            guard left.count == right.count, SHA256.hash(data: left) == SHA256.hash(data: right) else {
                throw LentaError.message(L10n.tr("В выбранной папке уже есть другая версия данных Lenta. Выберите пустую папку; исходное хранилище не изменено."))
            }
        }
        try progress(0, sourceFiles.count)
        for (index, object) in sourceFiles.enumerated() {
            if indexed[object.name] == nil {
                let bytes = try await source.migrationRead(object)
                guard bytes.count <= OperationCodec.maximumBytes else { throw HistoryError.oversizedRecord }
                try await target.migrationWrite(name: object.name, bytes: bytes)
            }
            try progress(index + 1, sourceFiles.count)
        }
        let copied = try await target.migrationObjects()
        guard copied.count <= 30000, Set(copied.map(\.name)).count == copied.count else {
            throw LentaError.message(L10n.tr("В хранилище есть дубликаты. Перенос остановлен, исходные данные сохранены."))
        }
        let final = Dictionary(uniqueKeysWithValues: copied.map { ($0.name, $0) })
        for object in sourceFiles {
            try progress(sourceFiles.count, sourceFiles.count)
            guard let destination = final[object.name] else { throw LentaError.message(L10n.tr("Не все файлы перенесены. Старое хранилище сохранено.")) }
            // Unchanged existing objects were compared before any writes.
            if indexed[object.name] == destination { continue }
            let a = try await source.migrationRead(object), b = try await target.migrationRead(destination)
            guard a.count == b.count, SHA256.hash(data: a) == SHA256.hash(data: b) else { throw LentaError.message(L10n.tr("Проверка переноса не прошла. Старое хранилище сохранено.")) }
        }
        // Confirm revisions after the media reads: a later file may suspend the task
        // while another device changes a file whose bytes already matched.
        let finalSource = try await source.migrationObjects()
        guard finalSource.count == sourceFiles.count, Set(finalSource) == Set(sourceFiles) else {
            throw LentaError.message(L10n.tr("Источник изменился во время переноса. Закройте Lenta на остальных Mac и повторите. Исходные данные сохранены."))
        }
        let confirmedTargets = try await target.migrationObjects()
        guard confirmedTargets.count <= 30000, Set(confirmedTargets.map(\.name)).count == confirmedTargets.count else {
            throw LentaError.message(L10n.tr("В хранилище есть дубликаты. Перенос остановлен, исходные данные сохранены."))
        }
        let confirmed = Set(confirmedTargets)
        guard sourceFiles.allSatisfy({ object in final[object.name].map(confirmed.contains) == true }) else {
            throw LentaError.message(L10n.tr("Проверка переноса не прошла. Старое хранилище сохранено."))
        }
    }
}

/// Written after copy verification, before changing either pointer. Only a
/// locally confirmed destination may be adopted on a later launch.
struct DriveRouteChange: Codable, Equatable {
    static let key = "drive-route-pending"
    let account: String
    let source: DriveLocation
    let destination: DriveLocation
    let approvedShared: Bool

    static var interrupted: LentaError {
        .message(L10n.tr("Перенос не завершён. Проверьте подключение к Google Drive и повторите синхронизацию."))
    }

    @MainActor static func pending(in store: any SecretStore) throws -> Self? {
        guard let data = try store.get(key) else { return nil }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    @MainActor func prepare(in store: any SecretStore, replacing previous: Self? = nil) throws {
        guard try Self.pending(in: store) == previous, previous == nil || previous?.account == account, !account.isEmpty, source.valid, destination.valid,
              destination.folderID != nil else { throw Self.interrupted }
        try store.set(JSONEncoder().encode(self), account: Self.key)
    }

    @MainActor func finish(in store: any SecretStore, account current: String?, remote: DriveLocation?) throws -> DriveLocation {
        guard let remote, current == account, !account.isEmpty, source.valid, destination.valid, remote.valid,
              let id = destination.folderID, try Self.pending(in: store) == self else { throw Self.interrupted }
        let selected: DriveLocation
        if remote.folderID == id {
            selected = destination
            if approvedShared {
                try store.set(Data(id.utf8), account: "trusted-drive-folder")
            } else if try store.get("trusted-drive-folder") == Data(id.utf8) {
                try store.remove("trusted-drive-folder")
            }
        } else if remote.folderID == source.folderID {
            selected = source
        } else { throw Self.interrupted }
        try store.set(JSONEncoder().encode(selected), account: "drive-location")
        try store.remove(Self.key)
        return selected
    }
}
