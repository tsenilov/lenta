import AppKit
import ImageIO
import LentaCore

/// ImageIO/CoreGraphics work runs one job at a time, never in SwiftUI.body.
/// Cancellation drops queued jobs and prevents late results from entering cache.
private final class ThumbnailOperation: Operation, @unchecked Sendable {
    let images: [Data]
    let pdf: Data?
    let maximumEdge: Int
    private(set) var result: CGImage?
    init(images: [Data], pdf: Data?, maximumEdge: Int) {
        self.images = images; self.pdf = pdf; self.maximumEdge = maximumEdge
    }
    override func main() {
        guard !isCancelled else { return }
        let decoded: CGImage? = autoreleasepool {
            if let pdf, let provider = CGDataProvider(data:pdf as CFData),
               let document = CGPDFDocument(provider), let page = document.page(at:1) {
                let box = page.getBoxRect(.cropBox)
                guard box.minX.isFinite, box.minY.isFinite, box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else { return nil }
                let scale = CGFloat(maximumEdge) / max(box.width,box.height)
                guard scale.isFinite, scale > 0 else { return nil }
                let swapsAxes = page.rotationAngle % 180 != 0
                let displayWidth = swapsAxes ? box.height : box.width
                let displayHeight = swapsAxes ? box.width : box.height
                let width = min(maximumEdge, max(1, Int(ceil(displayWidth * scale))))
                let height = min(maximumEdge, max(1, Int(ceil(displayHeight * scale))))
                guard let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                context.setFillColor(CGColor(gray:1,alpha:1)); context.fill(CGRect(x:0,y:0,width:CGFloat(width),height:CGFloat(height)))
                context.concatenate(page.getDrawingTransform(.cropBox,rect:CGRect(x:0,y:0,width:CGFloat(width),height:CGFloat(height)),rotate:0,preserveAspectRatio:true))
                guard !isCancelled else { return nil }; context.drawPDFPage(page)
                return context.makeImage()
            }
            for data in images {
                guard !isCancelled else { return nil }
                guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
                else { continue }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: maximumEdge
                ]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { continue }
                return cg
            }
            return nil
        }
        if !isCancelled { result = decoded }
    }
}

@MainActor final class ClipThumbnail {
    enum Resolution: String, Sendable {
        case thumbnail, preview
        var maximumEdge: Int { self == .preview ? 4096 : 600 }
    }

    private final class Waiter: @unchecked Sendable {
        let id = UUID()
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    private final class Decode {
        let id = UUID()
        let operation: ThumbnailOperation
        var waiters: [UUID: (Waiter, CheckedContinuation<NSImage?, Never>)] = [:]

        init(operation: ThumbnailOperation) {
            self.operation = operation
        }
    }

    private static let shared: ClipThumbnail = {
        let queue = OperationQueue()
        queue.name = "Lenta.Thumbnails"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return ClipThumbnail(queue: queue)
    }()
    private let queue: OperationQueue
    private let now: () -> Date
    private let cache = NSCache<NSString, NSImage>()
    private var failed: [String: Date] = [:]
    private var decoding: [String: Decode] = [:]

    init(queue: OperationQueue, now: @escaping () -> Date = Date.init) {
        self.queue = queue
        self.now = now
        cache.countLimit = 128
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    static func image(id: UUID, content: ClipContent) async -> NSImage? {
        await shared.lookupImage(id: id, content: content)
    }

    static func preview(id: UUID, content: ClipContent) async -> NSImage? {
        await shared.lookupImage(id: id, content: content, resolution: .preview)
    }

    func lookupImage(id: UUID, content: ClipContent, resolution: Resolution = .thumbnail,
                     didRegister: (() -> Void)? = nil) async -> NSImage? {
        guard !Task.isCancelled else { return nil }
        let key = resolution.rawValue + ":" + id.uuidString + ":" + content.fingerprint
        if let existing = cache.object(forKey: key as NSString) { return existing }
        if let date = failed[key], now().timeIntervalSince(date) < 60 { return nil }
        let waiter = Waiter()
        let image: NSImage? = await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                if let decode = decoding[key] {
                    decode.waiters[waiter.id] = (waiter, continuation)
                    didRegister?()
                    return
                }
                guard let operation = makeOperation(content, resolution: resolution) else {
                    continuation.resume(returning: nil)
                    return
                }
                let decode = Decode(operation: operation)
                let generation = decode.id
                decode.waiters[waiter.id] = (waiter, continuation)
                decoding[key] = decode
                operation.completionBlock = { [weak self, weak operation] in
                    let result = operation?.result
                    Task { @MainActor in self?.finish(key: key, generation: generation, result: result, resolution: resolution) }
                }
                queue.addOperation(operation)
                didRegister?()
            }
        }, onCancel: {
            waiter.cancel()
            Task { @MainActor in self.cancel(key: key, waiter: waiter.id) }
        })
        return Task.isCancelled ? nil : image
    }

    private func makeOperation(_ content: ClipContent, resolution: Resolution) -> ThumbnailOperation? {
        let representations = [content.representations] + (content.additionalItems ?? []).map(\.representations)
        var images = representations.flatMap { reps in ClipContent.imageTypes.compactMap { reps[$0] } }
        // Legacy RTFD attachment import still requires AppKit on the main actor.
        // Direct image/PDF payloads avoid document parsing entirely.
        var pdf = content.representations["com.adobe.pdf"]
        if images.isEmpty && pdf == nil {
            images = RichClipboard.imageBytes(content)
            if images.isEmpty {
                pdf = representations.dropFirst().lazy.compactMap { $0["com.adobe.pdf"] }.first
            }
        }
        guard !images.isEmpty || pdf != nil else { return nil }
        let operation = ThumbnailOperation(images: images, pdf: pdf, maximumEdge: resolution.maximumEdge)
        if resolution == .preview { operation.queuePriority = .high }
        return operation
    }

    private func finish(key: String, generation: UUID, result decoded: CGImage?, resolution: Resolution) {
        guard let decode = decoding[key], decode.id == generation else { return }
        decoding.removeValue(forKey: key)
        let image: NSImage?
        if !decode.waiters.values.contains(where: { !$0.0.isCancelled }) {
            image = nil
        } else if let decoded {
            let thumbnail = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
            if resolution == .thumbnail {
                cache.setObject(thumbnail, forKey: key as NSString, cost: decoded.bytesPerRow * decoded.height)
                failed.removeValue(forKey: key)
            }
            image = thumbnail
        } else {
            if resolution == .thumbnail {
                if failed[key] == nil, failed.count >= 256,
                   let oldest = failed.min(by: { $0.value < $1.value })?.key {
                    failed.removeValue(forKey: oldest)
                }
                failed[key] = now()
            }
            image = nil
        }
        for (waiter, continuation) in decode.waiters.values {
            continuation.resume(returning: waiter.isCancelled ? nil : image)
        }
    }

    private func cancel(key: String, waiter: UUID) {
        guard let decode = decoding[key], let (_, continuation) = decode.waiters.removeValue(forKey: waiter) else { return }
        if decode.waiters.isEmpty {
            decoding.removeValue(forKey: key)
            decode.operation.cancel()
        }
        continuation.resume(returning: nil)
    }
}
