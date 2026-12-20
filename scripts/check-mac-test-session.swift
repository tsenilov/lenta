import CoreGraphics
import Darwin
import Foundation

func unavailable(_ reason: String) -> Never {
    FileHandle.standardError.write(Data(("WindowServer session unavailable: " + reason + "\n").utf8))
    exit(1)
}

// Accessibility and a display may remain available while the login screen owns input.
guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
      session[kCGSessionUserIDKey as String] as? UInt32 == getuid(),
      session[kCGSessionOnConsoleKey as String] as? Bool == true,
      session[kCGSessionLoginDoneKey as String] as? Bool == true else {
    unavailable("Run the native tests from the Mac user's active console session.")
}
if session["CGSSessionScreenIsLocked"] as? Bool == true {
    unavailable("Unlock the Mac and keep the screen unlocked for the native tests.")
}
