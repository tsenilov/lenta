import LentaCore
import AppKit
import ApplicationServices
import Combine

/// Accessibility grants posting, too. Some macOS versions report inconsistent
/// AX and CG preflight values, so one negative preflight must not veto an AX grant.
@MainActor final class PastePermission: ObservableObject {
    struct Snapshot: Codable, Sendable {
        let accessibility: Bool
        let eventPosting: Bool
        var allowed: Bool { accessibility || eventPosting }
        static func read() -> Snapshot { Snapshot(accessibility: AXIsProcessTrusted(), eventPosting: CGPreflightPostEventAccess()) }
    }
    @Published private(set) var allowed = false
    @Published private(set) var snapshot = Snapshot(accessibility: false, eventPosting: false)
    @Published private(set) var freshSnapshot: Snapshot?
    @Published private(set) var checking = false
    @Published private(set) var recoveryStatus: String?
    var restartNeeded: Bool { !allowed && freshSnapshot?.allowed == true }
    private var lastFreshCheck = Date.distantPast
    private var recoveryGeneration = UUID()
    private var resetting = false
    private let accessibility: () -> Bool
    private let preflight: () -> Bool
    private let request: () -> Bool
    private let showSettings: () -> Void
    private let freshProbe: (() async -> Snapshot?)?
    private let resetPermission: () async -> Int32
    init(accessibility: @escaping () -> Bool = { AXIsProcessTrusted() },
         preflight: @escaping () -> Bool = { CGPreflightPostEventAccess() },
         request: @escaping () -> Bool = {
             let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
             return AXIsProcessTrustedWithOptions(options)
         }, showSettings: @escaping () -> Void = {
             NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
         }, freshProbe: (() async -> Snapshot?)? = nil,
         resetPermission: @escaping () async -> Int32 = PastePermission.resetSystemPermission) {
        self.accessibility = accessibility; self.preflight = preflight; self.request = request; self.showSettings = showSettings
        self.freshProbe = freshProbe; self.resetPermission = resetPermission
        refresh()
    }
    @discardableResult func refresh() -> Bool {
        let current = Snapshot(accessibility: accessibility(), eventPosting: preflight())
        if current.accessibility != snapshot.accessibility || current.eventPosting != snapshot.eventPosting { snapshot = current }
        if allowed != current.allowed { allowed = current.allowed }
        return current.allowed
    }
    func checkAgain(force: Bool = false) async {
        guard !checking, !resetting else { return }
        if refresh() { freshSnapshot = nil; return }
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
        guard !resetting else { return }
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
        _ = request()
        // Prompt results are not permission grants. Re-read both OS signals.
        if !refresh() { showSettings() }
    }
}
