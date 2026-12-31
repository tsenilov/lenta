import AppKit

extension DictationDestination {
    // Chromium can omit the empty middle paragraph from the field's
    // AXValue. This evidence is only for the outcome of a final write.
    // It must never authorize selection, a live append or another write.
    struct SingleEmptyParagraph {
        struct Node {
            let role: String
            let value: String
            let caret: CFRange
            // nil means AX explicitly returned noValue for AXSelectedText.
            let selected: String?
            let children: [Node]

            func matches(role: String, value: String, activeAt offset: Int?) -> Bool {
                self.role == role && self.value.utf16.elementsEqual(value.utf16)
                    && caret.length == 0 && caret.location == (offset ?? 0)
                    && (offset == nil ? selected == nil : selected == "")
            }
        }

        private let first: String
        private let last: String
        private let local: Int

        init?(_ text: String, context: DraftContext, value: String?) {
            guard context.beganOnSingleLine, let value, text.contains("\n\n"),
                  DictationDestination.safeWebCommit(text),
                  value.utf16.count == context.originalLength + text.utf16.count - 1,
                  !value.contains(where: { $0.isNewline && $0 != "\n" }) else { return nil }
            let sent = text.components(separatedBy: "\n")
            let rows = value.components(separatedBy: "\n")
            guard sent.count == 3, !sent[0].isEmpty, sent[1].isEmpty, !sent[2].isEmpty,
                  rows.count == 2, rows[0].utf16.count == context.start + sent[0].utf16.count,
                  context.matches(text, value: rows[0] + "\n\n" + rows[1]) else { return nil }

            // In this encoding the last paragraph's caret trails the end
            // of the sent text by two UTF-16 units. Require this precise
            // position in both the group and its leaf, before the old suffix.
            let offset = sent[2].utf16.count - 2
            guard offset > 0, DictationDestination.replacing(CFRange(location: offset, length: 0),
                                                             in: rows[1], with: "") != nil else { return nil }
            first = rows[0]
            last = rows[1]
            local = offset
        }

        func matches(_ groups: [Node], raw: CFRange) -> Bool {
            guard raw.length == 0, raw.location == first.utf16.count + 1 + local,
                  groups.count == 3, groups[0].children.count == 1, groups[1].children.isEmpty,
                  groups[2].children.count == 1,
                  groups[0].matches(role: kAXGroupRole, value: "", activeAt: nil),
                  groups[1].matches(role: kAXGroupRole, value: "", activeAt: nil),
                  groups[2].matches(role: kAXGroupRole, value: "", activeAt: local) else { return false }
            let left = groups[0].children[0], right = groups[2].children[0]
            return left.children.isEmpty && right.children.isEmpty
                && left.matches(role: kAXStaticTextRole, value: first, activeAt: nil)
                && right.matches(role: kAXStaticTextRole, value: last, activeAt: local)
        }
    }

    // Only descend from a direct paragraph to a single static text leaf.
    // Reject unsupported or unreadable attributes, including missing children.
    private static func commitNode(_ element: AXUIElement, role: String,
                                   budget: ProjectionBudget) -> SingleEmptyParagraph.Node? {
        guard budget.prepare(element), read(element, kAXRoleAttribute) as? String == role,
              budget.prepare(element), let value = read(element, kAXValueAttribute) as? String,
              budget.prepare(element), let caret = selection(of: element), caret.length == 0,
              budget.prepare(element) else { return nil }
        var fragment: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &fragment)
        guard status == .noValue || (status == .success && fragment as? String == ""),
              budget.prepare(element), let children = read(element, kAXChildrenAttribute) as? [AXUIElement],
              children.count <= 1 else { return nil }
        var nodes: [SingleEmptyParagraph.Node] = []
        if let child = children.first {
            guard role == kAXGroupRole,
                  let leaf = commitNode(child, role: kAXStaticTextRole, budget: budget) else { return nil }
            nodes.append(leaf)
        }
        return .init(role: role, value: value, caret: caret,
                     selected: status == .noValue ? nil : "", children: nodes)
    }

    @MainActor func confirmsSingleEmptyParagraph(_ text: String, context: DraftContext, value: String?) -> Bool {
        guard webEditor, let value, let expected = SingleEmptyParagraph(text, context: context, value: value),
              stillFocused else { return false }
        let budget = ProjectionBudget()
        defer { AXUIElementSetMessagingTimeout(field, 0.12) }
        guard budget.prepare(field), let before = webFieldSnapshot(), before.raw.length == 0,
              before.value.utf16.elementsEqual(value.utf16),
              budget.prepare(field), Self.read(field, kAXSelectedTextAttribute) as? String == "",
              budget.prepare(field), let groups = Self.read(field, kAXChildrenAttribute) as? [AXUIElement],
              groups.count == 3 else { return false }
        var nodes: [SingleEmptyParagraph.Node] = []
        for group in groups {
            guard let node = Self.commitNode(group, role: kAXGroupRole, budget: budget) else { return false }
            nodes.append(node)
        }
        return expected.matches(nodes, raw: before.raw) && budget.prepare(field)
            && Self.sameWebSnapshot(value: value, raw: before.raw, current: webFieldSnapshot())
            && budget.remaining() != nil && stillFocused
    }
}
