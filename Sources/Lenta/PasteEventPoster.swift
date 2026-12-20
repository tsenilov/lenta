import AppKit
import ApplicationServices
import LentaCore

/// Keep only an opaque window reference. No titles or field values are read.
@MainActor struct PasteWindow {
    private let element: AXUIElement

    static func focused(in pid: pid_t) -> PasteWindow? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(application, 0.1) == .success else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &result) == .success,
              let result, CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return PasteWindow(element: result as! AXUIElement)
    }

    func isFocused(in pid: pid_t) -> Bool {
        guard let current = Self.focused(in: pid) else { return false }
        return CFEqual(element, current.element)
    }
}

/// Production adapter shared by real pastes and the external-app delivery smoke.
@MainActor enum PasteEventPoster {
    static let marker: Int64 = 0x4C454E544150
    static func delivery(to target: NSRunningApplication?, permission: PastePermission, window: PasteWindow? = nil,
                         clipboardUnchanged: @escaping () -> Bool = { true }) -> PasteDelivery {
        PasteDelivery(trusted: { permission.refresh() },
            frontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            keysHeld: {
                let flags = CGEventSource.flagsState(.hidSystemState)
                let modifiers: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
                return !flags.intersection(modifiers).isEmpty || [UInt16(8),9,11,18,19,20,21,23,22,26,28,25,36,76].contains {
                    CGEventSource.keyState(.hidSystemState, key: $0)
                }
            }, activate: { _ in
                if let target { NSApp.yieldActivation(to: target); target.activate(options: []) }
            }, post: { pid in
                // Apps that expose no AX windows still use the PID gate. Once
                // captured, a window must match, even if it stops responding.
                guard window?.isFocused(in: pid) != false, clipboardUnchanged() else { return false }
                return await post(to: pid)
            })
    }
    /// Recheck focus immediately before the two events, after the delivery gate
    /// waited for the shortcut's physical keys to be released.
    static func post(to pid: Int32) async -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return false }
        for event in [down, up] {
            event.flags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x000008)
            event.setIntegerValueField(.eventSourceUserData, value: marker)
        }
        down.postToPid(pid)
        // Let the recipient process the press. Once sent, always release the key
        // to that same PID, including when the caller cancels in the meantime.
        try? await Task.sleep(nanoseconds: 35_000_000)
        up.timestamp = DispatchTime.now().uptimeNanoseconds
        up.postToPid(pid)
        return true
    }
}
