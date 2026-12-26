import AppKit
import LentaCore

/// A CI bundle exercises production delivery using a named clipboard and its
/// own disposable receiver. The signed distribution omits the probe flag.
@MainActor enum PasteProbe {
    static let bundleFlag = "LentaPasteProbeEnabled"
    private static let boardPrefix = "org.lenta.qa.paste."

    static func run(arguments: [String], bundle: Bundle = .main) async throws {
        func argument(after option: String) -> String? {
            guard let index = arguments.firstIndex(of: option), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        guard bundle.object(forInfoDictionaryKey: bundleFlag) as? Bool == true,
              let pid = argument(after: "--verify-paste-to").flatMap(Int32.init), pid > 0,
              let file = argument(after: "--verify-paste-output"),
              let boardName = argument(after: "--verify-paste-board"), boardName.hasPrefix(boardPrefix),
              UUID(uuidString: String(boardName.dropFirst(boardPrefix.count))) != nil else {
            throw HistoryError.invalidOperation
        }
        let output = URL(fileURLWithPath: file)
        let location = output.deletingLastPathComponent().resolvingSymlinksInPath()
        guard output.lastPathComponent == "sender.json", let target = NSRunningApplication(processIdentifier: pid),
              !target.isTerminated, target.bundleIdentifier == "org.lenta.ci-paste-receiver",
              target.bundleURL?.resolvingSymlinksInPath().path == location.appendingPathComponent("Receiver.app").path else {
            throw HistoryError.invalidOperation
        }

        let permission = PastePermission()
        permission.setTarget(target)
        let result: PasteResult
        if permission.allowed {
            let clipboard = NSPasteboard(name: .init(boardName))
            defer { clipboard.releaseGlobally() }
            clipboard.prepareForNewContents(with: .currentHostOnly)
            guard clipboard.setString("Lenta external paste smoke", forType: .string) else { throw HistoryError.invalidOperation }
            let version = clipboard.changeCount
            result = await PasteEventPoster.delivery(to: target, permission: permission, window: PasteWindow.focused(in: pid),
                clipboardUnchanged: { clipboard.changeCount == version }).deliver(to: pid)
            if result == .sent {
                let acknowledgement = location.appendingPathComponent("receiver-ack")
                for _ in 0..<60 {
                    if FileManager.default.fileExists(atPath: acknowledgement.path) { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
        } else {
            result = .permissionRequired
        }
        let report: [String: Any] = ["result": String(describing: result),
            "accessibility": permission.snapshot.accessibility, "eventPosting": permission.snapshot.eventPosting]
        try JSONSerialization.data(withJSONObject: report).write(to: output, options: .atomic)
    }
}
