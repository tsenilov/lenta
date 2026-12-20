import Foundation
import CryptoKit
import LentaCore

enum LentaError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

struct Vault: EnvelopeCipher {
    let key: SymmetricKey
    static let context = Data("org.lenta.clipboard/envelope/v1".utf8)
    init(rawKey: Data) throws {
        guard rawKey.count == 32 else { throw LentaError.message(L10n.tr("Ключ должен содержать 32 байта.")) }
        key = SymmetricKey(data: rawKey)
    }
    static func randomKey() throws -> Data {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { Data($0) }
    }
    func seal(_ data: Data) throws -> Data {
        guard let box = try AES.GCM.seal(data, using: key, authenticating: Self.context).combined else {
            throw LentaError.message(L10n.tr("Ошибка шифрования."))
        }
        return Data([1]) + box
    }
    func open(_ data: Data) throws -> Data {
        guard data.first == 1 else { throw LentaError.message(L10n.tr("Неизвестная версия зашифрованных данных.")) }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: data.dropFirst()), using: key, authenticating: Self.context)
    }
}
