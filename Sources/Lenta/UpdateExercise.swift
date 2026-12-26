import AppKit
import Darwin
import Sparkle

/// A disposable copy can verify a download. Installation remains a separate,
/// user-confirmed action in the real application.
@MainActor final class UpdateExercise {
    private let service: AppUpdateService
    private let expected: String
    private let output: URL
    private var stages: [String] = []
    private let diagnostic: (String) -> Void
    init(service: AppUpdateService, expected: String, output: URL,
         diagnostic: @escaping (String) -> Void = { fputs($0 + "\n", stderr) }) {
        self.diagnostic = diagnostic
        self.service = service; self.expected = expected; self.output = output
    }

    static func hasPrivateProfile(bundle: URL = Bundle.main.bundleURL, output: URL? = nil,
                                  profile: String? = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
                                  support: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first) -> Bool {
        guard let profile, profile.hasPrefix("/"), let support,
              let account = getpwuid(geteuid()), let homePath = account.pointee.pw_dir else { return false }
        func resolved(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }
        func inside(_ child: URL, _ parent: URL) -> Bool {
            let path = child.pathComponents, prefix = parent.pathComponents
            return path.count > prefix.count && path.starts(with: prefix)
        }
        func isOwnedDirectory(_ url: URL, forbiddenPermissions: mode_t) -> Bool {
            var info = stat()
            return lstat(url.path, &info) == 0 && info.st_uid == geteuid() &&
                (info.st_mode & S_IFMT) == S_IFDIR && (info.st_mode & forbiddenPermissions) == 0
        }
        let accountHome = resolved(URL(fileURLWithPath: String(cString: homePath), isDirectory: true))
        let home = resolved(URL(fileURLWithPath: profile, isDirectory: true))
        let root = home.deletingLastPathComponent()
        guard home.path != accountHome.path, root.path != accountHome.path,
              isOwnedDirectory(root, forbiddenPermissions: 0o077), isOwnedDirectory(home, forbiddenPermissions: 0o022),
              inside(resolved(support), home), inside(resolved(bundle), root) else { return false }
        guard let output else { return true }
        let destination = resolved(output.deletingLastPathComponent())
        return isOwnedDirectory(destination, forbiddenPermissions: 0o022) && (destination.path == root.path || inside(destination, root))
    }

    static func errorCodes(_ error: Error) -> String { Diagnostic.errorCodes(error) }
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
        service.downloadExercise = self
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
                    let verified = await finishDownloadOnly()
                    if !verified, takeFreshCheck() {
                        await service.check()
                        continue
                    }
                    Darwin.exit(verified ? 0 : 1)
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
        guard resumed, !retried, settledEmpty, !Task.isCancelled,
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
        guard service.stage == "ready", service.cancelUpdate != nil else {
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
    private func label(_ value: String) -> String {
        let known: Set<String> = ["idle", "checking", "available", "downloading", "extracting",
                                  "ready", "installing", "current", "error"]
        return known.contains(value) ? value : "unknown"
    }

    private func reportFailure(_ result: String, phase: String) {
        let previous = stages.last(where: { $0 != phase }).map(label) ?? "none"
        diagnostic("LENTA_UPDATE_PROBE result=\(result) phase=\(label(phase)) previous=\(previous) " +
                   "received=\(service.downloadedBytes) expected=\(service.expectedBytes)")
    }

    @discardableResult private func record(result: String, stage: String? = nil) -> Bool {
        if result != "in-progress" && result != "verified-download" {
            reportFailure(result, phase: stage ?? service.stage)
        }
        let phase = label(stage ?? service.stage)
        // The UI status is free-form, even when a check has not failed.
        let report: [String: Any] = ["result": result, "expectedVersion": Diagnostic.version(expected),
            "fromVersion": Diagnostic.version(service.currentVersion), "stages": stages.map(label), "stage": phase,
            "status": (phase == "error" ? service.failureCodes : nil) ?? phase, "downloadedBytes": service.downloadedBytes,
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
