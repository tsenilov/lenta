import AppKit
import Darwin
import XCTest

@MainActor
enum InteractiveTestScreen {
    enum Failure: String, Error {
        case noConsole = "WindowServer test session requires an active console login for this user"
        case locked = "WindowServer test session is locked"
        case noDisplay = "WindowServer test session has no active display"
        case eventPostingDenied = "XCTest event posting permission denied in the test process"
    }

    static func check<Screen>(
        session: [String: Any]?, uid: UInt32, screen: () -> Screen?, canPostEvent: () -> Bool
    ) -> Result<Screen, Failure> {
        guard let session,
              session[kCGSessionUserIDKey as String] as? UInt32 == uid,
              session[kCGSessionOnConsoleKey as String] as? Bool == true,
              session[kCGSessionLoginDoneKey as String] as? Bool == true else {
            return .failure(.noConsole)
        }
        guard session["CGSSessionScreenIsLocked"] as? Bool != true else { return .failure(.locked) }
        guard let screen = screen() else { return .failure(.noDisplay) }
        guard canPostEvent() else { return .failure(.eventPostingDenied) }
        return .success(screen)
    }

    static func current() -> Result<NSScreen, Failure> {
        check(session: CGSessionCopyCurrentDictionary() as? [String: Any], uid: getuid(), screen: {
            let display = CGMainDisplayID()
            guard display != 0, CGDisplayIsActive(display) != 0, CGDisplayIsAsleep(display) == 0 else { return nil }
            return NSScreen.main
        }, canPostEvent: CGPreflightPostEventAccess)
    }

    static func require(file: StaticString = #filePath, line: UInt = #line) -> NSScreen? {
        switch current() {
        case .success(let screen):
            return screen
        case .failure(let reason):
            XCTFail(reason.rawValue, file: file, line: line)
            return nil
        }
    }
}

final class InteractiveTestScreenTests: XCTestCase {
    @MainActor func testRechecksSessionAfterWaitingForTheTarget() {
        let uid: UInt32 = 560
        var session: [String: Any] = [kCGSessionUserIDKey as String: uid,
                                      kCGSessionOnConsoleKey as String: true,
                                      kCGSessionLoginDoneKey as String: true]
        var probes = 0
        func readiness() -> Result<String, InteractiveTestScreen.Failure> {
            InteractiveTestScreen.check(session: session, uid: uid, screen: {
                probes += 1
                return "display"
            }, canPostEvent: { true })
        }
        XCTAssertEqual(readiness(), .success("display"))
        session[kCGSessionOnConsoleKey as String] = false
        XCTAssertEqual(readiness(), .failure(.noConsole))
        session[kCGSessionOnConsoleKey as String] = true
        session[kCGSessionLoginDoneKey as String] = false
        XCTAssertEqual(readiness(), .failure(.noConsole))
        XCTAssertEqual(probes, 1)
    }

    @MainActor func testDistinguishesConsoleDisplayAndEventPostingBeforeInput() {
        let uid: UInt32 = 560
        var console: [String: Any] = [kCGSessionUserIDKey as String: uid,
                                      kCGSessionOnConsoleKey as String: true,
                                      kCGSessionLoginDoneKey as String: true]
        func unexpectedScreen() -> String? { XCTFail("No display read before a valid console login"); return nil }
        func unexpectedEventCheck() -> Bool { XCTFail("No permission read before a valid display"); return false }

        XCTAssertEqual(InteractiveTestScreen.check(session: nil, uid: uid,
                       screen: unexpectedScreen, canPostEvent: unexpectedEventCheck), .failure(.noConsole))
        XCTAssertEqual(InteractiveTestScreen.check(session: console, uid: uid + 1,
                       screen: unexpectedScreen, canPostEvent: unexpectedEventCheck), .failure(.noConsole))
        console["CGSSessionScreenIsLocked"] = true
        XCTAssertEqual(InteractiveTestScreen.check(session: console, uid: uid,
                       screen: unexpectedScreen, canPostEvent: unexpectedEventCheck), .failure(.locked))
        console["CGSSessionScreenIsLocked"] = false
        XCTAssertEqual(InteractiveTestScreen.check(session: console, uid: uid,
                       screen: { nil as String? }, canPostEvent: unexpectedEventCheck), .failure(.noDisplay))
        XCTAssertEqual(InteractiveTestScreen.check(session: console, uid: uid,
                       screen: { "display" }, canPostEvent: { false }), .failure(.eventPostingDenied))
        XCTAssertEqual(InteractiveTestScreen.check(session: console, uid: uid,
                       screen: { "display" }, canPostEvent: { true }), .success("display"))
    }
}
