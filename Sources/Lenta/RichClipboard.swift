import AppKit
import UniformTypeIdentifiers
import ImageIO
import LentaCore

@MainActor protocol ClipboardReadSource {
    var changeCount: Int { get }
    var pasteboardItems: [NSPasteboardItem]? { get }
}

extension NSPasteboard: ClipboardReadSource {}

/// Reads only bytes supplied by the source. HTML image URLs are never fetched.
@MainActor enum RichClipboard {
    static let rtfdType = NSPasteboard.PasteboardType("com.apple.flat-rtfd")
    struct Capture {
        var items: [ClipItem] = []
        var unresolvedImages = 0
        var skippedCount = 0
    }

    struct FileFormat: Sendable { let identifier: String; let isImage: Bool }
    typealias FileMetadata = (URL) throws -> (fileSize: Int?, format: FileFormat?)

    private enum ResultItem: Sendable {
        case captured(ClipItem, missing: Int = 0, inputBytes: Int = 0)
        case skipped(String? = nil, inputBytes: Int = 0)
        case overBudget
    }

    private struct Batch {
        var remaining: Int
        var capture = Capture()
        var overBudget = 0
        var notices: [String] = []

        mutating func append(_ result: ResultItem) {
            switch result {
            case .captured(let item, let missing, let inputBytes):
                // Charge the larger representation. Compression must not let
                // a batch read 32 large originals on a slow volume.
                let cost = max(item.byteCount, inputBytes)
                guard cost <= remaining else {
                    remaining = max(0, remaining - inputBytes)
                    overBudget += 1
                    return
                }
                remaining -= cost
                capture.items.append(item)
                capture.unresolvedImages = min(10000, capture.unresolvedImages + missing)
            case .skipped(let message, let inputBytes):
                remaining = max(0, remaining - inputBytes)
                if let message { notices.append(message) }
            case .overBudget:
                overBudget += 1
            }
        }

        mutating func finish(total: Int, skipped: (String) -> Void) -> Capture {
            capture.skippedCount = total - capture.items.count
            notices.forEach(skipped)
            if overBudget > 0 {
                skipped(L10n.tr("Пропущено элементов из-за общего лимита 100 МБ: {0}.", arguments: [String(overBudget)]))
            }
            if total > 32 {
                skipped(L10n.tr("Пропущено элементов буфера сверх лимита в 32: {0}.", arguments: [String(total - 32)]))
            }
            return capture
        }
    }

    nonisolated static func metadata(_ url: URL) throws -> (fileSize: Int?, format: FileFormat?) {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentTypeKey])
        guard values.isRegularFile == true, let type = values.contentType else { return (values.fileSize, nil) }
        let isImage = type.conforms(to: .image)
        guard isImage || type.conforms(to: .pdf) else { return (values.fileSize, nil) }
        return (values.fileSize, FileFormat(identifier: type.identifier, isImage: isImage))
    }

    nonisolated private static func readFile(_ url: URL, position: Int, maximumBytes: Int, remaining: Int,
                                             fileMetadata: FileMetadata) -> ResultItem {
        // File names are clipboard content. Identify a skipped item by its
        // position, including when a system error mentions the full path.
        let label = "#\(position)"
        var inputBytes = 0
        do {
            try Task.checkCancellation()
            let meta = try fileMetadata(url)
            guard let format = meta.format else {
                return .skipped(L10n.tr("Файл «{0}» пропущен. Поддерживаются только файлы изображений и PDF.", arguments: [label]))
            }
            guard let size = meta.fileSize else { throw CocoaError(.fileReadUnknown) }
            guard size <= maximumBytes else { throw HistoryError.oversizedRecord }
            guard size <= remaining else { return .overBudget }
            try Task.checkCancellation()
            // BoundedFile reads in 64 KiB pieces and checks the actual length.
            let data = try BoundedFile.read(url, maximumBytes: min(remaining, maximumBytes))
            inputBytes = data.count
            try Task.checkCancellation()
            if format.isImage, !ClipContent.imageTypes.contains(format.identifier) {
                guard let bitmap = NSBitmapImageRep(data: data),
                      let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileReadCorruptFile) }
                guard png.count <= maximumBytes else { throw HistoryError.oversizedRecord }
                return .captured(ClipItem(representations: ["public.png": png], fileName: url.lastPathComponent), inputBytes: inputBytes)
            }
            return .captured(ClipItem(representations: [format.identifier: data], fileName: url.lastPathComponent))
        } catch HistoryError.oversizedRecord {
            return .skipped(L10n.tr("Файл «{0}» превышает лимит истории в 100 МБ.", arguments: [label]), inputBytes: inputBytes)
        } catch {
            return .skipped(L10n.tr("Не удалось прочитать «{0}»: {1}", arguments: [label, Diagnostic.errorCodes(error)]), inputBytes: inputBytes)
        }
    }

    // The monitor uses this path. Keep pasteboard objects on the main actor,
    // pass just one file URL and its remaining allowance to a worker at a time.
    static func readAsync(_ pasteboard: any ClipboardReadSource, maximumTotalBytes: Int = OperationCodec.maximumRepresentationBytes,
                          fileMetadata: @escaping @Sendable (URL) throws -> (fileSize: Int?, format: FileFormat?) = { try metadata($0) },
                          isCurrent: (Int) -> Bool, skipped: (String) -> Void) async -> Capture? {
        // Share one fresh version sample with the monitor at each boundary.
        // Standalone readers still reject replacements regardless of their predicate.
        let count = pasteboard.changeCount
        guard !Task.isCancelled, isCurrent(count) else { return nil }
        func valid() -> Bool { !Task.isCancelled && count == pasteboard.changeCount && isCurrent(count) }
        let items = pasteboard.pasteboardItems ?? []
        var batch = Batch(remaining: maximumTotalBytes)
        let limit = OperationCodec.maximumRepresentationBytes
        for (index, item) in items.prefix(32).enumerated() {
            guard valid() else { return nil }
            if let url = autoreleasepool(invoking: { inspect(item, maximumBytes: limit, batch: &batch) }) {
                guard valid() else { return nil }
                let remaining = batch.remaining
                let worker = Task.detached(priority: .utility) {
                    autoreleasepool { readFile(url, position: index + 1, maximumBytes: limit, remaining: remaining, fileMetadata: fileMetadata) }
                }
                let result = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
                guard valid() else { return nil }
                batch.append(result)
            } else {
                await Task.yield()
            }
        }
        guard valid() else { return nil }
        return batch.finish(total: items.count, skipped: skipped)
    }

    static func read(_ pasteboard: NSPasteboard, maximumBytes: Int = OperationCodec.maximumRepresentationBytes,
                     skipped: (String) -> Void) -> Capture {
        let count = pasteboard.changeCount
        var notices: [String] = []
        let capture = read(items: pasteboard.pasteboardItems ?? [], maximumBytes: maximumBytes, fileMetadata: metadata) {
            notices.append($0)
        }
        guard count == pasteboard.changeCount else { return Capture() }
        notices.forEach(skipped)
        return capture
    }

    static func read(items: [NSPasteboardItem], maximumBytes: Int = OperationCodec.maximumRepresentationBytes,
                     maximumTotalBytes: Int = OperationCodec.maximumRepresentationBytes,
                     fileMetadata: FileMetadata, skipped: (String) -> Void) -> Capture {
        var batch = Batch(remaining: maximumTotalBytes)
        for (index, item) in items.prefix(32).enumerated() {
            autoreleasepool {
                if let url = inspect(item, maximumBytes: maximumBytes, batch: &batch) {
                    let result = readFile(url, position: index + 1, maximumBytes: maximumBytes, remaining: batch.remaining, fileMetadata: fileMetadata)
                    batch.append(result)
                }
            }
        }
        return batch.finish(total: items.count, skipped: skipped)
    }

    private static func inspect(_ item: NSPasteboardItem, maximumBytes: Int, batch: inout Batch) -> URL? {
        guard batch.remaining > 0 else { batch.append(.overBudget); return nil }
        if let value = item.string(forType: .fileURL), let url = URL(string: value), url.isFileURL {
            guard isContainerFile(url) else { return url }
            // Never probe another application's container or copy its path.
            for type in ClipContent.imageTypes + ["com.adobe.pdf"] {
                guard let data = item.data(forType: .init(type)), !data.isEmpty, data.count <= maximumBytes else { continue }
                batch.append(.captured(ClipItem(representations: [type: data])))
                break
            }
            return nil
        }
        do {
            let result = try readInline(item, remaining: batch.remaining)
            batch.append(result)
        } catch { batch.append(.overBudget) }
        return nil
    }

    private static func readInline(_ item: NSPasteboardItem, remaining: Int) throws -> ResultItem {
        var allowance = remaining, missing = 0
        func bytes(_ type: NSPasteboard.PasteboardType) throws -> Data? {
            guard let data = item.data(forType: type) else { return nil }
            guard data.count <= allowance else { throw HistoryError.oversizedRecord }
            allowance -= data.count
            return data
        }
        var reps: [String: Data] = [:]
        for type in [NSPasteboard.PasteboardType.string, .rtf, .html, .URL] {
            if let data = try bytes(type) { reps[type.rawValue] = data }
        }
        // Preserve text and image alternatives on the SAME pasteboard item.
        for type in ClipContent.imageTypes + ["com.adobe.pdf"] {
            if let data = try bytes(NSPasteboard.PasteboardType(type)) { reps[type] = data; break }
        }
        let explicitText = item.string(forType: .string)
        var plain = explicitText ?? item.string(forType: .URL)
        var rich: Data?
        if let data = try bytes(rtfdType), data.count <= OperationCodec.maximumRepresentationBytes,
           let document = NSAttributedString(rtfd: data, documentAttributes: nil) {
            if explicitText == nil { plain = cleaned(document.string) }
            if hasImageAttachment(document) { rich = data }
            else if reps[NSPasteboard.PasteboardType.rtf.rawValue] == nil { reps[NSPasteboard.PasteboardType.rtf.rawValue] = document.rtf(from: NSRange(location: 0, length: document.length), documentAttributes: [:]) }
        } else if let html = reps[NSPasteboard.PasteboardType.html.rawValue] {
            let archive = try bytes(NSPasteboard.PasteboardType("com.apple.webarchive"))
            let parsed = htmlDocument(html, archive: archive, attachmentLimit: remaining - html.count)
            missing += parsed.missing
            if let document = parsed.document {
                if plain == nil { plain = cleaned(document.string) }
                if hasImageAttachment(document) { rich = document.rtfd(from: NSRange(location: 0, length: document.length), documentAttributes: [:]) }
            }
        }
        if plain == nil, let data = reps[NSPasteboard.PasteboardType.rtf.rawValue], let doc = NSAttributedString(rtf: data, documentAttributes: nil) { plain = cleaned(doc.string) }
        if let plain, !plain.isEmpty { reps[NSPasteboard.PasteboardType.string.rawValue] = Data(plain.utf8) }
        guard !reps.isEmpty || rich != nil else { return .skipped() }
        return .captured(ClipItem(representations: reps, text: plain, rtfd: rich), missing: missing, inputBytes: remaining - allowance)
    }

    // Work on the URL string only. Even a metadata lookup in another app's
    // container can trigger a system privacy alert.
    private static func isContainerFile(_ url: URL) -> Bool {
        var components: [Substring] = []
        for part in url.path(percentEncoded: false).lowercased().split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                _ = components.popLast()
                continue
            }
            if components.last == "library", part == "containers" || part == "group containers" {
                return true
            }
            components.append(part)
        }
        return false
    }

    static func cleaned(_ string: String) -> String { string.replacingOccurrences(of: "\u{fffc}", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func enumerateImageAttachments(in document: NSAttributedString,
                                                  using visit: (Data, UnsafeMutablePointer<ObjCBool>) -> Void) {
        document.enumerateAttribute(.attachment, in: NSRange(location: 0, length: document.length)) { value, _, stop in
            guard let attachment = value as? NSTextAttachment else { return }
            if let data = attachment.fileWrapper?.regularFileContents, NSImage(data: data) != nil {
                visit(data, stop)
            } else if let data = attachment.image?.tiffRepresentation {
                visit(data, stop)
            }
        }
    }

    static func hasImageAttachment(_ document: NSAttributedString) -> Bool {
        var found = false
        enumerateImageAttachments(in: document) { _, stop in
            found = true
            stop.pointee = true
        }
        return found
    }

    static func attachmentData(_ document: NSAttributedString) -> [Data] {
        var images: [Data] = []
        enumerateImageAttachments(in: document) { data, _ in images.append(data) }
        return images
    }

    static func imageBytes(_ content: ClipContent) -> [Data] {
        content.items.flatMap { item -> [Data] in
            if let rtfd = item.rtfd, let doc = NSAttributedString(rtfd: rtfd, documentAttributes: nil) { return attachmentData(doc) }
            return ClipContent.imageTypes.compactMap { item.representations[$0] }.prefix(1).map { $0 }
        }
    }
    static func document(_ content: ClipContent, forTransfer: Bool = false) -> NSAttributedString {
        let document = NSMutableAttributedString(string: "")
        for item in content.items {
            if document.length > 0 { document.append(NSAttributedString(string: "\n")) }
            if let data = item.rtfd, let rich = NSAttributedString(rtfd: data, documentAttributes: nil) { document.append(rich); continue }
            if let data = item.representations[NSPasteboard.PasteboardType.rtf.rawValue],
               let rich = NSAttributedString(rtf:data,documentAttributes:nil) { document.append(rich) }
            else if let text = item.text, !text.isEmpty {
                let attributes:[NSAttributedString.Key:Any] = forTransfer ? [:] : [.font:NSFont.systemFont(ofSize:16),.foregroundColor:NSColor.labelColor]
                document.append(NSAttributedString(string:text,attributes:attributes))
            }
            if let type = ClipContent.imageTypes.first(where: { item.representations[$0] != nil }), let data = item.representations[type] {
                if document.length > 0 { document.append(NSAttributedString(string: "\n")) }
                document.append(NSAttributedString(attachment: attachment(data, type: type)))
            } else if let pdf = item.representations["com.adobe.pdf"] {
                document.append(NSAttributedString(attachment:attachment(pdf,type:"com.adobe.pdf")))
            }
        }
        return document
    }

    static func document(_ contents: [ClipContent]) -> NSAttributedString {
        let result = NSMutableAttributedString(string:"")
        for content in contents {
            if result.length > 0 { result.append(NSAttributedString(string:"\n\n")) }
            result.append(document(content,forTransfer:true))
        }
        return result
    }

    private static func htmlDocument(_ html: Data, archive: Data?, attachmentLimit: Int) -> (document: NSAttributedString?, missing: Int) {
        guard html.count <= OperationCodec.maximumRepresentationBytes,
              let string = String(data: html, encoding: .utf8) ?? String(data: html, encoding: .utf16),
              let xml = try? XMLDocument(data: Data(("<meta http-equiv=\"Content-Type\" content=\"text/html; charset=utf-8\">" + string).utf8), options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]) else { return (nil, 0) }
        var resources: [String: Data] = [:]
        if let archive, archive.count <= OperationCodec.maximumRepresentationBytes,
           let object = try? PropertyListSerialization.propertyList(from: archive, options: [], format: nil) as? [String: Any] {
            for resource in (object["WebSubresources"] as? [[String: Any]] ?? []).prefix(128) {
                if let url = resource["WebResourceURL"] as? String, let data = resource["WebResourceData"] as? Data,
                   (resource["WebResourceMIMEType"] as? String)?.hasPrefix("image/") == true { resources[url] = data }
            }
        }
        let result = NSMutableAttributedString(string: "")
        var missing = 0, remaining = attachmentLimit
        func walk(_ node: XMLNode) {
            if node.kind == .text { result.append(NSAttributedString(string: node.stringValue ?? "", attributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.labelColor])); return }
            let name = node.name?.lowercased() ?? ""
            if ["head", "script", "style", "iframe", "object"].contains(name) { return }
            if name == "img", let element = node as? XMLElement {
                let src = element.attribute(forName: "src")?.stringValue ?? ""
                var bytes = resources[src]
                if src.hasPrefix("data:image/"), let comma = src.firstIndex(of: ","), src[..<comma].hasSuffix(";base64") {
                    bytes = Data(base64Encoded: String(src[src.index(after: comma)...]), options: .ignoreUnknownCharacters)
                }
                // Multiple <img> tags can reference the same webarchive resource.
                if let bytes, bytes.count <= remaining,
                   let source = CGImageSourceCreateWithData(bytes as CFData, nil), let type = CGImageSourceGetType(source) as String?, ClipContent.imageTypes.contains(type) {
                    remaining -= bytes.count
                    result.append(NSAttributedString(attachment: attachment(bytes, type: type)))
                } else { missing += 1 }
                return
            }
            if name == "br" { result.append(NSAttributedString(string: "\n")); return }
            for child in node.children ?? [] { walk(child) }
            if ["p", "div", "li", "blockquote", "h1", "h2", "h3"].contains(name), !result.string.hasSuffix("\n") { result.append(NSAttributedString(string: "\n")) }
        }
        if let root = xml.rootElement() { walk(root) }
        return (result, missing)
    }
    static func attachment(_ data: Data, type: String) -> NSTextAttachment {
        let wrapper = FileWrapper(regularFileWithContents: data)
        wrapper.preferredFilename = "image." + (UTType(type)?.preferredFilenameExtension ?? "png")
        return NSTextAttachment(fileWrapper: wrapper)
    }
}
