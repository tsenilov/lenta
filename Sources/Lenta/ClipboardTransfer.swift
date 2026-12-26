import AppKit
import Darwin
import UniformTypeIdentifiers
import LentaCore

@MainActor enum ClipboardTransfer {
    static func validatedContents(_ clips: some Sequence<Clip>, plain: Bool) throws -> [ClipContent] {
        var contents: [ClipContent] = []
        var remainingItems = 256
        for clip in clips {
            guard !clip.deleted, let content = clip.content?.value else { throw LentaError.message(L10n.tr("Выберите доступные карточки.")) }
            // Count the primary item and extras without decoding text or building items.
            let itemCount = 1 + (content.additionalItems?.count ?? 0)
            guard itemCount <= remainingItems else { throw LentaError.message(L10n.tr("Слишком много данных для одной копии. Выберите меньше карточек.")) }
            remainingItems -= itemCount
            contents.append(content)
        }
        guard !contents.isEmpty else { throw LentaError.message(L10n.tr("Выберите доступные карточки.")) }
        guard !plain || contents.allSatisfy(\.supportsPlainText) else { throw LentaError.message(L10n.tr("Не у всех карточек есть текст.")) }
        var remainingBytes = OperationCodec.maximumRepresentationBytes
        for content in contents {
            let bytes = max(content.payloadBytes, content.plainText.utf8.count)
            guard bytes <= remainingBytes else { throw LentaError.message(L10n.tr("Слишком много данных для одной копии. Выберите меньше карточек.")) }
            remainingBytes -= bytes
        }
        return contents
    }
    private static func binaryType(_ item: ClipItem) -> String? {
        (ClipContent.imageTypes + ["com.adobe.pdf"]).first { item.representations[$0] != nil }
    }
    /// A text destination normally reads only the first pasteboard item. Several
    /// selected text cards therefore need one joined representation, not N strings.
    static func pasteboardItems(_ clips: [Clip], plain: Bool = false, separator: String = "\n\n") throws -> [NSPasteboardItem] {
        try transferItems(clips, plain: plain, separator: separator, dragging: false)
    }

    private static func transferItems(_ clips: [Clip], plain: Bool, separator: String, dragging: Bool) throws -> [NSPasteboardItem] {
        let contents = try validatedContents(clips,plain:plain)
        if plain {
            let text = contents.map(\.plainText).joined(separator: separator)
            guard text.utf8.count <= OperationCodec.maximumRepresentationBytes else {
                throw LentaError.message(L10n.tr("Слишком много данных для одной копии. Выберите меньше карточек."))
            }
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            return [item]
        }
        let sourceItems = contents.flatMap(\.items)
        let onlyFiles = sourceItems.allSatisfy { $0.rtfd == nil && ($0.text ?? "").isEmpty && binaryType($0) != nil }
        if clips.count > 1 && !onlyFiles {
            let item = NSPasteboardItem()
            item.setString(contents.map(\.plainText).filter { !$0.isEmpty }.joined(separator:"\n\n"),forType:.string)
            let attachments = sourceItems.contains { $0.hasImage || $0.representations["com.adobe.pdf"] != nil }
            if !attachments && !sourceItems.contains(where:{ $0.representations[NSPasteboard.PasteboardType.rtf.rawValue] != nil }) {
                return [item]
            }
            let document = RichClipboard.document(contents)
            let range = NSRange(location:0,length:document.length)
            let rich = attachments ? document.rtfd(from:range,documentAttributes:[:]) : document.rtf(from:range,documentAttributes:[:])
            guard let rich, rich.count <= OperationCodec.maximumRepresentationBytes else { throw LentaError.message(L10n.tr("Слишком много данных для одной копии. Выберите меньше карточек.")) }
            item.setData(rich,forType:attachments ? RichClipboard.rtfdType : .rtf)
            return [item]
        }
        return sourceItems.map { source in
            let item = NSPasteboardItem()
            for (type,bytes) in source.representations { item.setData(bytes,forType:NSPasteboard.PasteboardType(type)) }
            if let rich = source.rtfd { item.setData(rich,forType:RichClipboard.rtfdType) }
            if let text = source.text, source.representations[NSPasteboard.PasteboardType.string.rawValue] == nil { item.setString(text,forType:.string) }
            if let type = binaryType(source), let bytes = source.representations[type] {
                if ClipContent.imageTypes.contains(type), type != "public.png", type != "public.tiff",
                   let bitmap = NSBitmapImageRep(data:bytes), let png = bitmap.representation(using:.png,properties:[:]) { item.setData(png,forType:.png) }
                // RichClipboard sets fileName when importing a file. Preserve
                // those Finder copies without offering a file for raw bytes.
                if dragging || source.fileName?.isEmpty == false {
                    let file = DragExportFile(data: bytes, type: type, name: source.fileName)
                    item.setDataProvider(DragFileDataProvider(file: file), forTypes: [.fileURL])
                }
            }
            return item
        }
    }
    static func dragItems(_ clips: [Clip]) throws -> [NSPasteboardItem] {
        if clips.count == 1, let clip = clips.first, !clip.deleted, let content = clip.content?.value {
            _ = try validatedContents(clips,plain:false)
            return [dragItem(ClipReference(id:clip.id),content:content)]
        }
        let items = try transferItems(clips, plain: false, separator: "\n\n", dragging: true)
        let references = clips.map { ClipReference(id:$0.id) }
        items.first?.setData(try JSONEncoder().encode(references),forType:NSPasteboard.PasteboardType(UTType.lentaClipReference.identifier))
        ClipReference.localDragIDs = references.map(\.id)
        return items
    }
    static func dragItem(_ reference: ClipReference, content: ClipContent) -> NSPasteboardItem {
        ClipReference.localDragIDs = [reference.id]
        let item = NSPasteboardItem()
        item.setData(try! JSONEncoder().encode(reference), forType: NSPasteboard.PasteboardType(UTType.lentaClipReference.identifier))
        for (type, bytes) in content.representations { item.setData(bytes, forType: NSPasteboard.PasteboardType(type)) }
        if !content.plainText.isEmpty { item.setString(content.plainText, forType: .string) }
        if content.isComposite {
            let document = RichClipboard.document(content,forTransfer:true)
            if let data = document.rtfd(from: NSRange(location: 0, length: document.length), documentAttributes: [:]) { item.setData(data, forType: RichClipboard.rtfdType) }
        }
        if let type = (ClipContent.imageTypes + ["com.adobe.pdf"]).first(where: { content.representations[$0] != nil }), let data = content.representations[type] {
            item.setDataProvider(DragFileDataProvider(file: DragExportFile(data: data, type: type, name: content.fileName)), forTypes: [.fileURL])
        }
        return item
    }
    static func provider(_ reference: ClipReference, content: ClipContent) -> NSItemProvider {
        let provider = NSItemProvider()
        let id = try! JSONEncoder().encode(reference)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.lentaClipReference.identifier, visibility: .all) { done in done(id, nil); return nil }
        var reps = content.representations
        if !content.plainText.isEmpty { reps[NSPasteboard.PasteboardType.string.rawValue] = Data(content.plainText.utf8) }
        if content.isComposite {
            let document = RichClipboard.document(content,forTransfer:true)
            if let data = document.rtfd(from: NSRange(location: 0, length: document.length), documentAttributes: [:]) { reps[RichClipboard.rtfdType.rawValue] = data }
        }
        for (type, bytes) in reps.sorted(by: { $0.key < $1.key }) {
            provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { done in done(bytes, nil); return nil }
        }
        let types = ClipContent.imageTypes + ["com.adobe.pdf"]
        if let type = types.first(where: { content.representations[$0] != nil }), let data = content.representations[type] {
            let file = DragExportFile(data: data, type: type, name: content.fileName)
            provider.suggestedName = file.name
            provider.registerFileRepresentation(forTypeIdentifier: type, fileOptions: [], visibility: .all) { done in
                do { done(try file.url(), false, nil) } catch { done(nil, false, error) }; return nil
            }
            provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { done in
                do { done(Data(try file.url().absoluteString.utf8), nil) } catch { done(nil, error) }; return nil
            }
        } else { provider.suggestedName = "Lenta" }
        return provider
    }
}

/// Plaintext is materialized on demand for a drag or a copy of an imported file.
/// The receiving application may read asynchronously after the drop completes.
final class DragExportFile: @unchecked Sendable {
    private static let directoryPrefix = "LentaDrag-"
    private static let lifetime: TimeInterval = 600
    typealias ExpiryScheduler = (TimeInterval, @escaping @Sendable () -> Void) -> Void

    private struct ExportDirectory: Equatable, Sendable {
        let url: URL
        let device: dev_t
        let inode: ino_t
        let created: Date

        init?(_ url: URL) {
            let name = url.lastPathComponent
            let prefix = DragExportFile.directoryPrefix
            guard name.hasPrefix(prefix), let id = UUID(uuidString: String(name.dropFirst(prefix.count))),
                  name == prefix + id.uuidString else { return nil }
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_uid == geteuid(),
                  (info.st_mode & S_IFMT) == S_IFDIR, (info.st_mode & 0o7777) == 0o700 else { return nil }
            self.url = url
            device = info.st_dev
            inode = info.st_ino
            created = Date(timeIntervalSince1970: TimeInterval(info.st_birthtimespec.tv_sec)
                           + TimeInterval(info.st_birthtimespec.tv_nsec) / 1e9)
        }

        func remove() {
            guard ExportDirectory(url) == self else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }

    let name: String
    private let data: Data
    private let lock = NSLock()
    private var cached: URL?
    init(data: Data, type: String, name: String?) {
        self.data = data
        let ext = UTType(type)?.preferredFilenameExtension ?? "bin"
        let stem = ((name ?? "Lenta image") as NSString).deletingPathExtension
            .filter { $0.isLetter || $0.isNumber || " -_".contains($0) }.prefix(80)
        self.name = (stem.isEmpty ? "Lenta" : String(stem)) + "." + ext
    }
    func url() throws -> URL {
        lock.lock(); defer { lock.unlock() }
        if let cached, FileManager.default.fileExists(atPath: cached.path) { return cached }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(Self.directoryPrefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent(name)
        do { try data.write(to: url, options: .atomic); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
        cached = url
        if let export = ExportDirectory(directory) {
            Self.scheduleExpiry(Self.lifetime) { export.remove() }
        }
        return url
    }

    private static func scheduleExpiry(_ delay: TimeInterval, action: @escaping @Sendable () -> Void) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: action)
    }

    static func resumeExpiry(in root: URL = FileManager.default.temporaryDirectory, now: Date = Date(),
                             schedule: ExpiryScheduler = scheduleExpiry) {
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for url in entries {
            guard let export = ExportDirectory(url) else { continue }
            let remaining = lifetime - max(0, now.timeIntervalSince(export.created))
            if remaining <= 0 { export.remove() }
            else { schedule(remaining) { export.remove() } }
        }
    }
}

private final class DragFileDataProvider: NSObject, NSPasteboardItemDataProvider {
    let file: DragExportFile
    init(file: DragExportFile) { self.file = file }
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let url = try? file.url() { item.setString(url.absoluteString, forType: type) }
    }
}
