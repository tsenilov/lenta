import LentaCore
import AppKit
import ApplicationServices
import Combine

@MainActor final class PastePermission: ObservableObject {
    nonisolated static var usesScopedAccess: Bool {
        if #available(macOS 27.3, *) { return true }
        return false
    }

    struct Snapshot: Codable, Sendable {
        let accessibility: Bool
        let eventPosting: Bool
        // Earlier releases can return a stale event preflight for a trusted AX client.
        var legacyAllowed: Bool { accessibility || eventPosting }
        static func read() -> Snapshot {
            Snapshot(accessibility: PastePermission.checkAllApplications(), eventPosting: CGPreflightPostEventAccess())
        }
    }

    nonisolated static func checkAllApplications() -> Bool {
        guard #available(macOS 27.3, *) else { return AXIsProcessTrusted() }
        let options = [kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    struct Target: Equatable {
        let bundleID: String
        let name: String

        init?(bundleID: String, name: String?) {
            guard PastePermission.validBundleID(bundleID) else { return nil }
            self.bundleID = bundleID
            self.name = name ?? bundleID
        }

        init?(_ application: NSRunningApplication) {
            guard !application.isTerminated, application.activationPolicy == .regular,
                  application.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  let id = application.bundleIdentifier else { return nil }
            self.init(bundleID: id, name: application.localizedName)
        }
    }
    @Published private(set) var target: Target?
    @Published private(set) var allowed = false
    @Published private(set) var snapshot = Snapshot(accessibility: false, eventPosting: false)
    @Published private(set) var freshSnapshot: Snapshot?
    @Published private(set) var checking = false
    @Published private(set) var recoveryStatus: String?
    // A denied destination still needs a way to request access, even if
    // the global checks succeeded. Otherwise avoid listing running apps.
    var targetDenied: Bool { scoped && target != nil && !allowed }

    var needsApplicationChoice: Bool {
        scoped && (!PasteEventPoster.canPostShortcut(snapshot) || targetDenied)
    }

    // A grant for this target is sufficient for its paste menu only.
    // Keep global mouse and shortcut permissions independent.
    var selectedAppGranted: Bool { needsApplicationChoice && target != nil && allowed }
    var settingsReady: Bool { scoped ? (!needsApplicationChoice || selectedAppGranted) : allowed }

    var restartNeeded: Bool { !scoped && !allowed && freshSnapshot?.legacyAllowed == true }
    private let scoped: Bool
    private let authorize: (String, Bool) -> Bool
    private var lastFreshCheck = Date.distantPast
    private var recoveryGeneration = UUID()
    private var resetting = false
    private let allApplications: () -> Bool
    private let accessibility: () -> Bool
    private let preflight: () -> Bool
    private let request: () -> Bool
    private let showSettings: @MainActor () -> Void
    private let freshProbe: (() async -> Snapshot?)?
    private let resetPermission: () async -> Int32
    init(scoped: Bool = PastePermission.usesScopedAccess,
         authorize: @escaping (String, Bool) -> Bool = { PastePermission.isAuthorized(for: $0, prompt: $1) },
         allApplications: @escaping () -> Bool = PastePermission.checkAllApplications,
         accessibility: @escaping () -> Bool = { AXIsProcessTrusted() },
         preflight: @escaping () -> Bool = { CGPreflightPostEventAccess() },
         request: @escaping () -> Bool = {
             let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
             return AXIsProcessTrustedWithOptions(options)
         }, showSettings: @escaping @MainActor () -> Void = { PastePermission.openAppPermissions() },
         freshProbe: (() async -> Snapshot?)? = nil,
         resetPermission: @escaping () async -> Int32 = PastePermission.resetSystemPermission) {
        self.scoped = scoped
        self.authorize = authorize
        self.allApplications = allApplications
        self.accessibility = accessibility; self.preflight = preflight; self.request = request; self.showSettings = showSettings
        self.freshProbe = freshProbe; self.resetPermission = resetPermission
        refresh()
    }
    nonisolated static func validBundleID(_ id: String) -> Bool {
        guard !id.isEmpty, id != Bundle.main.bundleIdentifier,
              !id.contains(where: { $0.isWhitespace || $0 == "/" }) else { return false }
        if #available(macOS 27.3, *), id == kAXTrustedCheckTargetAllApplications as String { return false }
        return true
    }

    nonisolated static func isAuthorized(for bundleID: String, prompt: Bool = false) -> Bool {
        guard validBundleID(bundleID) else { return false }
        guard #available(macOS 27.3, *) else { return AXIsProcessTrusted() }
        let options: [String: Any] = [
            kAXTrustedCheckOptionTargetBundleIdentifier as String: bundleID,
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt
        ]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    static func openAppPermissions() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    static func requestAppAccess(for application: NSRunningApplication) {
        guard usesScopedAccess, let target = Target(application), !isAuthorized(for: target.bundleID) else { return }
        _ = isAuthorized(for: target.bundleID, prompt: true)
        if !isAuthorized(for: target.bundleID) { openAppPermissions() }
    }

    func setTarget(_ application: NSRunningApplication?) {
        select(application.flatMap(Target.init))
    }

    func select(_ destination: Target?) {
        guard scoped else { return }
        if target != destination { target = destination }
        refresh()
    }

    // The settings selection is advisory. Delivery always checks its own destination.
    func canPaste(to destination: Target?) -> Bool {
        guard scoped else { return refresh() }
        guard let destination else { return false }
        return authorize(destination.bundleID, false)
    }

    @discardableResult func refresh() -> Bool {
        let ax = scoped ? allApplications() : accessibility()
        let current = Snapshot(accessibility: ax, eventPosting: preflight())
        if current.accessibility != snapshot.accessibility || current.eventPosting != snapshot.eventPosting { snapshot = current }
        let granted = scoped ? (target.map { authorize($0.bundleID, false) } ?? false) : current.legacyAllowed
        if allowed != granted { allowed = granted }
        return granted
    }
    func checkAgain(force: Bool = false) async {
        guard !checking, !resetting else { return }
        if refresh() || scoped { freshSnapshot = nil; return }
        guard force || Date().timeIntervalSince(lastFreshCheck) >= 5 else { return }
        lastFreshCheck = Date()
        let generation = recoveryGeneration
        checking = true; defer { checking = false }
        let result: Snapshot?
        if let freshProbe {
            result = await freshProbe()
        } else {
            guard Bundle.main.bundleIdentifier == "org.lenta.clipboard", let executable = Bundle.main.executableURL else { return }
            result = await Self.runFreshProbe(executable: executable)
        }
        guard recoveryGeneration == generation else { return }
        freshSnapshot = result; refresh()
    }
    private nonisolated static func runFreshProbe(executable: URL) async -> Snapshot? {
        return await Task.detached { () -> Snapshot? in
            let process = Process(), pipe = Pipe()
            process.executableURL = executable; process.arguments = ["--permission-probe"]
            process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                DispatchQueue.global().asyncAfter(deadline: .now() + 4) { if process.isRunning { process.terminate() } }
                let data = pipe.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
                guard process.terminationStatus == 0, data.count < 4096 else { return nil }
                return try JSONDecoder().decode(Snapshot.self, from: data)
            } catch { return nil }
        }.value
    }
    func restartApplication() {
        let config = NSWorkspace.OpenConfiguration(); config.createsNewApplicationInstance = true
        config.arguments = ["--wait-for-process", String(ProcessInfo.processInfo.processIdentifier)]
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
            Task { @MainActor in
                if let error { self.recoveryStatus = L10n.tr("Не удалось перезапустить Lenta: {0}", arguments: [Diagnostic.errorCodes(error)]) }
                else { RunLoop.main.perform { NSApp.terminate(nil) } }
            }
        }
    }
    var diagnosticText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        let location = Bundle.main.bundleURL.path == "/Applications/Lenta.app" ? "/Applications/Lenta.app" : "other"
        return "Lenta \(Diagnostic.version(version))\nPath: \(location)\nPID: \(ProcessInfo.processInfo.processIdentifier)\nAccessibility: \(snapshot.accessibility)\nEventPosting: \(snapshot.eventPosting)\nFreshAccessibility: \(freshSnapshot.map { String($0.accessibility) } ?? "not checked")\nFreshEventPosting: \(freshSnapshot.map { String($0.eventPosting) } ?? "not checked")"
    }
    func copyDiagnostics(to pasteboard: NSPasteboard = .general) {
        recoveryStatus = ErrorBanner.copy(diagnosticText, to: pasteboard)
            ? L10n.tr("Диагностика скопирована. Она не содержит историю или ключи.")
            : L10n.tr("Не удалось записать содержимое в буфер обмена.")
    }
    func resetAccess() async {
        guard !scoped, !resetting else { return }
        resetting = true; defer { resetting = false }
        recoveryGeneration = UUID()
        freshSnapshot = nil
        let status = await resetPermission()
        recoveryStatus = status == 0 ? L10n.tr("Запись Lenta сброшена. Включите доступ в настройках macOS и перезапустите Lenta.") : L10n.tr("macOS не разрешила сброс. Удалите старую запись Lenta в системных настройках.")
        requestAccess()
    }
    private nonisolated static func resetSystemPermission() async -> Int32 {
        return await Task.detached { () -> Int32 in
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", "Accessibility", "org.lenta.clipboard"]
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            do { try process.run(); process.waitUntilExit(); return process.terminationStatus } catch { return -1 }
        }.value
    }
    func openSettings() { refresh(); showSettings() }
    func requestAccess() {
        guard !refresh() else { return }
        if scoped {
            guard let target else { return }
            _ = authorize(target.bundleID, true)
        } else {
            _ = request()
        }
        // Prompt results are not permission grants. Re-read both OS signals.
        if !refresh() { showSettings() }
    }
}
