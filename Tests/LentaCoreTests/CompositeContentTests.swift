import XCTest
@testable import LentaCore

final class CompositeContentTests: XCTestCase {
    func testPlainTextFilterUsesTheSamePartsAsPaste() throws {
        let whitespace = "\u{2003}\n"
        var card = ClipContent(kind: .text, text: "legacy", source: "Fixture", deviceName: "Mac", fingerprint: "text",
            additionalItems: [ClipItem(representations: [:], text: whitespace),
                              ClipItem(representations: ["public.utf8-plain-text": Data(whitespace.utf8)]),
                              ClipItem(representations: ["public.utf8-plain-text": Data()]),
                              ClipItem(representations: ["public.utf8-plain-text": Data([0xff])])])
        func check(_ expected: String) throws {
            var replica = Replica(device: "local")
            let id = UUID(), op = replica.make(.insert(card), clipID: id)
            try OperationCodec.validate(op)
            var filter = ClipFilter()
            filter.type = .text
            XCTAssertEqual(card.plainText, expected)
            XCTAssertEqual(card.supportsPlainText, !expected.isEmpty)
            XCTAssertEqual(filter.matches(try XCTUnwrap(replica.clips[id])), !expected.isEmpty)
        }
        try check("legacy")
        card.representations["public.utf8-plain-text"] = Data(whitespace.utf8)
        try check("")
        card.additionalItems?.append(ClipItem(representations: [:], text: " later "))
        try check(" later ")
        card.representations["public.utf8-plain-text"] = Data([0xff])
        try check("legacy\n later ")
        card.kind = .image
        try check(" later ")
        card.representations["public.utf8-plain-text"] = Data("first".utf8)
        try check("first\n later ")
    }

    func testImageWithOnlyUTF8CaptionSupportsPlainTextAfterRoundTrip() throws {
        let caption = "  Подпись к фотографии  "
        let original = ClipContent(kind: .image, text: "Photo.png", source: "Test", deviceName: "Mac", fingerprint: "raw-caption",
            representations: ["public.png": Data([1, 2])],
            additionalItems: [ClipItem(representations: ["public.utf8-plain-text": Data(caption.utf8)])])
        let card = try JSONDecoder().decode(ClipContent.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(card, original)
        XCTAssertNil(card.additionalItems?.first?.text)
        XCTAssertEqual(card.plainText, caption)
        XCTAssertTrue(card.supportsPlainText)

        var replica = Replica(device: "local")
        let id = UUID()
        try OperationCodec.validate(replica.make(.insert(card), clipID: id))
        var filter = ClipFilter()
        filter.type = .text
        XCTAssertTrue(filter.matches(try XCTUnwrap(replica.clips[id])))
    }

    func testPlainTextPreservesRepeatedItemsAndUsesOneRepresentationPerItem() {
        let repeated = ClipItem(representations: ["public.utf8-plain-text": Data("repeat".utf8)])
        let card = ClipContent(kind: .text, text: "first", source: "Test", deviceName: "Mac", fingerprint: "repeated",
            additionalItems: [
                repeated,
                ClipItem(representations: ["public.utf8-plain-text": Data("middle".utf8)], text: "middle"),
                ClipItem(representations: ["public.utf8-plain-text": Data([0xff])]),
                repeated,
                ClipItem(representations: ["public.utf8-plain-text": Data("alternative".utf8)], text: "last")
            ])
        XCTAssertEqual(card.plainText, "first\nrepeat\nmiddle\nrepeat\nlast")
    }

    func testCompoundPayloadRoundTripAndLegacyDecoding() throws {
        let content = ClipContent(kind: .text, text: "Caption", source: "Test", deviceName: "Mac", fingerprint: "mixed",
            representations: ["public.utf8-plain-text": Data("Caption".utf8)],
            additionalItems: [ClipItem(representations: ["public.png": Data([1,2,3])])], rtfd: Data([4,5]))
        var replica = Replica(device: "core"); let operation = replica.make(.insert(content), clipID: UUID())
        try OperationCodec.validate(operation)
        XCTAssertEqual(try JSONDecoder().decode(ClipContent.self, from: JSONEncoder().encode(content)), content)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(content)) as? [String: Any])
        for key in ["additionalItems", "rtfd", "fileName", "unresolvedImages"] { object.removeValue(forKey: key) }
        let legacy = try JSONDecoder().decode(ClipContent.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertFalse(legacy.isComposite); XCTAssertEqual(legacy.plainText, "Caption")
        var bad = content; bad.additionalItems = [ClipItem(representations: ["unknown.executable": Data([1])])]
        XCTAssertThrowsError(try OperationCodec.validate(replica.make(.insert(bad), clipID: UUID())))
        bad = content; bad.additionalItems = Array(repeating: ClipItem(representations: [:]), count: 32)
        XCTAssertThrowsError(try OperationCodec.validate(replica.make(.insert(bad), clipID: UUID())))
    }
    func testRenamePreservesStableIdentityAndConvergesAcrossOfflinePeers() throws {
        var a = CollectionCatalog(); try a.create("A", device: "a"); try a.create("B", device: "a")
        var b = a; let color = a.resolvedColors()["A"], order = a.names()
        try a.rename("A", to: "Работа", device: "a"); try b.merge(a)
        XCTAssertEqual(b.resolvedNames()["A"], "Работа"); XCTAssertEqual(b.names(), order)
        XCTAssertEqual(b.resolvedColors()["A"], color)
        XCTAssertFalse(b.isRemoved("A")); XCTAssertEqual(b.names(including: ["A"]).count, 2)
        XCTAssertThrowsError(try b.rename("B", to: "Работа", device: "b"))
        try a.rename("A", to: "A", device: "a"); try b.merge(a); XCTAssertEqual(b.resolvedNames()["A"], "A")
    }
    func testConcurrentDuplicateLabelsStayDistinctAndDeterministic() throws {
        var a = CollectionCatalog(); try a.create("A", device: "a"); try a.create("B", device: "a")
        var b = a
        try a.rename("A", to: "Общее", device: "a"); try b.rename("B", to: "Общее", device: "b")
        try a.merge(b); try b.merge(a)
        XCTAssertEqual(a.resolvedNames(), b.resolvedNames()); XCTAssertEqual(Set(a.resolvedNames().values).count, 2)
        XCTAssertEqual(a.colors.count, 2)
    }
}

extension CompositeContentTests {
    func testMetadataByteCountAndImageFlagsPreserveMixedContentSemantics() {
        let value = ClipContent(kind:.text,text:"Caption",source:"Test",deviceName:"Mac",fingerprint:"mixed",representations:["public.utf8-plain-text":Data("Caption".utf8)],additionalItems:[ClipItem(representations:["public.png":Data(repeating:1,count:17)])],rtfd:Data([2,3]))
        XCTAssertEqual(value.payloadBytes,26); XCTAssertTrue(value.hasImages); XCTAssertTrue(value.isComposite)
        var replica = Replica(device:"a"); let id = UUID()
        replica.make(.insert(ClipContent(kind:.text,text:"First\r\nSecond\nThird",source:"Test",deviceName:"Mac",fingerprint:"lines")),clipID:id)
        XCTAssertEqual(replica.clips[id]?.displayTitle,"First")
    }
}


extension CompositeContentTests {
    func testCompoundSearchIncludesCaptionInLaterPasteboardItems() {
        let content = ClipContent(kind:.image,text:"Photo.png",source:"Test",deviceName:"Mac",fingerprint:"mixed-search",representations:["public.png":Data([1,2])],additionalItems:[
            ClipItem(representations:[:],text:"Подпись к фотографии"),
            ClipItem(representations:["public.utf8-plain-text":Data("Second paragraph".utf8)])
        ])
        XCTAssertEqual(content.plainText, "Подпись к фотографии\nSecond paragraph")
        XCTAssertTrue(content.containsText("подпись")); XCTAssertTrue(content.containsText("paragraph"))
        XCTAssertTrue(content.containsText("Photo")); XCTAssertFalse(content.containsText("missing text"))
        var replica = Replica(device:"a"); let id = UUID()
        var pdf = content; pdf.additionalItems = [ClipItem(representations:["com.adobe.pdf":Data([3])])]
        replica.make(.insert(pdf),clipID:id)
        var filter = ClipFilter(); filter.type = .files
        XCTAssertTrue(filter.matches(replica.clips[id]!))
    }

    func testImageCaptionSearchAndExplicitCopyAfterJSONRoundTrip() throws {
        struct Image: Decodable { let name: String; let png: Data }
        struct Search: Decodable { let query: String; let matches: Bool }
        struct Copy: Decodable { let plainText: String }
        struct Vector: Decodable {
            let image: Image
            let caption: String
            let search: [Search]
            let explicitCopy: Copy
        }

        let json = #"""
        {
          "image": {
            "name": "sample.png",
            "png": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
          },
          "caption": "Схема маршрута",
          "search": [
            {"query": "маршрут", "matches": true},
            {"query": "архив", "matches": false}
          ],
          "explicitCopy": {"plainText": "Схема маршрута"}
        }
        """#
        let v = try JSONDecoder().decode(Vector.self, from: Data(json.utf8))
        let original = ClipContent(
            kind: .image, text: v.image.name, source: "Test",
            deviceName: "Device", fingerprint: "image-caption-01",
            representations: ["public.png": v.image.png],
            additionalItems: [ClipItem(representations: [:], text: v.caption)]
        )
        let encoded = try JSONEncoder().encode(original)
        let card = try JSONDecoder().decode(ClipContent.self, from: encoded)
        XCTAssertEqual(card.kind, .image)
        XCTAssertEqual(card.text, v.image.name)
        XCTAssertEqual(card.representations["public.png"], v.image.png)
        XCTAssertEqual(card.additionalItems?.first?.text, v.caption)

        // Поиск по карточке не использует результат копирования.
        for s in v.search {
            XCTAssertEqual(card.containsText(s.query), s.matches, s.query)
        }

        // Явное копирование: проверяем всю строку, а не вхождение подписи.
        let copied = card.plainText
        XCTAssertEqual(copied, v.explicitCopy.plainText)
    }
}
