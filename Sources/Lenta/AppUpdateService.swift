import AppKit
import Combine
import CryptoKit
import Sparkle
import LentaCore

@MainActor final class AppUpdateService: NSObject, ObservableObject, SPUUpdaterDelegate, SPUUserDriver {
    @Published var automaticallyChecks = UserDefaults.standard.object(forKey: "updates.automatic") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automaticallyChecks, forKey: "updates.automatic") }
    }
    @Published private(set) var status = L10n.tr("Обновления из GitHub Releases")
    @Published private(set) var checking = false
    @Published private(set) var lastChecked: Date?
    @Published private(set) var lastCheckAttempt: Date?
    private var controller: SPUUpdater?
    var sessionInProgress: Bool { controller?.sessionInProgress == true }
    private var feedServer: UpdateFeedServer?
    private var probeContinuation: CheckedContinuation<Void, Error>?
    private var probeTimeout: Task<Void, Never>?
    private var feedURL: URL?
    private var expectedArchive: URL?
    private(set) var signedArchiveLength: UInt64?
    private var expectedBuild: Int?
    private var expectedVersion: String?
    private let installedBuild: Int?
    private let feedPublicKey: Data?
    private var timer: Timer?
    private let transport: BoundedHTTP
    let channelEnabled: Bool
    let currentVersion: String
    var willShowUpdate: (() -> Void)?
    @Published var offeredVersion: String?
    @Published var releaseNotes = ""
    var offeredNotes: String?
    @Published var progress: Double?
    var exerciseFailure: ((Error) -> Void)?
    private(set) var failureCodes: String?

    func reportUpdateFailure(_ error: Error, preflight: Bool = false) {
        let codes = Diagnostic.errorCodes(error)
        failureCodes = codes
        exerciseFailure?(error)
        // Our preflight messages include actionable GitHub status and retry advice.
        // Sparkle and system callbacks can supply arbitrary text.
        if preflight && (error is UpdateReleaseError || error is LentaError) {
            status = error.localizedDescription
        } else {
            status = L10n.tr("Не удалось обновить Lenta. {0}", arguments: [codes])
        }
        stage = "error"
    }

    weak var downloadExercise: UpdateExercise?
    @Published var stage = "idle"
    @Published var downloadedBytes: UInt64 = 0
    @Published var expectedBytes: UInt64 = 0
    var updateReply: ((SPUUserUpdateChoice) -> Void)?
    var cancelUpdate: (() -> Void)?
    // Only the explicit update action may join download and restart. This is
    // deliberately session-local: probes, background checks and resumed offers
    // must stop at the ready prompt.
    private enum RelaunchPlan: Equatable {
        case none, approved(String), cancelWhenPossible
    }
    @Published private var relaunchPlan = RelaunchPlan.none
    var restartBlockReason: (() -> String?)?
    var syncInProgress: () -> Bool = { false }
    @Published private(set) var waitingForSync = false
    private var syncWait: Task<Void, Never>?
    private var cancellationPending = false
    var canCancelUpdate: Bool {
        if relaunchPlan == .cancelWhenPossible { return false }
        return cancelUpdate != nil || relaunchPlan != .none
    }
    var installTitle: String { L10n.tr("Обновить") }
    var installHint: String {
        stage == "ready" ? L10n.tr("Установить и перезапустить") : L10n.tr("Обновить и перезапустить")
    }
    var hasInstallOffer: Bool {
        relaunchPlan != .cancelWhenPossible && !waitingForSync && (stage == "available" || stage == "ready") && updateReply != nil && offeredVersion != nil
    }

    /// The action's version is captured by the displayed control. Never accept
    /// a different offer if a refresh replaced it before the click arrived.
    func installAndRestart(version: String) {
        guard downloadExercise == nil, hasInstallOffer, !cancellationPending, !version.isEmpty, version == offeredVersion else { return }
        if let reason = restartBlockReason?() { status = reason; return }
        if stage == "available" {
            relaunchPlan = .approved(version)
            // Cover the gap before the driver supplies its first cancellation.
            stage = "downloading"
            status = L10n.tr("Загружаем обновление…")
        } else if syncInProgress() {
            waitForSync(version: version)
            return
        } else {
            stage = "installing"
            status = L10n.tr("Установка и перезапуск…")
        }
        beginUpdate()
    }

    // A routine sync can overlap the last few seconds of a download.
    // Keep consent only for this offer, and never restart long after the click.
    private func waitForSync(version: String) {
        relaunchPlan = .approved(version)
        waitingForSync = true
        status = L10n.tr("Дождитесь завершения обмена с Google Drive.")
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(45)
        syncWait = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { return }
                if self.resumeAfterSync(version: version, expired: clock.now >= deadline) { return }
            }
        }
    }

    @discardableResult func resumeAfterSync(version: String, expired: Bool) -> Bool {
        guard waitingForSync, relaunchPlan == .approved(version) else { return true }
        if stage == "ready", offeredVersion != version {
            cancelCurrentUpdate()
            return true
        }
        guard stage == "ready", !expired else {
            resetRelaunchPlan()
            if stage == "ready" { status = L10n.tr("Готово к установке. Lenta будет перезапущена.") }
            return true
        }
        if let reason = restartBlockReason?() {
            resetRelaunchPlan()
            status = reason
            return true
        }
        guard !syncInProgress() else { return false }
        handlePreparedUpdate()
        return true
    }

    func resetRelaunchPlan() {
        syncWait?.cancel()
        syncWait = nil
        if waitingForSync { waitingForSync = false }
        relaunchPlan = .none
    }

    func revokeRelaunchForQuit() {
        if case .approved = relaunchPlan {
            resetRelaunchPlan()
            relaunchPlan = .cancelWhenPossible
        }
    }

    func handleDownloadStart() {
        if relaunchPlan == .cancelWhenPossible { cancelCurrentUpdate() }
    }

    func handlePreparedUpdate() {
        let plan = relaunchPlan
        resetRelaunchPlan()
        switch plan {
        case .none: break
        case .cancelWhenPossible: cancelCurrentUpdate()
        case .approved(let version):
            guard version == offeredVersion else { cancelCurrentUpdate(); return }
            // Recheck local storage now. A restore or folder move may have
            // started while the download was running.
            installAndRestart(version: version)
        }
    }

    var needsUpdateCleanupOnQuit: Bool {
        cancellationPending || stage == "extracting" || stage == "downloading" ||
            (stage == "ready" && cancelUpdate != nil)
    }

    /// Once the user confirms installation, beginUpdate consumes the ready reply.
    /// An ordinary quit must cancel an unconfirmed download before Sparkle sees exit.
    func settleUpdateForQuit() async -> Bool {
        revokeRelaunchForQuit()
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while needsUpdateCleanupOnQuit {
            guard !Task.isCancelled, clock.now < deadline else { return false }
            if (stage == "ready" || stage == "downloading"), cancelUpdate != nil {
                cancelCurrentUpdate()
            }
            // Sparkle enqueues the reply on the main queue. Allow it to run
            // even if the driver has already cleared its local UI state.
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            if !sessionInProgress { cancellationPending = false }
            if needsUpdateCleanupOnQuit { try? await Task.sleep(for: .milliseconds(50)) }
        }
        return true
    }

    func beginUpdate() { let reply = updateReply; updateReply = nil; cancelUpdate = nil; reply?(.install) }
    func cancelCurrentUpdate() {
        if cancelUpdate == nil, stage == "extracting" || stage == "downloading" {
            // Sparkle cannot stop extraction. Discard the result at ready.
            relaunchPlan = .cancelWhenPossible
            status = L10n.tr("Обновление отменено")
            return
        }
        let cancel = cancelUpdate
        if stage == "downloading", relaunchPlan != .none {
            relaunchPlan = .cancelWhenPossible
        } else {
            resetRelaunchPlan()
        }
        if cancel != nil, stage == "ready" || stage == "downloading" {
            cancellationPending = true
        }
        updateReply = nil
        cancelUpdate = nil
        stage = "idle"
        offeredVersion = nil
        releaseNotes = ""
        progress = nil
        cancel?()
        status = L10n.tr("Обновление отменено")
    }
    func setDriverStatus(_ text: String) { status = text }
    init(session: URLSession = .shared, installedVersion: String? = nil, channelEnabled: Bool = true,
         installedBuild: Int? = nil, feedPublicKey: Data? = nil) {
        self.installedBuild = installedBuild ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap { Int($0) }
        self.feedPublicKey = feedPublicKey ?? (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String).flatMap { Data(base64Encoded: $0) }
        self.channelEnabled = channelEnabled
        let configuration = session.configuration
        // BoundedHTTP also disables shared credentials, cookies and caching.
        configuration.httpAdditionalHeaders = nil
        self.transport = BoundedHTTP(configuration: configuration)
        self.currentVersion = installedVersion ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        super.init()
        if !channelEnabled { status = L10n.tr("Выключено") }
    }

    func start() {
        guard channelEnabled, Bundle.main.bundleIdentifier == "org.lenta.clipboard" else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in if let self, self.automaticallyChecks { await self.check(userInitiated: false) } }
        }
        if automaticallyChecks { Task { await check(userInitiated: false) } }
    }
    // A settings visit can refresh stale information. Never issue a second
    // request during an existing session, or opt a manual-only user back in.
    func refreshIfNeeded(now: Date = Date()) async {
        guard channelEnabled, timer != nil, automaticallyChecks, !sessionInProgress, !hasInstallOffer,
              lastCheckAttempt.map({ now.timeIntervalSince($0) >= 300 }) ?? true else { return }
        await check(userInitiated: false)
    }

    func check(userInitiated: Bool = true, probe: Bool = false) async {
        guard channelEnabled, !checking, !needsUpdateCleanupOnQuit, stage != "installing" else { return }
        if let updater = controller, updater.sessionInProgress {
            if userInitiated { updater.checkForUpdates() }; return
        }
        // Only a new check supersedes the last offer. An active Sparkle session owns its replies.
        resetRelaunchPlan()
        checking = true
        failureCodes = nil
        lastCheckAttempt = Date()
        offeredVersion = nil
        offeredNotes = nil
        releaseNotes = ""
        progress = nil
        updateReply = nil
        cancelUpdate = nil
        expectedArchive = nil
        expectedVersion = nil
        expectedBuild = nil
        signedArchiveLength = nil
        status = L10n.tr("Проверяем новую версию…")
        defer { checking = false }
        do {
            let release = try await resolveRelease(probe: probe)
            guard let release else {
                lastChecked = Date()
                status = L10n.tr("Установлена актуальная версия {0}", arguments: [currentVersion])
                stage = "current"
                feedServer?.stop()
                return
            }
            expectedArchive = release.archive
            expectedVersion = release.version
            expectedBuild = release.build
            signedArchiveLength = release.length
            offeredNotes = release.notes
            feedServer?.stop()
            let server = UpdateFeedServer(xml: release.xml); feedServer = server
            feedURL = try await server.start()
            lastChecked = Date()
            let updater = try prepareController()
            if probe { updater.checkForUpdateInformation() } else if userInitiated { updater.checkForUpdates() } else { updater.checkForUpdatesInBackground() }
            status = L10n.tr("Проверяем подписанный выпуск…")
        } catch {
            reportUpdateFailure(error, preflight: true)
            feedServer?.stop()
            if probe { completeProbe(.failure(error)) }
        }
    }

    private static let assetHeaders = ["Accept": "application/octet-stream", "X-GitHub-Api-Version": "2022-11-28"]

    func resolveRelease(probe: Bool) async throws -> (xml: Data, archive: URL, notes: String, version: String, build: Int, length: UInt64)? {
        guard channelEnabled else { throw LentaError.message(status) }
        var request = URLRequest(url: LentaUpdateChannel.latest, timeoutInterval: 25)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let data = try await releaseDocument(request, feed: false)
        guard let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
            throw UpdateReleaseError.incomplete
        }
        let assets = try release.updateAssets()
        guard let latest = ReleaseVersion(assets.version) else { throw UpdateReleaseError.incomplete }
        if !probe, let current = ReleaseVersion(currentVersion), latest <= current { return nil }

        let archive = LentaUpdateChannel.assetURL(assets.archive.id)
        var feedRequest = URLRequest(url: LentaUpdateChannel.assetURL(assets.feed.id), timeoutInterval: 25)
        feedRequest.allHTTPHeaderFields = Self.assetHeaders
        let xml = try await releaseDocument(feedRequest, feed: true)
        guard xml.count == assets.feed.size, let feedPublicKey, let installedBuild,
              let current = ReleaseVersion(currentVersion) else { throw UpdateReleaseError.incomplete }
        let content = try Self.authenticatedFeed(xml, publicKey: feedPublicKey)
        let build = try Self.validateFeed(content, archive: archive, length: assets.archive.size, version: assets.version)
        guard installedBuild > 0,
              (latest > current && build > installedBuild) ||
              (probe && latest == current && build == installedBuild) else { throw UpdateReleaseError.incomplete }
        let notes = try Self.localizedNotes(in: content, language: L10n.language)
        // Sparkle independently verifies the signature on the exact bytes received from GitHub.
        return (xml, archive, notes, assets.version, build, UInt64(assets.archive.size))
    }

    private func releaseDocument(_ request: URLRequest, feed: Bool) async throws -> Data {
        let (data, response) = try await transport.data(for: request, maximumBytes: feed ? 999_999 : 1_999_999,
                                                        allowRedirects: feed,
                                                        redirectHosts: ["release-assets.githubusercontent.com", "objects.githubusercontent.com"],
                                                        oversizedSuccessError: UpdateReleaseError.incomplete)
        guard let http = response as? HTTPURLResponse else { throw LentaError.message(L10n.tr("GitHub не ответил.")) }
        if http.statusCode == 200 { return data }
        guard http.url?.host == request.url?.host else {
            throw LentaError.message(L10n.tr("GitHub не отдал список обновлений."))
        }
        if Self.isRateLimited(http, body: data) {
            throw LentaError.message(L10n.tr("GitHub временно ограничил запросы. Проверьте обновления позже."))
        }
        switch http.statusCode {
        case 404: throw UpdateReleaseError.incomplete
        default:
            if feed { throw LentaError.message(L10n.tr("GitHub не отдал список обновлений.")) }
            throw LentaError.message(L10n.tr("Проверка обновлений не удалась (GitHub {0}).", arguments: [String(describing: http.statusCode)]))
        }
    }

    private static func isRateLimited(_ http: HTTPURLResponse, body: Data) -> Bool {
        if http.statusCode == 429 { return true }
        guard http.statusCode == 403 else { return false }
        let remaining = http.value(forHTTPHeaderField: "X-RateLimit-Remaining")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let retryAfter = http.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines)
        if remaining == "0" || retryAfter?.isEmpty == false { return true }

        struct GitHubError: Decodable { let message: String }
        guard let error = try? JSONDecoder().decode(GitHubError.self, from: body) else { return false }
        return error.message.range(of: "secondary rate limit", options: .caseInsensitive) != nil
    }

    // Sparkle 2.11.1 common_cli/Signing.swift appends this canonical trailer to
    // the signed bytes. Never parse unverified XML or reserialize the feed.
    static func authenticatedFeed(_ data: Data, publicKey: Data) throws -> Data {
        let marker = Data("<!-- sparkle-signatures:\n".utf8)
        guard data.count < 1_000_000,
              let range = data.range(of: marker), range.lowerBound > data.startIndex,
              data.endIndex - range.upperBound < 160,
              let trailer = String(data: data[range.upperBound...], encoding: .utf8),
              trailer.hasPrefix("edSignature: "),
              let signature = Data(base64Encoded: String(trailer.dropFirst("edSignature: ".count).prefix(88))),
              signature.count == 64 else { throw UpdateReleaseError.incomplete }
        let content = data.prefix(upTo: range.lowerBound)
        guard trailer == "edSignature: \(signature.base64EncodedString())\nlength: \(content.count)\n-->\n",
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              key.isValidSignature(signature, for: content) else { throw UpdateReleaseError.incomplete }
        return content
    }

    @discardableResult
    static func validateFeed(_ data: Data, archive: URL, length: Int64, version: String) throws -> Int {
        let sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle"
        guard LentaUpdateChannel.isAssetURL(archive) else { throw UpdateReleaseError.unsafeAddress }
        guard data.count < 1_000_000, length > 0, length < 1_000_000_000, ReleaseVersion(version) != nil,
              let document = try? XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever),
              document.dtd == nil,
              let channels = try? document.nodes(forXPath: "/rss/channel"), channels.count == 1,
              let channel = channels.first as? XMLElement,
              channel.elements(forLocalName: "bundleIdentifier", uri: sparkle).count == 1,
              channel.elements(forLocalName: "bundleIdentifier", uri: sparkle).first?.stringValue == "org.lenta.clipboard",
              (try? document.nodes(forXPath: "//enclosure").count) == 1,
              let items = try? document.nodes(forXPath: "/rss/channel/item"), items.count == 1,
              let item = items.first as? XMLElement,
              let builds = item.elements(forLocalName: "version", uri: sparkle).first?.stringValue,
              let build = Int(builds), build > 0, String(build) == builds,
              item.elements(forLocalName: "version", uri: sparkle).count == 1,
              item.elements(forLocalName: "shortVersionString", uri: sparkle).count == 1,
              item.elements(forLocalName: "shortVersionString", uri: sparkle).compactMap(\.stringValue) == [version],
              let node = item.elements(forName: "enclosure").first, item.elements(forName: "enclosure").count == 1,
              node.attribute(forName: "url")?.stringValue == archive.absoluteString,
              node.attribute(forName: "length")?.stringValue == String(length),
              let signature = node.attributes?.first(where: { $0.localName == "edSignature" && $0.uri == sparkle })?.stringValue,
              Data(base64Encoded: signature)?.count == 64 else {
            throw LentaError.message(L10n.tr("GitHub вернул неверный список обновлений. Ожидался XML со ссылкой на подписанный архив Lenta."))
        }
        return build
    }
    static func localizedNotes(in data: Data, language: L10n.Language) throws -> String {
        let document = try XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever)
        guard let item = try document.nodes(forXPath: "/rss/channel/item").first as? XMLElement else {
            throw UpdateReleaseError.incomplete
        }
        let notes = item.elements(forName: "description")
        let wanted = language == .ru ? "ru" : "en"
        func code(_ node: XMLElement) -> String? {
            guard let value = node.attribute(forName: "xml:lang")?.stringValue else { return nil }
            return value.lowercased().split(separator: "-").first.map(String.init)
        }
        let selected = notes.first { code($0) == wanted }
            ?? notes.first { code($0) == nil }
        return ReleaseNotes.localized(selected?.stringValue ?? "", language: language)
    }

    func verifyLiveFeed() async throws {
        guard channelEnabled else { throw LentaError.message(status) }
        guard probeContinuation == nil else { throw LentaError.message("A Sparkle feed probe is already in progress") }
        try await withCheckedThrowingContinuation { continuation in
            probeContinuation = continuation
            probeTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                if !Task.isCancelled { self?.completeProbe(.failure(LentaError.message("Sparkle feed probe timed out"))) }
            }
            Task { await check(userInitiated: false, probe: true) }
        }
    }
    private func completeProbe(_ result: Result<Void, Error>) {
        probeTimeout?.cancel(); probeTimeout = nil
        probeContinuation?.resume(with: result); probeContinuation = nil
    }
    private func prepareController() throws -> SPUUpdater {
        if let controller { return controller }
        let next = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        next.automaticallyChecksForUpdates = false
        next.automaticallyDownloadsUpdates = false
        next.sendsSystemProfile = false
        try next.start()
        controller = next
        return next
    }
    /// Validates the embedded framework, public signing key and app metadata without networking.
    func verifyPackagedConfiguration() throws {
        feedURL = LentaUpdateChannel.assetURL(1)
        _ = try prepareController()
    }
    func feedURLString(for updater: SPUUpdater) -> String? { feedURL?.absoluteString }
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard let url = updateItem.fileURL, LentaUpdateChannel.isAssetURL(url), url == expectedArchive,
              updateItem.contentLength == signedArchiveLength,
              updateItem.displayVersionString == expectedVersion, let expectedBuild,
              updateItem.versionString == String(expectedBuild) else { throw UpdateReleaseError.unsafeAddress }
    }
    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate updateItem: SUAppcastItem) -> Bool { false }
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) { offeredVersion = item.displayVersionString; status = L10n.tr("Доступна версия {0}", arguments: [String(describing: item.displayVersionString)]); completeProbe(.success(())) }
    func updaterDidNotFindUpdate(_ updater: SPUUpdater) { status = L10n.tr("Установлена актуальная версия {0}", arguments: [String(describing: currentVersion)]); stage = "current"; offeredVersion = nil; completeProbe(.success(())) }
    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        // Sparkle downloads the verified asset directly from the public GitHub API.
        if let url = request.url, url == expectedArchive, LentaUpdateChannel.isAssetURL(url) {
            downloadExercise?.willDownload(item)
            for (name, value) in Self.assetHeaders { request.setValue(value, forHTTPHeaderField: name) }
        }
        status = L10n.tr("Загрузка обновления · прогресс в окне обновления")
    }
    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        if let url = item.fileURL, url == expectedArchive { downloadExercise?.didDownload(item) }
        status = L10n.tr("Проверка подписи скачанного обновления…")
    }
    func updater(_ updater: SPUUpdater, willExtractUpdate item: SUAppcastItem) { status = L10n.tr("Подготовка обновления…") }
    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) { status = L10n.tr("Установка и перезапуск…") }
    func userDidCancelDownload(_ updater: SPUUpdater) { resetRelaunchPlan(); status = L10n.tr("Загрузка отменена. Текущая версия сохранена.") }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        resetRelaunchPlan()
        // Sparkle also reports a completed no-update check through its abort callback.
        let failure = error as NSError
        if stage == "current", failure.domain == SUSparkleErrorDomain,
           failure.code == Int(SUError.noUpdateError.rawValue) { return }
        reportUpdateFailure(error)
    }
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        resetRelaunchPlan()
        cancellationPending = false
        feedServer?.stop()
        if let error { completeProbe(.failure(error)) } else { completeProbe(.success(())) }
    }

}
