import AppKit
import ServiceManagement
import XCTest
@testable import Lenta

final class LoginItemSettingTests: XCTestCase {
    private final class Service: LoginItemService {
        var status = SMAppService.Status.notRegistered
        var requests: [Bool] = []
        var needsApproval = false
        var fail = false

        func register() throws {
            requests.append(true)
            if fail { throw CocoaError(.fileWriteNoPermission) }
            status = needsApproval ? .requiresApproval : .enabled
        }

        func unregister() throws {
            requests.append(false)
            if fail { throw CocoaError(.fileWriteNoPermission) }
            status = .notRegistered
        }
    }

    private func isolatedDefaults() -> UserDefaults {
        let suite = "org.lenta.login-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testDefaultRegistersOncePerMacEvenAfterSystemRemoval() {
        let service = Service()
        let defaults = isolatedDefaults()
        var first = LoginItemSetting(service: service, defaults: defaults)
        first.applyDefaultIfNeeded()
        XCTAssertTrue(first.enabled)
        service.status = .notRegistered
        var next = LoginItemSetting(service: service, defaults: defaults)
        next.applyDefaultIfNeeded()
        XCTAssertEqual(service.requests, [true])
        let otherService = Service()
        var other = LoginItemSetting(service: otherService, defaults: isolatedDefaults())
        other.applyDefaultIfNeeded()
        XCTAssertEqual(otherService.requests, [true])
    }

    func testExplicitOptOutBeforeFirstInstalledLaunchIsRespected() {
        let service = Service()
        service.status = .enabled
        let defaults = isolatedDefaults()
        var setting = LoginItemSetting(service: service, defaults: defaults)
        setting.setEnabled(false) { XCTFail() }
        var next = LoginItemSetting(service: service, defaults: defaults)
        next.applyDefaultIfNeeded()
        XCTAssertEqual(service.requests, [false])
    }

    func testDefaultLeavesExistingSystemDecisionsAndMissingServiceAlone() {
        for status in [SMAppService.Status.enabled, .requiresApproval, .notFound] {
            let service = Service()
            service.status = status
            var setting = LoginItemSetting(service: service, defaults: isolatedDefaults())
            setting.applyDefaultIfNeeded()
            XCTAssertEqual(setting.status, status)
            service.status = .notRegistered
            setting.applyDefaultIfNeeded()
            XCTAssertTrue(service.requests.isEmpty)
        }
    }

    func testDefaultNeverRetriesOnFailureOrPendingConsent() {
        for denied in [true, false] {
            let service = Service()
            service.fail = denied
            service.needsApproval = !denied
            var setting = LoginItemSetting(service: service, defaults: isolatedDefaults())
            setting.applyDefaultIfNeeded()
            XCTAssertEqual(setting.failed, denied)
            XCTAssertFalse(setting.enabled)
            service.fail = false
            service.status = .notRegistered
            setting.applyDefaultIfNeeded()
            XCTAssertEqual(service.requests, [true])
        }
    }

    func testOpeningSettingsAfterDefaultFailureOffersManualRecovery() {
        let service = Service()
        let defaults = isolatedDefaults()
        service.fail = true
        var first = LoginItemSetting(service: service, defaults: defaults)
        first.applyDefaultIfNeeded()
        var preference = LoginItemSetting(service: service, defaults: defaults)
        preference.refresh()
        XCTAssertTrue(preference.failed)
        XCTAssertEqual(service.requests, [true])
        service.fail = false
        preference.setEnabled(true) { XCTFail() }
        XCTAssertTrue(preference.enabled)
        XCTAssertFalse(preference.failed)
        preference.setEnabled(false) { XCTFail() }
        preference.refresh()
        XCTAssertFalse(preference.failed)
        XCTAssertEqual(service.requests, [true, true, false])
    }

    func testOnlyInstalledNormalLaunchQualifies() {
        func qualifies(_ path: String, identifier: String = "org.lenta.clipboard", args: [String] = [],
                       environment: [String: String] = [:], parent: Int32 = 1) -> Bool {
            LoginItemLaunch.isInstalledLaunch(bundleURL: URL(fileURLWithPath: path), identifier: identifier,
                arguments: ["Lenta"] + args, environment: environment, parentPID: parent,
                home: URL(fileURLWithPath: "/Users/example"))
        }
        let installed = "/Applications/Lenta.app"
        XCTAssertTrue(qualifies(installed))
        XCTAssertTrue(qualifies(installed, args: ["-psn_0_123"]))
        XCTAssertTrue(qualifies("/Users/example/Applications/Lenta.app"))
        XCTAssertFalse(qualifies("/Volumes/Lenta/Lenta.app"))
        XCTAssertFalse(qualifies("/private/tmp/dist/Lenta.app"))
        XCTAssertFalse(qualifies(installed, parent: 123))
        XCTAssertFalse(qualifies(installed, identifier: "org.lenta.fixture"))
        XCTAssertFalse(qualifies(installed, environment: ["XCTestConfigurationFilePath": "test"]))
        XCTAssertFalse(qualifies(installed, environment: ["CI": "true"]))
        for flag in ["--smoke-test-output", "--verify-installation", "--exercise-update-to", "--permission-probe"] {
            XCTAssertFalse(qualifies(installed, args: [flag]))
        }
    }

    func testLoginAppleEventIsDistinctFromManualLaunch() {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        XCTAssertFalse(LoginItemLaunch.isLoginItem(nil))
        XCTAssertFalse(LoginItemLaunch.isLoginItem(event))
        event.setParam(NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)),
                       forKeyword: AEKeyword(keyAEPropData))
        XCTAssertTrue(LoginItemLaunch.isLoginItem(event))
    }

    func testOpeningAndRefreshingOnlyReadTheSystemSetting() {
        let service = Service()
        var setting = LoginItemSetting(service: service, defaults: isolatedDefaults())
        setting.refresh()
        XCTAssertFalse(setting.enabled)
        service.status = .enabled
        setting.refresh()
        XCTAssertTrue(setting.enabled)
        service.status = .notRegistered
        setting.refresh()
        XCTAssertFalse(setting.enabled)
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testToggleRechecksCurrentStatusBeforeMakingChanges() {
        let service = Service()
        var setting = LoginItemSetting(service: service, defaults: isolatedDefaults())
        setting.setEnabled(true) { XCTFail() }
        XCTAssertTrue(setting.enabled)
        setting.setEnabled(false) { XCTFail() }
        XCTAssertFalse(setting.enabled)
        service.status = .enabled
        setting.setEnabled(true) { XCTFail() }
        XCTAssertTrue(setting.enabled)
        XCTAssertFalse(setting.failed)
        XCTAssertEqual(service.requests, [true, false])
    }

    func testApprovalDoesNotAppearEnabledOrTriggerRepeatedRegistration() {
        let service = Service()
        service.needsApproval = true
        var setting = LoginItemSetting(service: service, defaults: isolatedDefaults())
        setting.setEnabled(true) { XCTFail() }
        XCTAssertEqual(setting.status, .requiresApproval)
        XCTAssertFalse(setting.enabled)
        XCTAssertFalse(setting.failed)
        var opened = false
        setting.setEnabled(true) { opened = true }
        XCTAssertTrue(opened)
        XCTAssertEqual(service.requests, [true])
        service.status = .enabled
        setting.refresh()
        XCTAssertTrue(setting.enabled)
    }

    func testFailedChangesKeepActualStateAndRecoverOnRefresh() {
        let service = Service()
        service.fail = true
        var setting = LoginItemSetting(service: service, defaults: isolatedDefaults())
        setting.setEnabled(true) { XCTFail() }
        XCTAssertFalse(setting.enabled)
        XCTAssertTrue(setting.failed)
        service.status = .enabled
        setting.setEnabled(false) { XCTFail() }
        XCTAssertTrue(setting.enabled)
        XCTAssertTrue(setting.failed)
        service.status = .notFound
        setting.refresh()
        XCTAssertFalse(setting.enabled)
        XCTAssertFalse(setting.failed)
        setting.setEnabled(true) { XCTFail() }
        XCTAssertTrue(setting.failed)
        service.status = .notRegistered
        setting.refresh()
        XCTAssertFalse(setting.failed)
    }
}
