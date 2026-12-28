import CoreML
import Foundation
import ImageIO
import Vision
import os

enum LocalOCR {
    struct Recognition: Sendable {
        let text: String
        var provisional = false
    }

    static func recognize(_ images: [Data]) async throws -> String {
        try await recognizeWithQuality(images).text
    }

    static func recognizeWithQuality(_ images: [Data]) async throws -> Recognition {
        let work = Task.detached(priority: .utility) { () throws -> Recognition in
            var provisional = false
            var parts: [String] = []
            for bytes in images.prefix(32) {
                try Task.checkCancellation()
                let thumbnail: CGImage? = autoreleasepool {
                    guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
                    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 2048
                    ] as CFDictionary)
                }
                guard let thumbnail else { continue }
                let result = try await recognize(thumbnail)
                provisional = provisional || result.provisional
                parts.append(result.text)
                if parts.reduce(0, { $0 + $1.count }) >= 8192 { break }
            }
            try Task.checkCancellation()
            // A successful blank contributes one part. Retry only if every supplied image failed to decode.
            if !images.isEmpty && parts.isEmpty { throw CocoaError(.fileReadCorruptFile) }
            return Recognition(text: String(parts.joined(separator: "\n").prefix(8192)), provisional: provisional)
        }
        return try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
    }

    enum Failure: Error { case busy, timeout, unavailable }

    // Vision may stay inside perform() even after cancellation. Never queue more work
    // behind it, and release the slot only when the synchronous call actually returns.
    final class Worker: Sendable {
        private let occupied = OSAllocatedUnfairLock(initialState: false)

        var isBusy: Bool { occupied.withLock { $0 } }

        private func claim() -> Bool {
            occupied.withLock { busy in
                guard !busy else { return false }
                busy = true
                return true
            }
        }

        func run(timeout: Duration = .seconds(15), cancel: @escaping @Sendable () -> Void,
                 perform: @escaping @Sendable () throws -> String) async throws -> String {
            try Task.checkCancellation()
            guard claim() else { throw Failure.busy }
            let (events, completion) = AsyncThrowingStream<String, Error>.makeStream()
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            DispatchQueue.global(qos: .utility).async { [occupied] in
                let result = Result {
                    guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
                    return try autoreleasepool(invoking: perform)
                }
                occupied.withLock { $0 = false }
                switch result {
                case .success(let text): completion.yield(text); completion.finish()
                case .failure(let error): completion.finish(throwing: error)
                }
            }
            let deadline = Task {
                try await Task.sleep(for: timeout)
                completion.finish(throwing: Failure.timeout)
            }
            defer { deadline.cancel() }
            do {
                for try await value in events {
                    try Task.checkCancellation()
                    return value
                }
                throw CancellationError()
            } catch {
                if Task.isCancelled || (error as? Failure) == .timeout {
                    cancelled.withLock { $0 = true }
                    DispatchQueue.global(qos: .utility).async(execute: cancel)
                }
                try Task.checkCancellation()
                throw error
            }
        }
    }

    private static let accurateWorker = Worker()
    private static let cpuWorker = Worker()

    static func preferAccurate(_ accurate: () async throws -> String,
                               fallback: () async throws -> String) async throws -> String {
        try Task.checkCancellation()
        do {
            let text = try await accurate()
            try Task.checkCancellation()
            return text
        } catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            let text = try await fallback()
            try Task.checkCancellation()
            // Fast recognition may miss scripts supported only by accurate OCR.
            // Do not permanently mark this image blank after an accurate request failed.
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.unavailable }
            return text
        }
    }

    private static func recognize(_ image: CGImage) async throws -> Recognition {
        var provisional = false
        let text = try await preferAccurate({
            try await perform(image, cpu: false, worker: accurateWorker)
        }, fallback: {
            provisional = true
            return try await FastOCRProcess().recognize(image)
        })
        return Recognition(text: text, provisional: provisional)
    }

    static func fast(_ image: CGImage) async throws -> String {
        // An unresponsive accurate request can also block fast recognition
        // inside Vision in the same process, even on a different worker.
        if accurateWorker.isBusy { return try await FastOCRProcess().recognize(image) }
        return try await perform(image, cpu: true, worker: cpuWorker)
    }

    private static func perform(_ image: CGImage, cpu: Bool, worker: Worker) async throws -> String {
        let request = VNRecognizeTextRequest()
        return try await worker.run(cancel: { request.cancel() }) {
            request.recognitionLevel = cpu ? .fast : .accurate
            request.usesLanguageCorrection = true
            request.preferBackgroundProcessing = true
            let supported = try request.supportedRecognitionLanguages()
            request.recognitionLanguages = ["ru-RU", "en-US"].filter(supported.contains)
            if cpu {
                let stages = try request.supportedComputeStageDevices
                guard !stages.isEmpty else { throw Failure.unavailable }
                for (stage, devices) in stages {
                    guard let device = devices.first(where: { if case .cpu = $0 { return true }; return false })
                    else { throw Failure.unavailable }
                    request.setComputeDevice(device, for: stage)
                }
            }
            try VNImageRequestHandler(cgImage: image).perform([request])
            guard let results = request.results else { throw Failure.unavailable }
            return results.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }
    }
}

// The helper never opens files or inspects a clipboard. Input is a 4-byte
// big-endian width/height header and at most 2048 x 2048 grayscale samples.
private final class FastOCRProcess: @unchecked Sendable {
    private static let worker = LocalOCR.Worker()
    private static let maxText = 32_768
    private static let maxEdge = 2048
    private let process = Process()
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    private static func executable() throws -> URL {
        guard let executable = Bundle.main.executableURL else { throw LocalOCR.Failure.unavailable }
        if executable.lastPathComponent == "xctest" {
            let bundle = Bundle.allBundles.first { ["LentaMacTests.xctest", "LentaPackageTests.xctest"].contains($0.bundleURL.lastPathComponent) }
            guard let bundle else { throw LocalOCR.Failure.unavailable }
            return bundle.bundleURL.deletingLastPathComponent().appending(path: "Lenta")
        }
        guard executable.lastPathComponent == "Lenta" else { throw LocalOCR.Failure.unavailable }
        return executable
    }

    private func stop() {
        cancelled.withLock { flag in
            flag = true
            if process.isRunning { process.terminate() }
        }
    }

    func recognize(_ image: CGImage) async throws -> String {
        try await Self.worker.run(timeout: .seconds(15), cancel: { self.stop() }) {
            try self.perform(image)
        }
    }

    private func perform(_ image: CGImage) throws -> String {
        let w = image.width, h = image.height
        guard (1...Self.maxEdge).contains(w), (1...Self.maxEdge).contains(h),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let pixels = ctx.data else { throw LocalOCR.Failure.unavailable }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(bounds)
        ctx.draw(image, in: bounds)
        let input = Pipe(), output = Pipe()
        process.executableURL = try Self.executable()
        process.arguments = ["--local-fast-ocr"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        defer { try? writer.close(); try? reader.close() }
        // A helper ending early must not send SIGPIPE to the parent.
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw LocalOCR.Failure.unavailable }
        try cancelled.withLock { flag in
            guard !flag else { throw CancellationError() }
            try process.run()
        }
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        try writer.write(contentsOf: Data([UInt8(w >> 8), UInt8(w & 255), UInt8(h >> 8), UInt8(h & 255)]))
        try writer.write(contentsOf: Data(bytes: pixels, count: w * h))
        try writer.close()
        var bytes = Data()
        while let block = try reader.read(upToCount: Self.maxText + 1 - bytes.count), !block.isEmpty {
            bytes.append(block)
            guard bytes.count <= Self.maxText else { throw LocalOCR.Failure.unavailable }
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0,
              let text = String(data: bytes, encoding: .utf8) else { throw LocalOCR.Failure.unavailable }
        return text
    }

    static func run() async throws {
        let input = FileHandle.standardInput
        func read(_ count: Int) throws -> Data {
            var bytes = Data()
            while bytes.count < count {
                guard let block = try input.read(upToCount: count - bytes.count), !block.isEmpty
                else { throw LocalOCR.Failure.unavailable }
                bytes.append(block)
            }
            return bytes
        }
        let header = try read(4)
        let w = Int(header[0]) * 256 + Int(header[1]), h = Int(header[2]) * 256 + Int(header[3])
        guard (1...maxEdge).contains(w), (1...maxEdge).contains(h) else { throw LocalOCR.Failure.unavailable }
        let pixels = try read(w * h)
        guard try input.read(upToCount: 1) == nil,
              let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw LocalOCR.Failure.unavailable }
        let text = try await LocalOCR.fast(image)
        let bytes = Data(text.prefix(8192).utf8)
        guard bytes.count <= maxText else { throw LocalOCR.Failure.unavailable }
        try FileHandle.standardOutput.write(contentsOf: bytes)
    }
}

extension LocalOCR {
    static func runFastHelper() async -> Never {
        DispatchQueue.global().asyncAfter(deadline: .now() + 16) { _exit(1) }
        do { try await FastOCRProcess.run(); _exit(0) }
        catch { _exit(1) }
    }
}
