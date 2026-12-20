import AppKit
import Sparkle

/// Explicit CI-only command-line exercise. Normal application launches never
/// instantiate this controller and keep update installation user-confirmed.
@MainActor final class UpdateExercise {
    private let service: AppUpdateService
    private let expected: String
    private let output: URL
    private let downloadOnly: Bool
    private var stages: [String] = []
    private let diagnostic: (String) -> Void
    init(service: AppUpdateService, expected: String, output: URL, downloadOnly: Bool = false,
         diagnostic: @escaping (String) -> Void = { fputs($0 + "\n", stderr) }) {
        self.diagnostic = diagnostic
        self.service = service; self.expected = expected; self.output = output; self.downloadOnly = downloadOnly
    }
    static func errorCodes(_ error: Error) -> String {
        var current: NSError? = error as NSError
        var codes: [String] = []
        while let cause = current, codes.count < 4 {
            let category: String
            switch cause.domain {
            case SUSparkleErrorDomain: category = "sparkle"
            case NSURLErrorDomain: category = "url"
            case NSCocoaErrorDomain: category = "cocoa"
            case NSPOSIXErrorDomain: category = "posix"
            default: category = "other"
            }
            codes.append("\(category)/\(cause.code)")
            current = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return codes.joined(separator: ",")
    }
    private var archive: ExerciseArchive?
    private var resumed = false
    private var retried = false
    private var measured: UInt64?
    private var measurementSource = "progress"

    func offered(_ stage: SPUUserUpdateStage) {
        resumed = stage == .installing || stage == .downloaded
        diagnostic("LENTA_UPDATE_PROBE offer=" + (resumed ? "resumed" : "fresh"))
    }

    func willDownload(_ item: SUAppcastItem) {
        archive = ExerciseArchive.snapshot(for: item)
        measured = nil
        diagnostic("LENTA_UPDATE_PROBE request=started snapshot=" + (archive == nil ? "unavailable" : "ready"))
    }

    func didDownload(_ item: SUAppcastItem) {
        defer { archive = nil }
        guard let archive, archive.size == item.contentLength, item.displayVersionString == expected else {
            diagnostic("LENTA_UPDATE_PROBE request=finished measurement=unavailable")
            return
        }
        measured = try? archive.measuredBytes()
        diagnostic("LENTA_UPDATE_PROBE request=finished measured=\(measured ?? 0)")
    }

    func start() {
        if downloadOnly { service.downloadExercise = self }
        service.exerciseFailure = { [weak self] error in
            self?.diagnostic("LENTA_UPDATE_PROBE errors=" + Self.errorCodes(error))
        }
        Task { @MainActor in
            await service.check()
            for _ in 0..<900 {
                let stage = service.stage
                if stages.last != stage {
                    stages.append(stage)
                    record(result: "in-progress")
                }
                if stage == "available" {
                    guard service.offeredVersion == expected else { record(result: "wrong-version"); Darwin.exit(1) }
                    service.beginUpdate()
                }
                if stage == "ready" {
                    guard service.offeredVersion == expected else {
                        _ = await service.settleUpdateForQuit()
                        record(result: "wrong-version")
                        Darwin.exit(1)
                    }
                    if downloadOnly {
                        let verified = await finishDownloadOnly()
                        if !verified, takeFreshCheck() {
                            await service.check()
                            continue
                        }
                        Darwin.exit(verified ? 0 : 1)
                    }
                    service.beginUpdate()
                }
                if stage == "error" || stage == "current" { record(result: "failed"); Darwin.exit(1) }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            _ = await service.settleUpdateForQuit()
            record(result: "timed-out"); Darwin.exit(1)
        }
    }
    /// Sparkle processes the ready-stage cancellation on the main queue. Exiting
    /// from the same turn can install the prepared update when the host quits.
    private var settledEmpty = false

    func takeFreshCheck() -> Bool {
        guard downloadOnly, resumed, !retried, settledEmpty, !Task.isCancelled,
              service.stage == "idle", service.channelEnabled, !service.checking, !service.sessionInProgress else { return false }
        retried = true
        resumed = false
        settledEmpty = false
        archive = nil
        measured = nil
        diagnostic("LENTA_UPDATE_PROBE action=check-after-resume")
        return true
    }

    func finishDownloadOnly() async -> Bool {
        settledEmpty = false
        guard downloadOnly, service.stage == "ready", service.cancelUpdate != nil else {
            record(result: "cancellation-unavailable")
            return false
        }
        // Never replace partial progress, or count an already prepared update.
        if !resumed, service.downloadedBytes == 0, service.expectedBytes == 0,
           let measured, measured > 0 {
            service.downloadedBytes = measured
            service.expectedBytes = measured
            measurementSource = "fresh-file"
        }
        let received = service.downloadedBytes
        let length = service.expectedBytes
        guard await service.settleUpdateForQuit(), !service.sessionInProgress,
              service.stage == "idle", !Task.isCancelled else {
            record(result: "cancellation-unconfirmed")
            return false
        }
        settledEmpty = received == 0 && length == 0
        guard !resumed, received > 0, length == 0 || received == length else {
            record(result: received == 0 ? "empty-download" : "incomplete-download")
            return false
        }
        // The workflow checks the last download stage, before cancellation.
        return record(result: "verified-download", stage: "ready")
    }

    // A nonzero process exit stops the release job before it can read the JSON
    // file. Keep localized errors, paths, URLs and version strings out of CI logs.
    private func reportFailure(_ result: String, phase: String) {
        let known: Set<String> = ["idle", "checking", "available", "downloading", "extracting",
                                  "ready", "installing", "current", "error"]
        func label(_ value: String) -> String { known.contains(value) ? value : "unknown" }
        let previous = stages.last(where: { $0 != phase }).map(label) ?? "none"
        diagnostic("LENTA_UPDATE_PROBE result=\(result) phase=\(label(phase)) previous=\(previous) " +
                   "received=\(service.downloadedBytes) expected=\(service.expectedBytes)")
    }

    @discardableResult private func record(result: String, stage: String? = nil) -> Bool {
        if result != "in-progress" && result != "verified-download" {
            reportFailure(result, phase: stage ?? service.stage)
        }
        let report: [String: Any] = ["result": result, "expectedVersion": expected,
            "fromVersion": service.currentVersion, "stages": stages, "stage": stage ?? service.stage,
            "status": service.status, "downloadedBytes": service.downloadedBytes,
            "expectedBytes": service.expectedBytes, "measurement": measurementSource]
        do {
            let bytes = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try bytes.write(to: output, options: .atomic)
            return true
        } catch {
            reportFailure("receipt-write-failed", phase: stage ?? service.stage)
            return false
        }
    }
}
