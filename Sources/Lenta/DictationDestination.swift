import AppKit
import Carbon

struct DictationDestination {
    static func permitsInsertion(role: String, subrole: String?, result: AXError, secureInput: Bool,
                                 exposesSelection: Bool = false) -> Bool {
        guard !secureInput, [kAXTextAreaRole, kAXTextFieldRole].contains(role) else { return false }
        switch result {
        case .success:
            // WebKit and Chromium can expose HTML inputs as AXTextEntry.
            return subrole == kAXSearchFieldSubrole || subrole == "AXTextEntry" ||
                (role == kAXTextAreaRole && subrole == "AXContentEditable")
        case .noValue:
            return subrole == nil
        case .attributeUnsupported:
            // Some NSTextFields omit AXSubrole altogether. Require an exposed
            // selection in that case, never infer editability from AXValue alone.
            return subrole == nil && (role == kAXTextAreaRole || exposesSelection)
        default:
            return false
        }
    }

    let pid: pid_t
    let field: AXUIElement

    private func read(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, name as CFString, &value) == .success else { return nil }
        return value
    }

    private var selection: CFRange? {
        guard let value = read(kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let ax = value as! AXValue
        var range = CFRange()
        guard AXValueGetType(ax) == .cfRange, AXValueGetValue(ax, .cfRange, &range),
              range.location >= 0, range.length >= 0 else { return nil }
        return range
    }

    static func current() -> Self? {
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let destination = Self(pid: pid, field: value as! AXUIElement)
        guard let role = destination.read(kAXRoleAttribute) as? String else { return nil }
        var subrole: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(destination.field, kAXSubroleAttribute as CFString, &subrole)
        let exposesSelection = result == .attributeUnsupported && role == kAXTextFieldRole &&
            destination.selection != nil && destination.read(kAXSelectedTextAttribute) is String
        guard permitsInsertion(role: role, subrole: subrole as? String, result: result,
                               secureInput: IsSecureEventInputEnabled(), exposesSelection: exposesSelection),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        return destination
    }

    static func replacing(_ range: CFRange, in value: String, with text: String) -> String? {
        let count = value.utf16.count
        guard range.location >= 0, range.location <= count, range.length >= 0,
              range.length <= count - range.location,
              let indices = Range(NSRange(location: range.location, length: range.length), in: value),
              indices.lowerBound.samePosition(in: value) != nil, indices.upperBound.samePosition(in: value) != nil else { return nil }
        return value.replacingCharacters(in: indices, with: text)
    }

    private var stillFocused: Bool {
        guard let current = Self.current() else { return false }
        return current.pid == pid && CFEqual(current.field, field)
    }

    func insert(_ text: String) -> Bool {
        guard !text.isEmpty, stillFocused else { return false }
        var writable = DarwinBoolean(false)
        let status = AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable)
        let attribute: String
        let replacement: String
        if status == .success && writable.boolValue {
            attribute = kAXSelectedTextAttribute
            replacement = text
        } else {
            // Only rewrite a plain single-line control. Replacing AXValue in
            // a rich editor could discard formatting or embedded objects.
            guard status == .success || status == .attributeUnsupported,
                  read(kAXRoleAttribute) as? String == kAXTextFieldRole,
                  AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &writable) == .success,
                  writable.boolValue, let range = selection,
                  let original = read(kAXValueAttribute) as? String,
                  let updated = Self.replacing(range, in: original, with: text),
                  let latest = read(kAXValueAttribute) as? String, latest.utf16.elementsEqual(original.utf16),
                  let caret = selection, caret.location == range.location, caret.length == range.length else { return false }
            attribute = kAXValueAttribute
            replacement = updated
        }
        // Even a timeout can mean the app accepted the write. Never retry.
        guard stillFocused, !IsSecureEventInputEnabled() else { return false }
        return AXUIElementSetAttributeValue(field, attribute as CFString, replacement as CFString) == .success
    }
}
