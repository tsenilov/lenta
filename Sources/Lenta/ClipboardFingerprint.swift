import CryptoKit
import Foundation
import LentaCore

extension SHA256.Digest {
    var lowercaseHex: String {
        let digits = Array("0123456789abcdef".utf8)
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for byte in self {
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

enum ClipboardFingerprint {
    /// Preserve the byte stream used by earlier versions to deduplicate local history.
    static func make(_ items: [ClipItem]) -> String {
        var digest = SHA256()
        for (index, item) in items.enumerated() {
            if items.count > 1 { digest.update(data: Data("item:\(index)".utf8)) }
            for key in item.representations.keys.sorted() {
                digest.update(data: Data(key.utf8))
                digest.update(data: item.representations[key]!)
            }
            if let rich = item.rtfd {
                digest.update(data: Data("rtfd".utf8))
                digest.update(data: rich)
            }
        }
        return digest.finalize().lowercaseHex
    }

    /// Avoid scheduling a worker for a short copy. Keep large files, rich payloads
    /// and batches off the main actor regardless of their displayed text length.
    @MainActor static func forCapture(_ items: [ClipItem], byteCount: Int) async -> String {
        if items.count == 1, items[0].representations.count <= 8, byteCount <= 16_384 {
            return make(items)
        }
        return await Task.detached(priority: .userInitiated) { make(items) }.value
    }
}
