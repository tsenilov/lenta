import Foundation
import CryptoKit

struct SyncDevice: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var lastSeen: Date? = nil
    static let prefix = "lenta-device-v1-"
    var filename: String { Self.prefix + CloudVault.identity(Data(id.utf8)) + ".json" }
    var valid: Bool {
        !id.isEmpty && id.utf8.count <= 128 && !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && name.count <= 80 &&
        name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } && (lastSeen?.timeIntervalSince1970.isFinite ?? true)
    }
}
