import AppKit
import Foundation

// WindowServer uses a top-left origin relative to the primary display.
// Match the borderless ClipboardPanel frame from AppDelegate.toggle(), even
// on a second screen. No window title or screen-capture permission is needed.
func panelFrame(_ window: [String: Any], pid: pid_t, screens: [CGRect], primaryTop: CGFloat) -> CGRect? {
    guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
          (window[kCGWindowLayer as String] as? NSNumber)?.intValue == NSWindow.Level.floating.rawValue,
          (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0 > 0,
          let bounds = window[kCGWindowBounds as String] as? [String: Any],
          let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
          rect.width > 0, rect.height > 0 else { return nil }
    let tolerance: CGFloat = 2 // pixel rounding and AppKit integral frames
    for area in screens where area.width > 32 && area.height > 0 {
        if abs(rect.width - min(area.width - 32, 1540)) <= tolerance,
           abs(rect.midX - area.midX) <= tolerance,
           abs(rect.maxY - (primaryTop - area.minY - 16)) <= tolerance,
           rect.height >= area.height * 0.25 - tolerance,
           rect.height <= area.height * 0.50 + tolerance { return rect }
    }
    return nil
}

#if LENTA_TEST_PANEL
func testWindow(_ rect: CGRect, pid: Int = 42, level: Int = NSWindow.Level.floating.rawValue,
                alpha: Double = 1) -> Bool {
    let primary = CGRect(x: 0, y: 30, width: 1440, height: 840)
    let secondary = CGRect(x: -1920, y: -280, width: 1920, height: 1060)
    return panelFrame([kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: level,
                       kCGWindowAlpha as String: alpha, kCGWindowBounds as String: rect.dictionaryRepresentation],
                      pid: 42, screens: [primary, secondary], primaryTop: 900) != nil
}
let panel = CGRect(x: 16, y: 644, width: 1408, height: 210)
precondition(testWindow(panel))
precondition(testWindow(CGRect(x: -1730, y: 634, width: 1540, height: 530)))
precondition(!testWindow(CGRect(x: 1200, y: 0, width: 24, height: 22)))
precondition(!testWindow(CGRect(x: 16, y: 634, width: 1408, height: 220), level: 0))
precondition(!testWindow(panel, pid: 43))
precondition(!testWindow(panel, alpha: 0))
precondition(!testWindow(panel.offsetBy(dx: 10, dy: 0)))
precondition(!testWindow(panel.offsetBy(dx: 0, dy: 12)))
precondition(!testWindow(CGRect(x: 16, y: 654, width: 1408, height: 200)))
precondition(!testWindow(CGRect(x: 16, y: 404, width: 1408, height: 450)))
print("LENTA_PANEL_GEOMETRY_OK")
#else
guard CommandLine.arguments.count == 5,
      let oldPID = Int32(CommandLine.arguments[3]), oldPID > 1 else { exit(2) }
let appURL = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let expected = CommandLine.arguments[2]
let output = URL(fileURLWithPath: CommandLine.arguments[4])
guard !FileManager.default.fileExists(atPath: output.path) else { exit(2) }
let deadline = Date().addingTimeInterval(100)
while Date() < deadline {
    let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
    let info = (try? Data(contentsOf: infoURL)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
    if info?["CFBundleShortVersionString"] as? String == expected,
       let identifier = info?["CFBundleIdentifier"] as? String,
       let app = NSWorkspace.shared.runningApplications.first(where: {
           $0.processIdentifier != oldPID && !$0.isTerminated && $0.isFinishedLaunching &&
           $0.bundleIdentifier == identifier && $0.bundleURL?.resolvingSymlinksInPath() == appURL
       }), let top = NSScreen.screens.first?.frame.maxY {
        let areas = NSScreen.screens.map(\.visibleFrame)
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        if let frame = windows.lazy.compactMap({ panelFrame($0, pid: app.processIdentifier,
                                                             screens: areas, primaryTop: top) }).first {
            let report: [String: Any] = ["result": "LENTA_UPDATE_INSTALL_RELAUNCH_OK", "version": expected,
                "oldPID": oldPID, "newPID": app.processIdentifier, "windowVisible": true,
                "panelMatched": true, "width": frame.width, "height": frame.height]
            #if !LENTA_OBSERVE_ONLY
            guard app.terminate() else { exit(1) }
            let end = Date().addingTimeInterval(8)
            while !app.isTerminated && Date() < end {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            guard app.isTerminated else { exit(1) }
            #endif
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic)
            print("LENTA_UPDATE_INSTALL_RELAUNCH_OK: replacement installed and new process displayed the floating panel")
            exit(0)
        }
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
fputs("Updated process did not display the Lenta panel within timeout\n", stderr)
exit(1)
#endif
