import AppKit
import Carbon
import CryptoKit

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
    private let initialSelection: CFRange
    private let selectedText: String?
    let webEditor: Bool
    private let multilineWebEditor: Bool
    private let context: DraftContext?

    private static func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func read(_ name: String) -> CFTypeRef? { Self.read(field, name) }

    private static func selection(of element: AXUIElement) -> CFRange? {
        selectedRange(read(element, kAXSelectedTextRangeAttribute))
    }

    private static func selectedRange(_ value: CFTypeRef?) -> CFRange? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let ax = value as! AXValue
        var range = CFRange()
        guard AXValueGetType(ax) == .cfRange, AXValueGetValue(ax, .cfRange, &range),
              range.location >= 0, range.length >= 0, range.length <= Int.max - range.location else { return nil }
        return range
    }

    // Chromium exposes a writable AXSelectedText even when it silently ignores
    // writes. Identify web controls by ancestry rather than a list of app names.
    private static func isWebEditor(_ field: AXUIElement) -> Bool? {
        var node = field
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(300))
        return hasWebAncestor {
            guard ContinuousClock.now < deadline, let parent = read(node, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            node = parent as! AXUIElement
            AXUIElementSetMessagingTimeout(node, 0.12)
            return read(node, kAXRoleAttribute) as? String
        }
    }

    // Nested Chromium editors can be many groups below the web area.
    // Bound both the time spent on AX calls and the depth of a cyclic tree.
    static func hasWebAncestor(nextRole: () -> String?) -> Bool? {
        for _ in 0..<64 {
            guard !Task.isCancelled, let role = nextRole() else { break }
            if role == "AXWebArea" { return true }
            if role == kAXWindowRole || role == kAXApplicationRole { return false }
        }
        // A timeout or an incomplete tree does not identify a native control.
        return nil
    }

    private static func focused(in pid: pid_t) -> AXUIElement? {
        guard pid > 0, pid != getpid(), !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.12)
        guard let value = read(application, kAXFocusedUIElementAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let field = value as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.12)
        return field
    }

    private static func eligible(_ field: AXUIElement) -> Bool {
        guard let role = read(field, kAXRoleAttribute) as? String,
              read(field, kAXEnabledAttribute) as? Bool != false,
              read(field, kAXFocusedAttribute) as? Bool != false else { return false }
        var subrole: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
        let exposesSelection = result == .attributeUnsupported && role == kAXTextFieldRole &&
            selection(of: field) != nil && read(field, kAXSelectedTextAttribute) is String
        return permitsInsertion(role: role, subrole: subrole as? String, result: result,
                                secureInput: IsSecureEventInputEnabled(), exposesSelection: exposesSelection)
    }

    // Accessibility may expose a field before its caret or selected text.
    // Once observed, pin each part to this recording, including during retries.
    struct CaptureState {
        private var selection: CFRange?
        private var fragment: String?

        enum Step: Equatable { case wait, reject, ready }

        mutating func observe(range: CFRange?, text: String?) -> Step {
            guard let range else { return .wait }
            if let selection, selection.location != range.location || selection.length != range.length {
                return .reject
            }
            selection = range
            if range.length == 0 { return .ready }
            guard range.length <= 16_384 else { return .reject }
            guard let text, text.utf16.count == range.length else { return .wait }
            if let fragment, !fragment.utf16.elementsEqual(text.utf16) { return .reject }
            fragment = text
            return .ready
        }
    }

    static func capture(expectedPID: pid_t,
                        protectedField: @MainActor @Sendable () -> Void = {}) async -> Self? {
        guard !Task.isCancelled else { return nil }
        if IsSecureEventInputEnabled() { await protectedField(); return nil }
        guard AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == expectedPID, expectedPID != getpid() else { return nil }
        let pid = app.processIdentifier
        // Reading the application role requests Chromium's accessibility tree
        // without enabling a permanent screen reader mode.
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.12)
        _ = read(application, kAXRoleAttribute)
        // Some web accessibility trees are populated only after the first AX request.
        // Never switch to a new recipient or retry a known ineligible text field.
        var pinned: AXUIElement?
        var state = CaptureState()
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(750))
        for delay in [0, 60, 120, 200] {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled else { return nil }
            if IsSecureEventInputEnabled() { await protectedField(); return nil }
            guard ContinuousClock.now < deadline, !app.isTerminated,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
            if let field = focused(in: pid) {
                if let pinned, !CFEqual(pinned, field) { return nil }
                if read(field, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole {
                    await protectedField()
                    return nil
                }
                if eligible(field) {
                    if pinned == nil { pinned = field }
                    let range = selection(of: field)
                    let selected = range.flatMap { selectedFragment(field, range: $0) }
                    switch state.observe(range: range, text: selected) {
                    case .reject: return nil
                    case .wait: break
                    case .ready:
                        if let range, let web = isWebEditor(field), !Task.isCancelled {
                            let value = range.length == 0 ? read(field, kAXValueAttribute) as? String : nil
                            let context = DraftContext(value: draftValue(value, webEditor: web), caret: range)
                            let multiline = web && context != nil && read(field, kAXRoleAttribute) as? String == kAXTextAreaRole
                            return Self(pid: pid, field: field, initialSelection: range, selectedText: selected,
                                        webEditor: web, multilineWebEditor: multiline, context: context)
                        }
                    }
                } else if pinned != nil { return nil }
                else if let role = read(field, kAXRoleAttribute) as? String,
                   !["AXWebArea", kAXGroupRole, kAXWindowRole, kAXApplicationRole].contains(role) { return nil }
            }
            if delay == 0, !Task.isCancelled, app.isActive, app.bundleURL.map({ FileManager.default.fileExists(
                atPath: $0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
            }) == true {
                let target = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(target, 0.12)
                AXUIElementSetAttributeValue(target, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            }
        }
        return nil
    }

    static func replacing(_ range: CFRange, in value: String, with text: String,
                          expectedSelection: String? = nil) -> String? {
        let count = value.utf16.count
        guard range.location >= 0, range.location <= count, range.length >= 0,
              range.length <= count - range.location,
              let indices = Range(NSRange(location: range.location, length: range.length), in: value),
              indices.lowerBound.samePosition(in: value) != nil, indices.upperBound.samePosition(in: value) != nil else { return nil }
        if let expectedSelection, !value[indices].utf16.elementsEqual(expectedSelection.utf16) { return nil }
        return value.replacingCharacters(in: indices, with: text)
    }

    var stillFocused: Bool {
        guard !Task.isCancelled, let current = Self.focused(in: pid), CFEqual(current, field),
              Self.eligible(current), !IsSecureEventInputEnabled() else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    static func safeWebInput(_ text: String) -> Bool {
        !text.isEmpty && text.utf16.count <= 16_384 &&
            !text.unicodeScalars.contains { $0.value < 32 || (127...159).contains($0.value) ||
                $0.value == 0x2028 || $0.value == 0x2029 || (0xf700...0xf8ff).contains($0.value) }
    }

    // Single-line inputs and breaks that cannot be appended safely stay flat.
    static func webPreview(_ text: String) -> String {
        guard text.utf8.contains(10) else { return text }
        return text.split(separator: "\n").joined(separator: " ")
    }

    // Hold sentence punctuation while it could still introduce a line break.
    // A single event can then append "!\nToday" without selecting the "!".
    // Chromium can collapse an empty paragraph in AXValue, so keep double
    // breaks flat until the final edit. Never change an earlier live line.
    static func multilineWebPreview(_ text: String, confirmed: String) -> String {
        var prefix = text[...]
        while let last = prefix.last, ".,!?;:…".contains(last) { prefix.removeLast() }
        guard prefix.utf8.contains(10) else { return String(prefix) }
        guard let first = prefix.first, !first.isWhitespace else { return webPreview(String(prefix)) }
        guard prefix.utf8.starts(with: confirmed.utf8) else {
            // A corrected opening may still have an unambiguous word
            // anchor in DictationDraft. Preserve a safe punctuation + LF
            // pair for it. DraftEdit checks the actual append separately.
            if let line = prefix.firstIndex(of: "\n"), line > prefix.startIndex,
               ".,!?;:…".contains(prefix[prefix.index(before: line)]), !prefix.contains("\n\n") {
                return String(prefix)
            }
            return webPreview(String(prefix))
        }
        let boundary = prefix.utf8.index(prefix.startIndex, offsetBy: confirmed.utf8.count)
        guard boundary.samePosition(in: text) != nil else { return webPreview(String(prefix)) }
        let addition = prefix[boundary...]
        guard addition.utf8.contains(10) else { return String(prefix) }
        if addition.first?.isWhitespace == true || addition.contains("\n\n") {
            // The draft can send the next word first, then append the
            // punctuation and break together without a leading space.
            if let line = addition.firstIndex(of: "\n"), line > addition.startIndex,
               ".,!?;:…".contains(addition[addition.index(before: line)]), !addition.contains("\n\n") {
                return String(prefix)
            }
            let flat = webPreview(String(addition))
            let space = !confirmed.isEmpty && !flat.isEmpty && addition.first == "\n" ? " " : ""
            return confirmed + space + flat
        }
        return String(prefix)
    }

    // Chromium exposes both textareas and editable HTML as AXTextArea.
    // Once a word is visible, rich editors expose descendants. Their AX
    // offsets may omit paragraph boundaries even when AXValue is exact.
    private func hasFlatTextStorage(confirmed: String) -> Bool {
        guard multilineWebEditor, !confirmed.isEmpty else { return false }
        var count: CFIndex = 0
        return AXUIElementGetAttributeValueCount(field, kAXChildrenAttribute as CFString, &count) == .success && count == 0
    }

    // Chromium omits the paragraph separator in AXSelectedTextRange.
    // Only project a position when both the focused paragraph and the
    // global range independently agree on the same UTF-16 offset.
    static func paragraphRange(_ value: String, raw: CFRange, local: CFRange) -> CFRange? {
        let lines = value.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count == 2, local.location >= 0, local.length >= 0,
              local.location <= lines[1].utf16.count, local.length <= lines[1].utf16.count - local.location,
              raw.location == lines[0].utf16.count + local.location, raw.length == local.length else { return nil }
        let range = CFRange(location: raw.location + 1, length: raw.length)
        guard let bounds = Range(NSRange(location: range.location, length: range.length), in: value),
              bounds.lowerBound.samePosition(in: value) != nil, bounds.upperBound.samePosition(in: value) != nil,
              bounds.lowerBound.utf16Offset(in: value) == range.location,
              bounds.upperBound.utf16Offset(in: value) == range.location + range.length else { return nil }
        return range
    }

    private func paragraphGroups(_ count: Int) -> [AXUIElement]? {
        var n: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(field, kAXChildrenAttribute as CFString, &n) == .success,
              n == count, let groups = read(kAXChildrenAttribute) as? [AXUIElement], groups.count == count,
              groups.allSatisfy({ Self.read($0, kAXRoleAttribute) as? String == kAXGroupRole }) else { return nil }
        return groups
    }

    private func singleParagraph(_ previous: String) -> Bool {
        guard multilineWebEditor, !previous.isEmpty, let context, let groups = paragraphGroups(1),
              let value = draftValue(), !value.contains("\n"), context.matches(previous, value: value),
              let range = Self.selection(of: groups[0]), context.owns(previous, value: value, caret: range),
              Self.read(groups[0], kAXSelectedTextAttribute) as? String == "" else { return false }
        return true
    }

    // A final correction may span the paragraph boundary. Chromium
    // excludes its separator from both the selected range and fragment.
    // Accept that encoding only inside the exact guarded replacement.
    static func crossingRange(_ logical: CFRange, value: String) -> CFRange? {
        guard logical.location >= 0, logical.length > 1, logical.location <= value.utf16.count,
              logical.length <= value.utf16.count - logical.location,
              let line = value.firstIndex(of: "\n"), line == value.lastIndex(of: "\n"),
              let indices = Range(NSRange(location: logical.location, length: logical.length), in: value),
              indices.lowerBound < line, indices.upperBound > value.index(after: line) else { return nil }
        return CFRange(location: logical.location, length: logical.length - 1)
    }

    private func selectedDraft(_ range: CFRange) -> String? {
        if let selectedText, selectedText.contains("\n"), let context,
           let value = draftValue(), context.matches(selectedText, value: value),
           let physical = Self.crossingRange(range, value: value), paragraphGroups(2) != nil,
           let raw = Self.selection(of: field), raw.location == physical.location, raw.length == physical.length,
           let fragment = Self.selectedFragment(field, range: physical),
           fragment.utf16.elementsEqual(selectedText.filter { $0 != "\n" }.utf16) {
            return selectedText
        }
        return Self.selectedFragment(field, range: range)
    }

    private func projected(_ raw: CFRange, in value: String) -> CFRange? {
        guard multilineWebEditor, context?.beganOnSingleLine == true, value.contains("\n") else { return raw }
        var n: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(field, kAXChildrenAttribute as CFString, &n) == .success else { return nil }
        if n == 0 { return raw }
        guard let groups = paragraphGroups(2), let local = Self.selection(of: groups[1]),
              let selected = Self.read(groups[1], kAXSelectedTextAttribute) as? String,
              selected.utf16.count == local.length else { return nil }
        if raw.length > 0, let selectedText, selectedText.contains("\n"),
           let physical = Self.crossingRange(initialSelection, value: value),
           physical.location == raw.location, physical.length == raw.length,
           selected.utf16.elementsEqual(selectedText.filter { $0 != "\n" }.utf16) {
            return initialSelection
        }
        if raw.length == 0 {
            var unused: CFTypeRef?
            guard AXUIElementCopyAttributeValue(groups[0], kAXSelectedTextAttribute as CFString,
                                                 &unused) == .noValue else { return nil }
        }
        return Self.paragraphRange(value, raw: raw, local: local)
    }

    private func logicalSelection() -> CFRange? {
        guard let raw = Self.selection(of: field) else { return nil }
        guard multilineWebEditor, context?.beganOnSingleLine == true else { return raw }
        guard let value = draftValue() else { return nil }
        return projected(raw, in: value)
    }

    private func physicalRange(_ logical: CFRange) -> CFRange? {
        guard multilineWebEditor, context?.beganOnSingleLine == true else { return logical }
        guard let value = draftValue() else { return nil }
        guard value.contains("\n") else { return logical }
        var n: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(field, kAXChildrenAttribute as CFString, &n) == .success else { return nil }
        if n == 0 { return logical }
        guard n == 2 else { return nil }
        if let cross = Self.crossingRange(logical, value: value) { return cross }
        guard logical.location > 0 else { return nil }
        let raw = CFRange(location: logical.location - 1, length: logical.length)
        let first = value.prefix { $0 != "\n" }.utf16.count
        let local = CFRange(location: raw.location - first, length: raw.length)
        return Self.paragraphRange(value, raw: raw, local: local) == nil ? nil : raw
    }

    static func webDraft(_ text: String, confirmed: String, flatStorage: () -> Bool) -> String {
        let candidate = multilineWebPreview(text, confirmed: confirmed)
        if candidate.utf8.contains(10), !confirmed.utf8.contains(10), !flatStorage() {
            return webPreview(candidate)
        }
        return candidate
    }

    func previewText(_ text: String, confirmed: String = "") -> String {
        guard webEditor else { return text }
        guard multilineWebEditor else { return Self.webPreview(text) }
        let candidate = Self.multilineWebPreview(text, confirmed: confirmed)
        guard candidate.contains("\n"), !confirmed.contains("\n") else { return candidate }
        if hasFlatTextStorage(confirmed: confirmed) { return candidate }
        guard singleParagraph(confirmed) else { return Self.webPreview(candidate) }
        return Self.richPreview(candidate)
    }

    static func richPreview(_ candidate: String) -> String {
        guard let line = candidate.firstIndex(of: "\n") else { return candidate }
        let tail = candidate[candidate.index(after: line)...]
        if tail.count >= 2, !tail.contains("\n"), tail.last?.isLetter == true { return candidate }
        var head = candidate[..<line]
        while let last = head.last, ".,!?;:… ".contains(last) { head.removeLast() }
        return String(head)
    }

    // Single-line web inputs cannot accept LF. Resolve the visible form
    // before comparing/selecting the draft so confirmation checks the text
    // actually sent. History still receives the full transcript.
    static func finalWebText(_ text: String, role: String?) -> String? {
        guard safeWebCommit(text) else { return nil }
        switch role {
        case kAXTextAreaRole: return text
        case kAXTextFieldRole: return webPreview(text)
        default: return nil
        }
    }

    static func permitsStandaloneBreak(web: Bool, role: String?, selectionLength: Int) -> Bool {
        !web && role == kAXTextAreaRole && selectionLength == 0
    }

    func finalText(_ text: String) -> String? {
        // A spoken line break may update a native caret, never clear a selection
        // or synthesize a Return in a web composer.
        if DictationFormatting.isStandaloneBreak(text) {
            return Self.permitsStandaloneBreak(web: webEditor, role: read(kAXRoleAttribute) as? String,
                                               selectionLength: initialSelection.length) ? text : nil
        }
        guard webEditor, text.utf8.contains(10) else { return text }
        return Self.finalWebText(text, role: read(kAXRoleAttribute) as? String)
    }

    static func safeWebCommit(_ text: String) -> Bool {
        guard text.utf8.contains(10), text.utf16.count <= 16_384,
              let first = text.first, !first.isWhitespace else { return false }
        return safeWebInput(text.replacingOccurrences(of: "\n", with: " "))
    }

    static var modifiersHeld: Bool {
        !CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
    }

    // A different selection can have the same location and length. Keep only
    // a bounded selection, never an entire document, for this recording.
    private static func selectedFragment(_ field: AXUIElement, range: CFRange) -> String? {
        guard (1...16_384).contains(range.length),
              let value = read(field, kAXSelectedTextAttribute) as? String,
              value.utf16.count == range.length else { return nil }
        return value
    }

    static func sameSelection(_ original: CFRange, _ current: CFRange,
                              before: String?, after: String?) -> Bool {
        guard original.location == current.location, original.length == current.length else { return false }
        if original.length == 0 { return true }
        guard let before, let after, before.utf16.count == original.length else { return false }
        return before.utf16.elementsEqual(after.utf16)
    }

    private func unchanged(_ range: CFRange) -> Bool {
        guard stillFocused else { return false }
        if let context, !context.matches(selectedText ?? "", value: draftValue()) { return false }
        guard let now = logicalSelection(),
              now.location == range.location, now.length == range.length else { return false }
        return Self.sameSelection(range, now, before: selectedText, after: selectedDraft(now))
    }

    // A single Unicode event pair targets only this process. No clipboard,
    // keyboard layout switching, Return key, submit action or per-letter replay.
    @MainActor private func sendWebText(_ text: String, at range: CFRange, sessionActive: @MainActor () -> Bool) -> Bool {
        var writable = DarwinBoolean(false)
        guard Self.safeWebInput(text) || (Self.safeWebCommit(text) &&
              read(kAXRoleAttribute) as? String == kAXTextAreaRole), CGPreflightPostEventAccess(),
              AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable) == .success,
              writable.boolValue,
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return false }
        let units = Array(text.utf16)
        for event in [down, up] {
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        }
        // Unlike an AX write to a specific element, postToPid reaches the
        // currently focused editor. A slow selection read can outlive focus.
        guard unchanged(range), let current = Self.focused(in: pid), CFEqual(current, field),
              !Self.modifiersHeld, !IsSecureEventInputEnabled(), sessionActive() else { return false }
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    @MainActor private func sendNativeText(_ text: String, at range: CFRange, inline: Bool,
                                           sessionActive: @MainActor () -> Bool) -> Bool {
        var writable = DarwinBoolean(false)
        let status = AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable)
        let attribute: String
        let replacement: String
        if status == .success && writable.boolValue {
            attribute = kAXSelectedTextAttribute
            replacement = text
            guard unchanged(range) else { return false }
        } else {
            guard !inline, !webEditor, status == .success || status == .attributeUnsupported,
                  read(kAXRoleAttribute) as? String == kAXTextFieldRole,
                  AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &writable) == .success,
                  writable.boolValue, let original = read(kAXValueAttribute) as? String,
                  let updated = Self.replacing(range, in: original, with: text, expectedSelection: selectedText),
                  // AX selection and focus checks can block. Read the value
                  // again afterwards so a concurrent edit isn't overwritten.
                  unchanged(range),
                  let latest = read(kAXValueAttribute) as? String,
                  latest.utf16.elementsEqual(original.utf16), unchanged(range) else { return false }
            attribute = kAXValueAttribute
            replacement = updated
        }
        guard !IsSecureEventInputEnabled(), sessionActive() else { return false }
        let result = AXUIElementSetAttributeValue(field, attribute as CFString, replacement as CFString)
        return result == .success || result == .cannotComplete
    }

    private func matches(_ text: String, start: Int) -> Bool? {
        let length = text.utf16.count
        guard start <= Int.max - length else { return nil }
        var range = CFRange(location: start, length: length)
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var string: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString,
                                                       parameter, &string) == .success {
            return (string as? String).map { $0.utf16.elementsEqual(text.utf16) }
        }
        guard let count = read(kAXNumberOfCharactersAttribute) as? Int, count >= 0 else { return nil }
        if count < start + length { return false }
        guard count <= 65_536, let value = read(kAXValueAttribute) as? String,
              let indices = Range(NSRange(location: start, length: length), in: value) else { return nil }
        return value[indices].utf16.elementsEqual(text.utf16)
    }

    static func confirmed(before: Bool?, after: Bool?, caret: CFRange?, expectedEnd: Int) -> Bool {
        guard after == true else { return false }
        // Unknown prior content is not proof of a change.
        if before == false { return true }
        return caret?.length == 0 && caret?.location == expectedEnd
    }

    @MainActor func insert(_ text: String, sessionActive: @MainActor () -> Bool) async -> Bool {
        await insert(text, inline: false, sessionActive: sessionActive)
    }

    // Read value and caret together so an arriving event cannot normally
    // put the old value and the new caret in two consecutive AX responses.
    private func liveWebSnapshot() -> (value: String, caret: CFRange)? {
        let attributes = [kAXRoleAttribute, kAXValueAttribute, kAXSelectedTextRangeAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(field, attributes, [], &values) == .success,
              let fields = values as? [Any], fields.count == 3,
              fields[0] as? String == kAXTextAreaRole, let value = fields[1] as? String,
              let caret = Self.selectedRange(fields[2] as AnyObject) else { return nil }
        guard let normalized = Self.draftValue(value, webEditor: true) else { return nil }
        guard let logical = projected(caret, in: normalized) else { return nil }
        return (normalized, logical)
    }

    @MainActor private func insert(_ text: String, inline: Bool, liveWebLine: Bool = false,
                                   sessionActive: @MainActor () -> Bool) async -> Bool {
        let range = initialSelection
        guard !text.isEmpty, sessionActive(), text.utf16.count <= Int.max - range.location else { return false }
        if liveWebLine {
            guard inline, webEditor, multilineWebEditor, range.length == 0 else { return false }
        }
        if webEditor && Self.modifiersHeld {
            guard unchanged(range) else { return false }
            for _ in 0..<20 {
                guard !Task.isCancelled, sessionActive() else { return false }
                if !Self.modifiersHeld { break }
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return false }
            }
        }
        // Inline web edits have just verified ownership or the exact selected
        // fragment. sendWebText checks the full context and focus immediately
        // before posting. Avoid two more AX round trips with a visible selection.
        guard sessionActive(), (webEditor && inline) || unchanged(range) else { return false }
        let multiline = webEditor && text.utf8.contains(10)
        let wasPresent = inline || (multiline && context != nil) ? nil : matches(text, start: range.location)
        var adjusted = false
        // A paragraph and its child are updated in separate AX transactions.
        // Leave one frame before observing the result of a rich append.
        let settle = liveWebLine && paragraphGroups(multiline ? 1 : 2) != nil
        return await Self.deliverOnce(multilineWebCommit: multiline, settleParagraph: settle, sessionActive: sessionActive, send: {
            return webEditor ? sendWebText(text, at: range, sessionActive: sessionActive)
                : sendNativeText(text, at: range, inline: inline, sessionActive: sessionActive)
        }, confirm: {
            guard stillFocused else { return nil }
            if liveWebLine {
                guard let snapshot = liveWebSnapshot() else { return nil }
                if let status = context?.confirmsWebAppend(text, value: snapshot.value, caret: snapshot.caret) {
                    return status
                }
                // A Chromium paragraph insert can leave the caret before
                // the final letter. Never re-send, select text or post keys.
                let end = range.location + text.utf16.count
                guard multiline, !adjusted, let context, context.matches(text, value: snapshot.value),
                      snapshot.caret.length == 0, snapshot.caret.location == end - 1,
                      text.last?.isLetter == true, paragraphGroups(2) != nil,
                      var physical = physicalRange(CFRange(location: end, length: 0)),
                      let position = AXValueCreate(.cfRange, &physical),
                      let check = liveWebSnapshot(), check.value.utf16.elementsEqual(snapshot.value.utf16),
                      check.caret.location == end - 1, check.caret.length == 0,
                      stillFocused, !Self.modifiersHeld, sessionActive() else { return nil }
                adjusted = true
                let result = AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, position)
                return result == .success ? false : nil
            }
            // The final multiline commit will never be replaced. Chromium's
            // caret may exclude line breaks, so verify the entire field instead.
            if multiline, let context {
                return context.confirmsWebCommit(text, value: draftValue())
            }
            if inline { return context?.owns(text, value: draftValue(), caret: logicalSelection()) }
            let now = matches(text, start: range.location)
            let caret = now == true && wasPresent != false ? Self.selection(of: field) : nil
            return Self.confirmed(before: wasPresent, after: now, caret: caret,
                                  expectedEnd: range.location + text.utf16.count)
        })
    }

    @MainActor static func deliverOnce(
        multilineWebCommit: Bool = false, settleParagraph: Bool = false,
        now: () -> ContinuousClock.Instant = { .now },
        sleep: @MainActor (ContinuousClock.Instant) async throws -> Void = { try await Task.sleep(until: $0, clock: .continuous) },
        sessionActive: @MainActor () -> Bool, send: () -> Bool, confirm: () -> Bool?
    ) async -> Bool {
        guard !Task.isCancelled, sessionActive(), send() else { return false }
        // Poll only for confirmation. A timeout is ambiguous, so never send twice.
        // A nil observation means the original field is no longer available.
        let start = now()
        let deadline = start.advanced(by: .milliseconds(multilineWebCommit ? 1_000 : 600))
        let offsets = multilineWebCommit ? [0, 35, 110, 245, 495, 700, 925] : [0, 35, 110, 245, 495]
        for offset in offsets {
            if settleParagraph && offset == 0 { continue }
            if offset > 0 {
                do { try await sleep(start.advanced(by: .milliseconds(offset))) }
                catch { return false }
            }
            guard !Task.isCancelled, sessionActive(), now() < deadline,
                  let confirmed = confirm(), !Task.isCancelled, sessionActive(), now() < deadline else { return false }
            if confirmed { return true }
        }
        return false
    }
}

extension DictationDestination {
    // Pin the original surroundings without retaining the editor's contents.
    // AX offsets are UTF-16. Compare bytes without Unicode normalization.
    struct DraftContext {
        let start: Int
        let originalLength: Int
        let beganOnSingleLine: Bool
        private let digest: SHA256.Digest

        init?(value: String?, caret: CFRange, beganOnSingleLine: Bool? = nil) {
            guard let value, caret.length == 0, value.utf16.count <= 65_536,
                  DictationDestination.replacing(caret, in: value, with: "") != nil else { return nil }
            start = caret.location
            originalLength = value.utf16.count
            self.beganOnSingleLine = beganOnSingleLine ?? !value.contains("\n")
            digest = SHA256.hash(data: Data(value.utf8))
        }

        func range(for draft: String) -> CFRange {
            CFRange(location: start, length: draft.utf16.count)
        }

        func matches(_ draft: String, value: String?) -> Bool {
            guard let value, draft.utf16.count <= 16_384,
                  value.utf16.count == originalLength + draft.utf16.count,
                  let original = DictationDestination.replacing(range(for: draft), in: value,
                                                               with: "", expectedSelection: draft) else { return false }
            return SHA256.hash(data: Data(original.utf8)) == digest
        }

        // Only a final commit can tolerate AX reporting another line separator.
        // Never normalize the surrounding document, a live draft or a selection.
        func confirmsWebCommit(_ text: String, value: String?) -> Bool {
            guard let value, DictationDestination.safeWebCommit(text) else { return false }
            if matches(text, value: value) { return true }
            let length = value.utf16.count - originalLength
            let expected = text.utf16.count
            guard length >= expected, length <= 2 * expected,
                  let indices = Range(NSRange(location: start, length: length), in: value) else { return false }
            var observed = ""
            for character in value[indices] {
                switch character {
                case "\r", "\r\n", "\u{2028}", "\u{2029}": observed.append("\n")
                default: observed.append(character)
                }
            }
            guard observed.utf16.elementsEqual(text.utf16),
                  let normalized = DictationDestination.replacing(CFRange(location: start, length: length),
                                                                  in: value, with: text) else { return false }
            return matches(text, value: normalized)
        }

        func canReplace(_ draft: String, with text: String, in value: String?) -> Bool {
            guard let value, matches(draft, value: value),
                  let updated = DictationDestination.replacing(range(for: draft), in: value, with: text) else { return false }
            // A combining mark or ZWJ can join a neighbouring grapheme.
            return matches(text, value: updated)
        }

        func owns(_ draft: String, value: String?, caret: CFRange?) -> Bool {
            guard let caret, caret.length == 0, caret.location == start + draft.utf16.count else { return false }
            return matches(draft, value: value)
        }

        // The shifted context includes every previously confirmed word.
        // Poll while the exact old value and caret remain visible. A changed
        // offset, separator or neighbour permanently ends this preview.
        func confirmsWebAppend(_ addition: String, value: String?, caret: CFRange?) -> Bool? {
            if owns(addition, value: value, caret: caret) { return true }
            if owns("", value: value, caret: caret) { return false }
            return nil
        }
    }

    struct DraftEdit {
        let context: DraftContext
        let removed: String
        let inserted: String

        // Some editors support individual AX reads, but no batch reads.
        // Before sending we can defer to final commit. After sending, an
        // unknown response must still stop delivery to avoid duplicates.
        func liveWebRefusal(snapshot: (value: String, caret: CFRange)?) -> PreviewResult? {
            guard let snapshot else { return .skippedForSelection }
            guard removed.isEmpty, context.owns("", value: snapshot.value, caret: snapshot.caret) else {
                return .interrupted
            }
            return nil
        }

        // Retain the exact shared prefix as part of the guarded surroundings.
        // Appending words then needs no visible selection at all.
        init?(context: DraftContext, previous: String, text: String, value: String?, web: Bool) {
            guard let value, !text.isEmpty, context.canReplace(previous, with: text, in: value) else { return nil }
            let multiline = web && text.utf8.contains(10)
            guard !multiline || safeWebCommit(text) else { return nil }
            var old = previous.startIndex
            var new = text.startIndex
            while old < previous.endIndex, new < text.endIndex {
                let a = previous.index(after: old), b = text.index(after: new)
                guard previous[old..<a].utf16.elementsEqual(text[new..<b].utf16) else { break }
                old = a
                new = b
            }
            // Shortening needs a nonempty replacement. A web paragraph
            // break also needs a leading printable character in the same event.
            let needsLeadingText = multiline && (new == text.endIndex || text[new...].utf8.contains(10))
            while new > text.startIndex && (new == text.endIndex || (needsLeadingText && text[new].isWhitespace)) {
                previous.formIndex(before: &old)
                text.formIndex(before: &new)
            }
            let tail = String(previous[old...])
            let replacement = String(text[new...])
            guard !web || safeWebInput(replacement) || safeWebCommit(replacement) else { return nil }
            if old == previous.startIndex {
                self.context = context
            } else {
                let offset = context.start + previous[..<old].utf16.count
                let range = CFRange(location: offset, length: tail.utf16.count)
                guard let base = replacing(range, in: value, with: "", expectedSelection: tail),
                      let shifted = DraftContext(value: base, caret: CFRange(location: offset, length: 0),
                                                 beganOnSingleLine: context.beganOnSingleLine),
                      shifted.canReplace(tail, with: replacement, in: value) else {
                    // Removing the tail may join graphemes across the caret.
                    self.context = context
                    removed = previous
                    inserted = text
                    return
                }
                self.context = shifted
            }
            removed = tail
            inserted = replacement
        }
    }

    static func ownsDraft(_ draft: String, value: String?, caret: CFRange?) -> Bool {
        DraftContext(value: "", caret: CFRange(location: 0, length: 0))?.owns(draft, value: value, caret: caret) == true
    }

    private func draftValue() -> String? {
        Self.draftValue(read(kAXValueAttribute) as? String, webEditor: webEditor)
    }

    static func draftValue(_ value: String?, webEditor: Bool) -> String? {
        // Chromium represents a single empty paragraph (<p><br></p>) as
        // one LF at offset zero. Never trim spaces or nonempty draft text.
        return webEditor && value == "\n" ? "" : value
    }

    private func ownsDraft(_ draft: String) -> Bool {
        guard let context, stillFocused else { return false }
        return context.owns(draft, value: draftValue(), caret: logicalSelection())
    }

    func canPreviewInline() -> Bool {
        guard ownsDraft("") else { return false }
        var writable = DarwinBoolean(false)
        for attribute in [kAXSelectedTextRangeAttribute, kAXSelectedTextAttribute] {
            guard AXUIElementIsAttributeSettable(field, attribute as CFString, &writable) == .success,
                  writable.boolValue else { return false }
        }
        return true
    }

    @MainActor private func selectDraft(_ draft: String, sessionActive: @MainActor () -> Bool) -> Self? {
        guard let context else { return nil }
        let range = context.range(for: draft)
        guard var physical = physicalRange(range), !draft.isEmpty, let selection = AXValueCreate(.cfRange, &physical),
              ownsDraft(draft), sessionActive() else { return nil }
        let result = AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, selection)
        // A timed-out selection request may still take effect. On the web
        // path we can wait for the exact range and text without setting it again.
        guard result == .success || (webEditor && result == .cannotComplete) else { return nil }
        return Self(pid: pid, field: field, initialSelection: range, selectedText: draft,
                    webEditor: webEditor, multilineWebEditor: multilineWebEditor, context: context)
    }

    // Chromium can expose the old caret for several frames, then the
    // requested range before its text. Poll reads only, never reselect.
    struct DraftSelection {
        let range: CFRange
        let fragment: String?
    }

    @MainActor static func replaceWebDraftOnce(
        expected: CFRange, draft: String, multilineWebCommit: Bool = false,
        now: () -> ContinuousClock.Instant = { .now },
        sleep: @MainActor (ContinuousClock.Instant) async throws -> Void = { try await Task.sleep(until: $0, clock: .continuous) },
        sessionActive: @MainActor () -> Bool, observe: () -> DraftSelection?, insert: @MainActor () async -> Bool
    ) async -> Bool {
        guard expected.location >= 0, expected.length > 0, expected.length == draft.utf16.count,
              expected.length <= Int.max - expected.location else { return false }
        let start = now()
        let deadline = start.advanced(by: .milliseconds(multilineWebCommit ? 1_000 : 500))
        // Check a prompt AX acknowledgement before the next display frame.
        // Keep the slower checks for editors that update after a frame.
        let offsets = multilineWebCommit ? [0, 3, 20, 65, 145, 265, 465, 670, 910] : [0, 3, 20, 65, 145, 265, 465]
        var sawRange = false
        // A selection across paragraphs updates the Chromium field and its
        // children in separate AX transactions. Let the first frame settle
        // before reading either. Never retry a rejected selection or write.
        let firstCheck = draft.utf8.contains(10) ? 20 : 0
        for offset in offsets where offset >= firstCheck {
            if offset > 0 {
                do { try await sleep(start.advanced(by: .milliseconds(offset))) }
                catch { return false }
            }
            guard !Task.isCancelled, sessionActive(), now() < deadline,
                  let sample = observe(), !Task.isCancelled, sessionActive(), now() < deadline else { return false }
            if !sawRange, sample.range.length == 0,
               sample.range.location == expected.location + expected.length { continue }
            guard sample.range.location == expected.location, sample.range.length == expected.length else { return false }
            sawRange = true
            // AXSelectedText can still be empty while AXSelectedTextRange
            // already reports the requested nonempty selection.
            guard let fragment = sample.fragment, !fragment.isEmpty else { continue }
            guard sameSelection(expected, sample.range, before: draft, after: fragment) else { return false }
            return await insert()
        }
        return false
    }

    enum PreviewResult: Equatable {
        case confirmed, skippedForModifiers, skippedForSelection, interrupted
    }

    @MainActor static func attemptPreview(
        modifiersHeld: () -> Bool, sessionActive: @MainActor () -> Bool, ownsDraft: () -> Bool,
        sleep: @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(30)) },
        write: @MainActor () async -> PreviewResult
    ) async -> PreviewResult {
        for _ in 0..<20 {
            guard modifiersHeld() else { break }
            guard !Task.isCancelled, sessionActive() else { return .interrupted }
            do { try await sleep() } catch { return .interrupted }
        }
        // A shortcut can begin after the controller observed this preview.
        // Only skip before selecting or sending, while we still own the draft.
        guard !Task.isCancelled, sessionActive(), ownsDraft(),
              !Task.isCancelled, sessionActive() else { return .interrupted }
        guard !modifiersHeld() else { return .skippedForModifiers }
        return await write()
    }

    @MainActor func updateDraft(from previous: String, to text: String,
                                sessionActive: @MainActor () -> Bool) async -> Bool {
        await updatePreview(from: previous, to: text, allowSelection: true, sessionActive: sessionActive) == .confirmed
    }

    @MainActor func updatePreview(from previous: String, to text: String, allowSelection: Bool = false,
                                  sessionActive: @MainActor () -> Bool) async -> PreviewResult {
        guard let context, !text.isEmpty,
              !webEditor || Self.safeWebInput(text) || Self.safeWebCommit(text) else { return .interrupted }
        return await Self.attemptPreview(modifiersHeld: { Self.modifiersHeld }, sessionActive: sessionActive,
                                         ownsDraft: { ownsDraft(previous) }) {
            if previous.utf16.elementsEqual(text.utf16) { return sessionActive() ? .confirmed : .interrupted }
            guard let edit = DraftEdit(context: context, previous: previous, text: text,
                                       value: draftValue(), web: webEditor) else { return .interrupted }
            // Even an apparent append can require full replacement if the
            // shifted context is too long or would split a grapheme.
            if !allowSelection && !edit.removed.isEmpty { return .skippedForSelection }
            let liveWebLine = webEditor && !allowSelection && text.utf8.contains(10)
            if liveWebLine && edit.inserted.utf8.contains(10) &&
                (edit.inserted.contains("\n\n") || (!hasFlatTextStorage(confirmed: previous) && !singleParagraph(previous))) {
                return .skippedForSelection
            }
            if liveWebLine, let refusal = edit.liveWebRefusal(snapshot: liveWebSnapshot()) {
                return refusal
            }
            let confirmed = await writeDraft(edit, previous: previous, context: context,
                                             liveWebLine: liveWebLine, sessionActive: sessionActive)
            return confirmed ? .confirmed : .interrupted
        }
    }

    @MainActor private func writeDraft(_ edit: DraftEdit, previous: String, context: DraftContext,
                                       liveWebLine: Bool, sessionActive: @MainActor () -> Bool) async -> Bool {
        let range = edit.context.range(for: edit.removed)
        let anchor = Self(pid: pid, field: field, initialSelection: range, selectedText: edit.removed.isEmpty ? nil : edit.removed,
                          webEditor: webEditor, multilineWebEditor: multilineWebEditor, context: edit.context)
        if edit.removed.isEmpty {
            return await anchor.insert(edit.inserted, inline: true, liveWebLine: liveWebLine, sessionActive: sessionActive)
        }
        guard sessionActive(), let target = anchor.selectDraft(edit.removed, sessionActive: sessionActive) else { return false }
        if webEditor {
            return await Self.replaceWebDraftOnce(expected: range, draft: edit.removed,
                                                 multilineWebCommit: edit.inserted.utf8.contains(10),
                                                 sessionActive: sessionActive, observe: {
                guard target.stillFocused, context.matches(previous, value: draftValue()),
                      let range = target.logicalSelection() else { return nil }
                let expected = target.initialSelection
                let exact = range.location == expected.location && range.length == expected.length
                let fragment = exact ? target.selectedDraft(range) : nil
                return DraftSelection(range: range, fragment: fragment)
            }, insert: {
                // Only restore a selection confirmed as ours. A rejected
                // observation may have been the user's own selection.
                defer { target.restoreCaret(sessionActive: sessionActive) }
                return await target.insert(edit.inserted, inline: true, sessionActive: sessionActive)
            })
        }
        defer {
            target.restoreCaret(sessionActive: sessionActive)
        }
        // Verify the exact selected text before sending.
        for delay in [0, 20, 45, 80] {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard !Task.isCancelled, sessionActive(), target.stillFocused,
                  context.matches(previous, value: draftValue()) else { return false }
            if target.unchanged(target.initialSelection) {
                return await target.insert(edit.inserted, inline: true, sessionActive: sessionActive)
            }
        }
        return false
    }

    @MainActor private func restoreCaret(sessionActive: @MainActor () -> Bool) {
        guard sessionActive(), unchanged(initialSelection), sessionActive() else { return }
        guard var caret = physicalRange(CFRange(location: initialSelection.location + initialSelection.length, length: 0)) else { return }
        if let value = AXValueCreate(.cfRange, &caret) {
            AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value)
        }
    }
}
