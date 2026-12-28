import CryptoKit
import LentaCore
import XCTest
@testable import Lenta

final class ClipboardFingerprintTests: XCTestCase {
    // Match historical byte framing and formatting, including repeated representations.
    private func previous(_ items: [ClipItem]) -> String {
        var bytes = Data()
        for (index, item) in items.enumerated() {
            if items.count > 1 { bytes.append(contentsOf: "item:\(index)".utf8) }
            for key in item.representations.keys.sorted() {
                bytes.append(contentsOf: key.utf8)
                bytes.append(item.representations[key]!)
            }
            if let attachment = item.rtfd {
                bytes.append(contentsOf: "rtfd".utf8)
                bytes.append(attachment)
            }
        }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor func testSynchronousAndBackgroundCopiesMatchStoredFingerprints() async {
        let plain = ClipItem(representations: ["public.utf8-plain-text": Data("Привет\n🌍".utf8)])
        let link = ClipItem(representations: ["public.url": Data("https://example.invalid".utf8),
                                              "public.utf8-plain-text": Data("Title".utf8)])
        let rich = ClipItem(representations: ["public.png": Data([0, 255]), "public.rtf": Data([1])],
                            rtfd: Data([2, 0, 3]))
        var cases = [[plain], [link], [rich], [rich, plain, rich], [link, plain], [plain, link]]
        for size in [0, 16_384, 16_385, 2_097_152] {
            cases.append([ClipItem(representations: ["com.adobe.pdf": Data(repeating: 0xD5, count: size)])])
        }
        for items in cases {
            let expected = previous(items)
            XCTAssertEqual(ClipboardFingerprint.make(items), expected)
            let result = await ClipboardFingerprint.forCapture(items, byteCount: items.reduce(0) { $0 + $1.byteCount })
            XCTAssertEqual(result, expected)
        }
        XCTAssertNotEqual(ClipboardFingerprint.make([link, plain]), ClipboardFingerprint.make([plain, link]))
    }
}
