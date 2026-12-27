import ApplicationServices
import Foundation

// Read only our parent XCTest process and its uniquely named fixture window.
let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 4, args.count.isMultiple(of: 2), let pid = Int32(args[0]), pid == getppid(),
      args[1].hasPrefix("Lenta AX fixture ") else { exit(2) }
guard AXIsProcessTrusted() else {
    print("External AX reader lacks accessibility permission; checking the fixture's AppKit tree")
    exit(3)
}
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 1)
AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

var found = Set<Int>()
let expected = stride(from: 2, to: args.count, by: 2)
var windowSeen = false
var maximumNodes = 0
var lastWindowStatus = AXError.success
let deadline = Date().addingTimeInterval(8)
repeat {
    var windowList: CFTypeRef?
    lastWindowStatus = AXUIElementCopyAttributeValue(app, "AXWindows" as CFString, &windowList)
    let windows = windowList as? [AXUIElement] ?? []
    if let fixture = windows.first(where: { attribute($0, "AXTitle") as? String == args[1] }) {
        windowSeen = true
        var pending = [fixture]
        var visited = Set<AXUIElement>()
        found.removeAll()
        while let node = pending.popLast(), visited.count < 1500 {
            guard visited.insert(node).inserted else { continue }
            if let role = attribute(node, "AXRole") as? String {
                if role == "AXButton", let help = attribute(node, "AXHelp") as? String {
                    for i in expected where args[i] == "AXButton:help" && args[i + 1] == help {
                        found.insert(i)
                    }
                }
                let keys = role == "AXStaticText" ? ["AXTitle", "AXDescription", "AXValue"] : ["AXTitle", "AXDescription"]
                let labels = keys.compactMap { attribute(node, $0) as? String }
                for i in expected where args[i].components(separatedBy: "|").contains(role) && labels.contains(args[i + 1]) {
                    found.insert(i)
                }
            }
            pending += attribute(node, "AXChildren") as? [AXUIElement] ?? []
        }
        maximumNodes = max(maximumNodes, visited.count)
        if expected.allSatisfy(found.contains) {
            print("Verified native AX: " + expected.map { args[$0 + 1] }.joined(separator: ", "))
            exit(0)
        }
    }
    Thread.sleep(forTimeInterval: 0.15)
} while Date() < deadline
print("Fixture window found: \(windowSeen); AXWindows status: \(lastWindowStatus.rawValue); inspected nodes: \(maximumNodes)")
for i in expected where !found.contains(i) { print("Missing native AX: \(args[i]) / \(args[i + 1])") }
exit(1)
