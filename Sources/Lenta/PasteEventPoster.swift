import AppKit
import ApplicationServices
import LentaCore

/// Keep only an opaque window reference. No titles or field values are read.
@MainActor struct PasteWindow {
    private let element: AXUIElement

    static func focused(in pid: pid_t) -> PasteWindow? {
        guard pid > 0 else { return nil }
        if PastePermission.usesScopedAccess {
            guard let app = NSRunningApplication(processIdentifier: pid),
                  let target = PastePermission.Target(app),
                  PastePermission.isAuthorized(for: target.bundleID) else { return nil }
        } else if !AXIsProcessTrusted() { return nil }
        let application = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(application, 0.1) == .success else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &result) == .success,
              let result, CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        let window = result as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(window, &owner) == .success, owner == pid else { return nil }
        return PasteWindow(element: window)
    }

    func isFocused(in pid: pid_t) -> Bool {
        guard let current = Self.focused(in: pid) else { return false }
        return CFEqual(element, current.element)
    }
}

/// Scoped access may permit the application's own Paste command while Quartz
/// event synthesis is unavailable. Only read menu shortcuts and enabled state.
private struct PasteMenuCommand: @unchecked Sendable {
    // The AX reference is handed from the worker to the main actor exactly once.
    let item: AXUIElement

    static func find(in pid: pid_t) async -> Self? {
        let deadline = ContinuousClock.now + .milliseconds(450)
        let application = AXUIElementCreateApplication(pid)
        var bar: CFTypeRef?
        guard !Task.isCancelled, AXUIElementSetMessagingTimeout(application, 0.1) == .success,
              AXUIElementCopyAttributeValue(application, kAXMenuBarAttribute as CFString, &bar) == .success,
              let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        for heading in children(bar as! AXUIElement, in: pid, limit: 24) {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            guard let menu = children(heading, in: pid, limit: 1).first else { continue }
            for command in children(menu, in: pid, limit: 96) {
                guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
                if matches(command, in: pid) { return Self(item: command) }
            }
        }
        return nil
    }

    private static func children(_ element: AXUIElement, in pid: pid_t, limit: Int) -> [AXUIElement] {
        var values: CFArray?
        var owner: pid_t = 0
        guard !Task.isCancelled, AXUIElementGetPid(element, &owner) == .success, owner == pid,
              AXUIElementSetMessagingTimeout(element, 0.1) == .success,
              AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, limit, &values) == .success,
              let values else { return [] }
        return (values as NSArray).compactMap { child in
            guard CFGetTypeID(child as AnyObject) == AXUIElementGetTypeID() else { return nil }
            return (child as! AXUIElement)
        }
    }

    private static func matches(_ item: AXUIElement, in pid: pid_t) -> Bool {
        var owner: pid_t = 0
        let attributes = [kAXRoleAttribute, kAXEnabledAttribute, kAXMenuItemCmdCharAttribute,
                          kAXMenuItemCmdVirtualKeyAttribute, kAXMenuItemCmdModifiersAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementGetPid(item, &owner) == .success, owner == pid,
              AXUIElementSetMessagingTimeout(item, 0.1) == .success,
              AXUIElementCopyMultipleAttributeValues(item, attributes, [], &values) == .success,
              let fields = values as? [Any], fields.count == 5,
              fields[0] as? String == kAXMenuItemRole, fields[1] as? Bool == true else { return false }
        return PasteEventPoster.matchesPasteShortcut(character: fields[2] as? String,
                                                     virtualKey: fields[3] as? Int, modifiers: fields[4] as? Int)
    }

    @MainActor func press(in pid: pid_t, ready: @MainActor () -> Bool) -> Bool {
        // The target may have rebuilt its menus while the search was running.
        // An AX timeout can also mean the action ran. Never retry by keyboard.
        guard !Task.isCancelled, Self.matches(item, in: pid), ready(), !Task.isCancelled else { return false }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }
}

/// Production adapter shared by real pastes and the external-app delivery smoke.
@MainActor enum PasteEventPoster {
    static let marker: Int64 = 0x4C454E544150

    nonisolated static func matchesPasteShortcut(character: String?, virtualKey: Int?, modifiers: Int?) -> Bool {
        // AX modifier zero is Command alone. Never invoke Paste and Match Style
        // or an unrelated shortcut that happens to use the same physical key.
        guard modifiers == 0 else { return false }
        if let character, !character.isEmpty { return character == "V" || character == "v" }
        return virtualKey == 9
    }

    private static func keysHeld() -> Bool {
        let flags = CGEventSource.flagsState(.hidSystemState)
        let modifiers: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskControl]
        return !flags.intersection(modifiers).isEmpty || [UInt16(8),9,11,18,19,20,21,23,22,26,28,25,36,76].contains {
            CGEventSource.keyState(.hidSystemState, key: $0)
        }
    }

    static func delivery(to target: NSRunningApplication?, permission: PastePermission, window: PasteWindow? = nil,
                         clipboardUnchanged: @escaping () -> Bool = { true }) -> PasteDelivery {
        let destination = target.flatMap(PastePermission.Target.init)
        func authorized() -> Bool {
            guard let target, !target.isTerminated else { return false }
            return permission.canPaste(to: destination)
        }
        return PasteDelivery(trusted: authorized,
            frontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            keysHeld: keysHeld, activate: { _ in
                if let target { NSApp.yieldActivation(to: target); target.activate(options: []) }
            }, post: { pid in
                @MainActor func ready() -> Bool {
                    guard !Task.isCancelled, target?.processIdentifier == pid, authorized(),
                          window?.isFocused(in: pid) != false, clipboardUnchanged() else { return false }
                    return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && !keysHeld()
                }
                guard ready() else { return false }
                if PastePermission.usesScopedAccess && !canPostShortcut(PastePermission.Snapshot.read()) {
                    guard window != nil else { return false }
                    let command = await PasteMenuCommand.find(in: pid)
                    return command?.press(in: pid, ready: ready) == true
                }
                return await post(to: pid)
            })
    }

    nonisolated static func canPostShortcut(_ global: PastePermission.Snapshot) -> Bool {
        global.accessibility && global.eventPosting
    }

    /// Recheck focus immediately before the two events, after the delivery gate
    /// waited for the shortcut's physical keys to be released.
    private static func post(to pid: Int32) async -> Bool {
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
