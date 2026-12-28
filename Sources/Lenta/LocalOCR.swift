import CoreML
import Foundation
import ImageIO
import Vision
import os

enum LocalOCR {
    static func recognize(_ images: [Data]) async throws -> String {
        let work = Task.detached(priority: .utility) { () throws -> String in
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
                let text = try await recognize(thumbnail)
                parts.append(text)
                if parts.reduce(0, { $0 + $1.count }) >= 8192 { break }
            }
            try Task.checkCancellation()
            // A successful blank contributes one part. Retry only if every supplied image failed to decode.
            if !images.isEmpty && parts.isEmpty { throw CocoaError(.fileReadCorruptFile) }
            return String(parts.joined(separator: "\n").prefix(8192))
        }
        return try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
    }

    enum Failure: Error { case busy, timeout, unavailable }

    // Vision may stay inside perform() even after cancellation. Never queue more work
    // behind it, and release the slot only when the synchronous call actually returns.
    final class Worker: Sendable {
        private let occupied = OSAllocatedUnfairLock(initialState: false)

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

    private static func recognize(_ image: CGImage) async throws -> String {
        try await preferAccurate({
            try await perform(image, cpu: false, worker: accurateWorker)
        }, fallback: {
            try await fast(image)
        })
    }

    static func fast(_ image: CGImage) async throws -> String {
        try await perform(image, cpu: true, worker: cpuWorker)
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
