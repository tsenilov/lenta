import AppKit
import Carbon
import XCTest
import LentaCore
@testable import Lenta

@MainActor final class DictationControllerTests: XCTestCase {
    func testEveryInterfaceLanguageHasAMatchingModel() async {
        for language in L10n.Language.allCases {
            let code = DictationController.defaultLanguage(for: language)
            XCTAssertTrue(DictationModels.languages.contains(code))
            XCTAssertEqual(code, [L10n.Language.ptBR: "pt", .nb: "no-Bokmål"][language] ?? language.rawValue)
        }
    }

    func testEscapeReachesDictationEvenDuringShortcutCapture() async {
        let saved = ShortcutCapture.receive
        defer { ShortcutCapture.receive = saved }
        var captured = [UInt16]()
        ShortcutCapture.receive = { captured.append($0.code); return true }
        var handled = false
        HotKey.dispatch(KeyBinding(code: UInt16(kVK_Escape), modifiers: 0, key: "Esc")) { handled = true }
        XCTAssertTrue(handled)
        XCTAssertTrue(captured.isEmpty)
        HotKey.dispatch(DictationController.binding(false)) { XCTFail("Shortcut should go to editor") }
        XCTAssertEqual(captured, [UInt16(kVK_ANSI_D)])
    }

    func testProtectedAndUnverifiedFieldsUsePreview() async {
        for role in [kAXTextFieldRole, kAXTextAreaRole] {
            XCTAssertFalse(DictationDestination.permitsInsertion(role: role, subrole: kAXSecureTextFieldSubrole, result: .success, secureInput: false))
            XCTAssertFalse(DictationDestination.permitsInsertion(role: role, subrole: nil, result: .noValue, secureInput: true))
            XCTAssertFalse(DictationDestination.permitsInsertion(role: role, subrole: nil, result: .cannotComplete, secureInput: false))
            XCTAssertFalse(DictationDestination.permitsInsertion(role: role, subrole: "CustomPassword", result: .success, secureInput: false))
            XCTAssertTrue(DictationDestination.permitsInsertion(role: role, subrole: nil, result: .noValue, secureInput: false))
        }
        XCTAssertFalse(DictationDestination.permitsInsertion(role: kAXTextFieldRole, subrole: nil, result: .attributeUnsupported, secureInput: false))
    }

    func testSessionMustBeLoggedInOnConsoleAndUnlocked() async {
        let console = kCGSessionOnConsoleKey as String
        let login = kCGSessionLoginDoneKey as String
        let lock = "CGSSessionScreenIsLocked"
        XCTAssertFalse(DictationController.sessionAllowsDictation(nil))
        XCTAssertFalse(DictationController.sessionAllowsDictation([:]))
        XCTAssertFalse(DictationController.sessionAllowsDictation([console: true, login: false]))
        XCTAssertFalse(DictationController.sessionAllowsDictation([console: false, login: true]))
        XCTAssertFalse(DictationController.sessionAllowsDictation([console: true, login: true, lock: true]))
        XCTAssertFalse(DictationController.sessionAllowsDictation([console: true, login: true, lock: "unknown"]))
        XCTAssertFalse(DictationController.sessionAllowsDictation([console: true, login: true, lock: NSNull()]))
        XCTAssertTrue(DictationController.sessionAllowsDictation([console: true, login: true]))
        XCTAssertTrue(DictationController.sessionAllowsDictation([console: true, login: true, lock: false]))
    }

    func testTriggersWithoutRegistration() async {
        let shortcut = DictationController.binding(false)
        XCTAssertEqual(shortcut.code, UInt16(kVK_ANSI_D))
        XCTAssertEqual(shortcut.flags, [.control, .option])
        let f5 = DictationController.binding(true)
        XCTAssertEqual(f5.code, UInt16(kVK_F5))
        XCTAssertTrue(f5.flags.isEmpty)
        for action in ShortcutAction.allCases where action.global {
            XCTAssertFalse(action.initial.code == shortcut.code && action.initial.flags == shortcut.flags)
            XCTAssertFalse(action.initial.code == f5.code && action.initial.flags == f5.flags)
        }
    }

    func testResamplingWithoutAudioDevice() async throws {
        for rate in [16_000, 44_100, 48_000, 96_000] {
            let input = (0..<rate).map { Float(sin(2 * Double.pi * 440 * Double($0) / Double(rate))) }
            let samples = try DictationRecorder.convert(input, rate: Double(rate))
            XCTAssertEqual(samples.count, 16_000, accuracy: 1)
            XCTAssertTrue(samples.allSatisfy(\.isFinite))
            let crossings = zip(samples, samples.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
            XCTAssertEqual(crossings, 440, accuracy: 1)
        }
        XCTAssertThrowsError(try DictationRecorder.convert([0], rate: 0))
        XCTAssertTrue(try DictationRecorder.convert([], rate: 48_000).isEmpty)
    }
}
