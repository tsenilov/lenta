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

    static func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func read(_ name: String) -> CFTypeRef? { Self.read(field, name) }

    static func selection(of element: AXUIElement) -> CFRange? {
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

    // Chromium counts the text of each paragraph but omits the separating
    // LF in AXSelectedTextRange. With an initially single-line document
    // every live append ends in the last paragraph, before any old suffix.
    // Empty paragraphs are ambiguous in AX and only allowed at commit.
    private struct Paragraphs {
        let value: String
        let count: Int
        let lastStart: Int

        init?(_ value: String) {
            let lines = value.split(separator: "\n", omittingEmptySubsequences: false)
            guard let last = lines.last, !lines.contains(where: \.isEmpty) else { return nil }
            self.value = value
            count = lines.count
            lastStart = last.startIndex.utf16Offset(in: value)
        }

        func logical(raw: CFRange, local: CFRange) -> CFRange? {
            let lastLength = value.utf16.count - lastStart
            guard count > 1, local.location >= 0, local.location <= lastLength,
                  local.length >= 0, local.length <= lastLength - local.location,
                  raw.location == lastStart - (count - 1) + local.location,
                  raw.length == local.length else { return nil }
            let range = CFRange(location: lastStart + local.location, length: local.length)
            return bounds(range) == nil ? nil : range
        }

        // A final correction may start in any earlier paragraph. Omit
        // separators before the edit from its start, and separators inside
        // the edit from its length. Never select only a paragraph boundary.
        func physical(_ logical: CFRange) -> CFRange? {
            guard let indices = bounds(logical) else { return nil }
            if logical.location >= lastStart {
                return CFRange(location: logical.location - (count - 1), length: logical.length)
            }
            guard logical.location + logical.length > lastStart, value[indices.lowerBound] != "\n" else { return nil }
            let before = value[..<indices.lowerBound].filter { $0 == "\n" }.count
            return CFRange(location: logical.location - before, length: logical.length - (count - 1 - before))
        }

        private func bounds(_ range: CFRange) -> Range<String.Index>? {
            guard range.location >= 0, range.location <= value.utf16.count, range.length >= 0,
                  range.length <= value.utf16.count - range.location,
                  let indices = Range(NSRange(location: range.location, length: range.length), in: value),
                  indices.lowerBound.samePosition(in: value) != nil, indices.upperBound.samePosition(in: value) != nil,
                  indices.lowerBound.utf16Offset(in: value) == range.location,
                  indices.upperBound.utf16Offset(in: value) == range.location + range.length else { return nil }
            return indices
        }
    }

    static func paragraphRange(_ value: String, raw: CFRange, local: CFRange) -> CFRange? {
        Paragraphs(value)?.logical(raw: raw, local: local)
    }

    // An AX timeout applies to one object only. Give all the children of
    // one projection a shared budget, including the final freshness check.
    struct ProjectionBudget {
        private let deadline: ContinuousClock.Instant

        init(start: ContinuousClock.Instant = .now) {
            deadline = start.advanced(by: .milliseconds(120))
        }

        func remaining(at now: ContinuousClock.Instant = .now) -> Float? {
            guard !Task.isCancelled, now < deadline else { return nil }
            let parts = now.duration(to: deadline).components
            return min(0.12, Float(parts.seconds) + Float(parts.attoseconds) * 1e-18)
        }

        func prepare(_ element: AXUIElement) -> Bool {
            guard let timeout = remaining() else { return false }
            return AXUIElementSetMessagingTimeout(element, timeout) == .success
        }
    }

    // AX can return CFNull for unsupported attributes in a batch. Only
    // an explicit noValue proves this paragraph has no active selection.
    static func inactiveParagraph(_ attributes: [Any], readSelection: () -> AXError) -> Bool {
        guard attributes.count == 2, attributes[0] as? String == kAXGroupRole else { return false }
        if attributes[1] is NSNull { return readSelection() == .noValue }
        let value = attributes[1] as AnyObject
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        let error = value as! AXValue
        var result = AXError.failure
        return AXValueGetType(error) == .axError && AXValueGetValue(error, .axError, &result) && result == .noValue
    }

    private func lastParagraph(_ count: Int, inactiveEarlier: Bool = false,
                               budget: ProjectionBudget) -> AXUIElement? {
        defer { AXUIElementSetMessagingTimeout(field, 0.12) }
        guard budget.prepare(field), let groups = read(kAXChildrenAttribute) as? [AXUIElement],
              groups.count == count, let last = groups.last else { return nil }
        let attributes = [kAXRoleAttribute, kAXSelectedTextAttribute] as CFArray
        for group in groups.dropLast() {
            guard budget.prepare(group) else { return nil }
            if inactiveEarlier {
                var values: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(group, attributes, [], &values) == .success,
                      let pair = values as? [Any], Self.inactiveParagraph(pair, readSelection: {
                          guard budget.prepare(group) else { return .cannotComplete }
                          var unused: CFTypeRef?
                          return AXUIElementCopyAttributeValue(group, kAXSelectedTextAttribute as CFString, &unused)
                      }) else { return nil }
            } else if Self.read(group, kAXRoleAttribute) as? String != kAXGroupRole { return nil }
        }
        guard budget.prepare(last), Self.read(last, kAXRoleAttribute) as? String == kAXGroupRole,
              budget.remaining() != nil else { return nil }
        return last
    }

    private func paragraphSelection(_ count: Int, inactiveEarlier: Bool,
                                    budget: ProjectionBudget) -> (range: CFRange, text: String)? {
        guard let last = lastParagraph(count, inactiveEarlier: inactiveEarlier, budget: budget),
              budget.prepare(last), let range = Self.selection(of: last),
              budget.prepare(last), let text = Self.read(last, kAXSelectedTextAttribute) as? String,
              text.utf16.count == range.length, budget.remaining() != nil else { return nil }
        return (range, text)
    }

    private func canAppendParagraph(_ previous: String) -> Bool {
        guard multilineWebEditor, !previous.isEmpty, let context, context.beganOnSingleLine,
              let value = draftValue(), context.matches(previous, value: value),
              let paragraphs = Paragraphs(value),
              let local = paragraphSelection(paragraphs.count, inactiveEarlier: false,
                                             budget: ProjectionBudget()) else { return false }
        let end = context.start + previous.utf16.count
        // The live snapshot also verifies the field range and all earlier
        // groups before posting, including when a hypothesis skipped lines.
        return local.range.length == 0 && local.range.location == end - paragraphs.lastStart
    }

    // A final correction may span the paragraph boundary. Chromium
    // excludes its separator from both the selected range and fragment.
    // Accept that encoding only inside the exact guarded replacement.
    static func crossingRange(_ logical: CFRange, value: String) -> CFRange? {
        guard let paragraphs = Paragraphs(value), logical.location < paragraphs.lastStart else { return nil }
        return paragraphs.physical(logical)
    }

    private func selectedDraft(_ range: CFRange) -> String? {
        if let selectedText, selectedText.contains("\n"), let context,
           let value = draftValue(), context.matches(selectedText, value: value),
           let paragraphs = Paragraphs(value), range.location < paragraphs.lastStart,
           let physical = paragraphs.physical(range), lastParagraph(paragraphs.count, budget: ProjectionBudget()) != nil,
           let raw = Self.selection(of: field), raw.location == physical.location, raw.length == physical.length,
           let fragment = Self.selectedFragment(field, range: physical),
           fragment.utf16.elementsEqual(selectedText.filter { $0 != "\n" }.utf16) {
            return selectedText
        }
        return Self.selectedFragment(field, range: range)
    }

    private func projected(_ raw: CFRange, in value: String) -> CFRange? {
        guard multilineWebEditor, context?.beganOnSingleLine == true, value.contains("\n") else { return raw }
        let budget = ProjectionBudget()
        defer { AXUIElementSetMessagingTimeout(field, 0.12) }
        var n: CFIndex = 0
        guard budget.prepare(field),
              AXUIElementGetAttributeValueCount(field, kAXChildrenAttribute as CFString, &n) == .success,
              budget.remaining() != nil else { return nil }
        if n == 0 { return raw }
        guard let paragraphs = Paragraphs(value), n == paragraphs.count,
              let local = paragraphSelection(n, inactiveEarlier: raw.length == 0, budget: budget),
              budget.prepare(field), Self.sameWebSnapshot(value: value, raw: raw, current: webFieldSnapshot()),
              budget.remaining() != nil else { return nil }
        if raw.length > 0, let selectedText, selectedText.contains("\n"),
           initialSelection.location < paragraphs.lastStart, let physical = paragraphs.physical(initialSelection),
           physical.location == raw.location, physical.length == raw.length,
           local.text.utf16.elementsEqual(selectedText.filter { $0 != "\n" }.utf16) {
            return initialSelection
        }
        return paragraphs.logical(raw: raw, local: local.range)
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
        guard let paragraphs = Paragraphs(value), n == paragraphs.count else { return nil }
        return paragraphs.physical(logical)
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
        guard candidate.contains("\n") else { return candidate }
        if confirmed.contains("\n") {
            // Defer short or incomplete new lines without flattening
            // any previously acknowledged paragraphs.
            guard candidate.utf8.lazy.filter({ $0 == 10 }).count > confirmed.utf8.lazy.filter({ $0 == 10 }).count,
                  !hasFlatTextStorage(confirmed: confirmed) else { return candidate }
            return Self.richPreview(candidate)
        }
        if hasFlatTextStorage(confirmed: confirmed) { return candidate }
        guard canAppendParagraph(confirmed) else { return Self.webPreview(candidate) }
        return Self.richPreview(candidate)
    }

    static func richPreview(_ candidate: String) -> String {
        guard let line = candidate.lastIndex(of: "\n") else { return candidate }
        let tail = candidate[candidate.index(after: line)...]
        if tail.count >= 2, tail.last?.isLetter == true { return candidate }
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

    private func unchanged(_ range: CFRange, liveWebLine: Bool = false) -> Bool {
        guard stillFocused else { return false }
        if liveWebLine {
            guard let context, range.length == 0, range.location == context.start,
                  let snapshot = liveWebSnapshot() else { return false }
            return context.owns("", value: snapshot.value, caret: snapshot.caret)
        }
        if let context, !context.matches(selectedText ?? "", value: draftValue()) { return false }
        guard let now = logicalSelection(),
              now.location == range.location, now.length == range.length else { return false }
        return Self.sameSelection(range, now, before: selectedText, after: selectedDraft(now))
    }

    // A single Unicode event pair targets only this process. No clipboard,
    // keyboard layout switching, Return key, submit action or per-letter replay.
    @MainActor private func sendWebText(_ text: String, at range: CFRange, liveWebLine: Bool,
                                        sessionActive: @MainActor () -> Bool) -> Bool {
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
        guard unchanged(range, liveWebLine: liveWebLine), let current = Self.focused(in: pid), CFEqual(current, field),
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
    func webFieldSnapshot() -> (value: String, raw: CFRange)? {
        let attributes = [kAXRoleAttribute, kAXValueAttribute, kAXSelectedTextRangeAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(field, attributes, [], &values) == .success,
              let fields = values as? [Any], fields.count == 3,
              fields[0] as? String == kAXTextAreaRole, let value = fields[1] as? String,
              let caret = Self.selectedRange(fields[2] as AnyObject) else { return nil }
        guard let normalized = Self.draftValue(value, webEditor: true) else { return nil }
        return (normalized, caret)
    }

    // A user can move the caret within the same focused field while its
    // children are being read. Reject a mixed observation, including edits
    // with an unchanged total length or a canonically equivalent spelling.
    static func sameWebSnapshot(value: String, raw: CFRange, current: (value: String, raw: CFRange)?) -> Bool {
        guard let current, raw.location == current.raw.location, raw.length == current.raw.length else { return false }
        return value.utf16.elementsEqual(current.value.utf16)
    }

    private func liveWebSnapshot() -> (value: String, caret: CFRange)? {
        guard let sample = webFieldSnapshot(), let logical = projected(sample.raw, in: sample.value) else { return nil }
        return (sample.value, logical)
    }

    // Only after a successful caret write may the field and the last
    // paragraph acknowledge that one UTF-16 step in separate AX updates.
    // Keep the text pinned, and never turn a partial update into success.
    struct CaretAdjustment {
        private let context: DraftContext
        private let addition: String
        let count: Int
        private let rawEnd: Int
        private let localEnd: Int
        private var rawReachedEnd = false
        private var localReachedEnd = false

        init?(context: DraftContext, addition: String, value: String, target: CFRange) {
            let end = context.start + addition.utf16.count
            guard context.beganOnSingleLine, addition.contains("\n"), addition.last?.isLetter == true,
                  context.matches(addition, value: value), let lines = Paragraphs(value), lines.count > 1,
                  end > lines.lastStart, target.length == 0, target.location == end - (lines.count - 1),
                  lines.physical(CFRange(location: end - 1, length: 0)) != nil else { return nil }
            self.context = context
            self.addition = addition
            count = lines.count
            rawEnd = target.location
            localEnd = end - lines.lastStart
        }

        mutating func observe(before: (value: String, raw: CFRange), local: CFRange,
                              after: (value: String, raw: CFRange)) -> Bool? {
            guard context.matches(addition, value: before.value),
                  before.value.utf16.elementsEqual(after.value.utf16),
                  before.raw.length == 0, after.raw.length == 0, local.length == 0,
                  before.raw.location >= rawEnd - (rawReachedEnd ? 0 : 1),
                  before.raw.location <= after.raw.location, after.raw.location <= rawEnd,
                  local.location >= localEnd - (localReachedEnd ? 0 : 1), local.location <= localEnd else { return nil }
            rawReachedEnd = after.raw.location == rawEnd
            localReachedEnd = local.location == localEnd
            // If the field changed during this read, require another whole
            // snapshot with both coordinates stable at the destination.
            return before.raw.location == rawEnd && localReachedEnd
        }
    }

    private func confirmAdjustment(_ adjustment: inout CaretAdjustment) -> Bool? {
        let budget = ProjectionBudget()
        defer { AXUIElementSetMessagingTimeout(field, 0.12) }
        var n: CFIndex = 0
        guard budget.prepare(field), let before = webFieldSnapshot(), before.raw.length == 0,
              budget.prepare(field),
              AXUIElementGetAttributeValueCount(field, kAXChildrenAttribute as CFString, &n) == .success,
              n == adjustment.count, let local = paragraphSelection(n, inactiveEarlier: true, budget: budget),
              local.text.isEmpty, budget.prepare(field), let after = webFieldSnapshot(),
              budget.remaining() != nil, stillFocused, !Self.modifiersHeld else { return nil }
        return adjustment.observe(before: before, local: local.range, after: after)
    }

    @MainActor private func insert(_ text: String, inline: Bool, liveWebLine: Bool = false,
                                   sessionActive: @MainActor () -> Bool) async -> Bool {
        let range = initialSelection
        guard !text.isEmpty, sessionActive(), text.utf16.count <= Int.max - range.location else { return false }
        if liveWebLine {
            guard inline, webEditor, multilineWebEditor, range.length == 0 else { return false }
        }
        if webEditor && Self.modifiersHeld {
            // Do not wait with a fragment selected. The caller restores
            // only a selection still owned by this exact field.
            guard !inline || range.length == 0 else { return false }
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
        var adjustment: CaretAdjustment?
        // A paragraph and its child are updated in separate AX transactions.
        // Leave one frame before observing the result of a rich append.
        let settle = liveWebLine && !hasFlatTextStorage(confirmed: text)
        return await Self.deliverOnce(multilineWebCommit: multiline, settleParagraph: settle, sessionActive: sessionActive, send: {
            return webEditor ? sendWebText(text, at: range, liveWebLine: liveWebLine, sessionActive: sessionActive)
                : sendNativeText(text, at: range, inline: inline, sessionActive: sessionActive)
        }, confirm: {
            guard stillFocused else { return nil }
            if liveWebLine {
                if var pending = adjustment {
                    let result = confirmAdjustment(&pending)
                    adjustment = pending
                    return result
                }
                guard let snapshot = liveWebSnapshot() else { return nil }
                if let status = context?.confirmsWebAppend(text, value: snapshot.value, caret: snapshot.caret) {
                    return status
                }
                // A Chromium paragraph insert can leave the caret before
                // the final letter. Never re-send, select text or post keys.
                let end = range.location + text.utf16.count
                guard multiline, let context, context.matches(text, value: snapshot.value),
                      snapshot.caret.length == 0, snapshot.caret.location == end - 1,
                      text.last?.isLetter == true, let paragraphs = Paragraphs(snapshot.value),
                      lastParagraph(paragraphs.count, budget: ProjectionBudget()) != nil,
                      var physical = physicalRange(CFRange(location: end, length: 0)),
                      let pending = CaretAdjustment(context: context, addition: text, value: snapshot.value, target: physical),
                      let position = AXValueCreate(.cfRange, &physical),
                      let check = liveWebSnapshot(), check.value.utf16.elementsEqual(snapshot.value.utf16),
                      check.caret.location == end - 1, check.caret.length == 0,
                      stillFocused, !Self.modifiersHeld, sessionActive() else { return nil }
                let result = AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, position)
                guard result == .success else { return nil }
                adjustment = pending
                return false
            }
            // The final multiline commit will never be replaced. Chromium's
            // caret may exclude line breaks, so verify the entire field instead.
            if multiline, let context {
                let value = draftValue()
                if context.confirmsWebCommit(text, value: value) { return true }
                return multilineWebEditor && text.contains("\n\n") &&
                    confirmsSingleEmptyParagraph(text, context: context, value: value)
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
            // Growing transcripts usually append to an exact prefix. Check
            // its byte boundary once. A combining mark or joined emoji can
            // extend the last character and still needs the grapheme walk.
            if text.utf8.starts(with: previous.utf8),
               let end = text.utf8.index(text.startIndex, offsetBy: previous.utf8.count).samePosition(in: text) {
                old = previous.endIndex
                new = end
            } else {
                while old < previous.endIndex, new < text.endIndex {
                    let a = previous.index(after: old), b = text.index(after: new)
                    guard previous[old..<a].utf16.elementsEqual(text[new..<b].utf16) else { break }
                    old = a
                    new = b
                }
            }
            // Chromium omits LF from physical ranges. When retracting a
            // break, include the preceding grapheme on both sides of the
            // edit so the selection starts inside the previous paragraph.
            let removesBreak = web && old < previous.endIndex && previous[old] == "\n"
            // Shortening needs a nonempty replacement. An inserted web
            // break also needs a leading printable character in the same event.
            let needsLeadingText = removesBreak || (multiline && (new == text.endIndex || text[new...].utf8.contains(10)))
            if removesBreak || new == text.endIndex, new > text.startIndex {
                previous.formIndex(before: &old)
                text.formIndex(before: &new)
            }
            while needsLeadingText, new > text.startIndex, text[new].isWhitespace {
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

    @MainActor private func selectDraft(_ draft: String, sessionActive: @MainActor () -> Bool) -> (Self, CFRange)? {
        guard let context else { return nil }
        let range = context.range(for: draft)
        guard var physical = physicalRange(range), !draft.isEmpty, let selection = AXValueCreate(.cfRange, &physical),
              ownsDraft(draft), stillFocused, !Self.modifiersHeld, sessionActive() else { return nil }
        let result = AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, selection)
        // A timed-out selection request may still take effect. On the web
        // path we can wait for the exact range and text without setting it again.
        guard result == .success || (webEditor && result == .cannotComplete) else { return nil }
        return (Self(pid: pid, field: field, initialSelection: range, selectedText: draft,
                     webEditor: webEditor, multilineWebEditor: multilineWebEditor, context: context), physical)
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
        // A ready cross-paragraph selection already passed the same
        // context, logical range and exact fragment checks as a single
        // line. Do not hold it on screen for a mandatory extra frame.
        for offset in offsets {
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
        case confirmed, skippedForModifiers, skippedForSelection, stoppedBeforeWrite, interrupted
    }

    @MainActor static func attemptPreview(
        modifiersHeld: () -> Bool, sessionActive: @MainActor () -> Bool, ownsDraft: () -> Bool,
        shouldStart: @MainActor () -> Bool = { true },
        sleep: @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(30)) },
        write: @MainActor () async -> PreviewResult
    ) async -> PreviewResult {
        for _ in 0..<20 {
            guard shouldStart() else { return .stoppedBeforeWrite }
            guard modifiersHeld() else { break }
            guard !Task.isCancelled, sessionActive() else { return .interrupted }
            do { try await sleep() } catch { return .interrupted }
        }
        // Stop may arrive during the last modifier wait. Once work has
        // been dispatched, keep its independent confirmation path intact.
        guard shouldStart() else { return .stoppedBeforeWrite }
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
                                  shouldStart: @MainActor () -> Bool = { true },
                                  sessionActive: @MainActor () -> Bool) async -> PreviewResult {
        guard let context, !text.isEmpty,
              !webEditor || Self.safeWebInput(text) || Self.safeWebCommit(text) else { return .interrupted }
        let liveWebLine = webEditor && !allowSelection && text.utf8.contains(10)
        // Share only the immutable preflight sample. Posting and confirming
        // each require an independent, fresh read of the field and children.
        var preflight: (value: String, caret: CFRange)?
        return await Self.attemptPreview(modifiersHeld: { Self.modifiersHeld }, sessionActive: sessionActive, ownsDraft: {
            guard liveWebLine else { return ownsDraft(previous) }
            guard stillFocused else { return false }
            guard let sample = webFieldSnapshot() else { return ownsDraft(previous) }
            guard let caret = projected(sample.raw, in: sample.value) else { return false }
            preflight = (sample.value, caret)
            return context.owns(previous, value: sample.value, caret: caret)
        }, shouldStart: shouldStart) {
            if liveWebLine && preflight == nil { return .skippedForSelection }
            if previous.utf16.elementsEqual(text.utf16) { return sessionActive() ? .confirmed : .interrupted }
            guard let edit = DraftEdit(context: context, previous: previous, text: text,
                                       value: preflight?.value ?? draftValue(), web: webEditor) else { return .interrupted }
            // Even an apparent append can require full replacement if the
            // shifted context is too long or would split a grapheme.
            if !allowSelection && !edit.removed.isEmpty { return .skippedForSelection }
            if liveWebLine && edit.inserted.utf8.contains(10) &&
                (edit.inserted.contains("\n\n") || (!hasFlatTextStorage(confirmed: previous) &&
                    (!canAppendParagraph(previous) || !Self.richPreview(text).utf16.elementsEqual(text.utf16)))) {
                return .skippedForSelection
            }
            if liveWebLine, let refusal = edit.liveWebRefusal(snapshot: preflight) {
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
        guard sessionActive(), let (target, physical) = anchor.selectDraft(edit.removed, sessionActive: sessionActive) else { return false }
        if webEditor {
            return await Self.replaceWebDraftOnce(expected: range, draft: edit.removed,
                                                 multilineWebCommit: edit.inserted.utf8.contains(10),
                                                 sessionActive: sessionActive, observe: {
                guard target.stillFocused else { return nil }
                let expected = target.initialSelection
                let range: CFRange
                if previous.utf8.contains(10), let sample = target.webFieldSnapshot() {
                    guard context.matches(previous, value: sample.value) else { return nil }
                    // Chromium can update the children before the field.
                    // While the field still shows the exact old caret, poll
                    // without projecting it through the new child selection.
                    if sample.raw.length == 0, sample.raw.location == physical.location + physical.length {
                        return DraftSelection(range: CFRange(location: expected.location + expected.length, length: 0),
                                              fragment: nil)
                    }
                    guard sample.raw.location == physical.location, sample.raw.length == physical.length,
                          let current = target.projected(sample.raw, in: sample.value) else { return nil }
                    range = current
                } else {
                    guard context.matches(previous, value: draftValue()),
                          let current = target.logicalSelection() else { return nil }
                    range = current
                }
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
        guard sessionActive(), stillFocused,
              var caret = physicalRange(CFRange(location: initialSelection.location + initialSelection.length, length: 0)),
              unchanged(initialSelection), stillFocused, sessionActive() else { return }
        if let value = AXValueCreate(.cfRange, &caret) {
            AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value)
        }
    }
}
