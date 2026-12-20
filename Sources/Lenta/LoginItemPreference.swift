import AppKit
import LentaCore
import ServiceManagement
import SwiftUI

protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

enum LoginItemLaunch {
    static func isLoginItem(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == AEEventID(kAEOpenApplication) &&
            event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == AEKeyword(keyAELaunchedAsLogInItem)
    }

    static func isInstalledLaunch(
        bundleURL: URL = Bundle.main.bundleURL,
        identifier: String? = Bundle.main.bundleIdentifier,
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        parentPID: Int32 = getppid(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        // Launch Services starts the app under launchd. Skip direct shell invocations,
        // probes (including smoke and Sparkle exercises) and development bundles.
        let standardArguments = arguments.count == 1 || (arguments.count == 2 && arguments[1].hasPrefix("-psn_"))
        guard parentPID == 1, standardArguments, identifier == "org.lenta.clipboard",
              environment["XCTestConfigurationFilePath"] == nil, environment["CI"] == nil,
              environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { return false }
        let path = bundleURL.resolvingSymlinksInPath().path
        return path == "/Applications/Lenta.app" || path == home.appendingPathComponent("Applications/Lenta.app").path
    }
}

// The login item belongs to this macOS account. Never restore it from a settings backup.
struct LoginItemSetting {
    private static let outcomeKey = "loginItem.defaultOutcome"
    private enum Outcome: String { case handled, failed }
    let service: any LoginItemService
    let defaults: UserDefaults
    private(set) var status: SMAppService.Status = .notRegistered
    private(set) var failed = false

    var enabled: Bool { status == .enabled }

    mutating func refresh() {
        status = service.status
        failed = !enabled && status != .requiresApproval && defaults.string(forKey: Self.outcomeKey) == Outcome.failed.rawValue
    }

    mutating func applyDefaultIfNeeded() {
        guard defaults.object(forKey: Self.outcomeKey) == nil else { return }
        // Consume once, including existing registrations, denied consent and errors.
        // Only macOS knows whether the login item is currently enabled.
        defaults.set(Outcome.handled.rawValue, forKey: Self.outcomeKey)
        refresh()
        if status == .notRegistered { changeRegistration(true) }
        if status == .notFound { failed = true }
        if failed { defaults.set(Outcome.failed.rawValue, forKey: Self.outcomeKey) }
    }

    mutating func setEnabled(_ requested: Bool, openSettings: () -> Void) {
        defaults.set(Outcome.handled.rawValue, forKey: Self.outcomeKey)
        refresh()
        if requested && status == .requiresApproval {
            openSettings()
            return
        }
        guard requested != enabled else { return }
        changeRegistration(requested)
    }

    private mutating func changeRegistration(_ requested: Bool) {
        // Even a throwing call can race a successful change in System Settings.
        // Use the resulting status for both the switch and the error message.
        if requested { try? service.register() }
        else { try? service.unregister() }
        refresh()
        failed = requested != enabled && status != .requiresApproval
    }
}

struct LoginItemPreference: View {
    @State private var setting = LoginItemSetting(service: SMAppService.mainApp, defaults: .standard)

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle(isOn: Binding(get: { setting.enabled }, set: {
                setting.setEnabled($0, openSettings: SMAppService.openSystemSettingsLoginItems)
            })) {
                Text(L10n.tr("Запускать Lenta при входе в систему"))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .accessibilityLabel(L10n.tr("Запускать Lenta при входе в систему"))
            .help(L10n.tr("При входе в систему Lenta запускается в строке меню без открытия истории. Автозапуск можно отключить отдельно на каждом Mac."))
            .accessibilityIdentifier("lenta.launchAtLogin")
            if setting.status == .requiresApproval {
                Button(L10n.tr("Разрешить в настройках macOS…")) {
                    SMAppService.openSystemSettingsLoginItems()
                }.controlSize(.small)
            } else if setting.failed {
                Text(L10n.tr("Не удалось настроить автозапуск. Проверьте объекты входа в настройках macOS."))
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { setting.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            setting.refresh()
        }
    }
}
