import AppKit
import CoreText
import SwiftUI

@MainActor final class DictationHUD {
    private var panel: NSPanel?
    private var previewFrame = CGRect.zero
    private var content: NSHostingController<DictationBadge>? {
        panel?.contentViewController as? NSHostingController<DictationBadge>
    }

    func close() {
        panel?.close()
        panel?.contentViewController = nil
        panel = nil
    }

    func updateTranscript(_ text: String) {
        guard let panel, let content, content.rootView.recording else { return }
        let lines = DictationBadge.lastLines(text, width: previewFrame.width)
        guard lines != (content.rootView.lines ?? []) else { return }
        let expanding = content.rootView.lines == nil
        content.rootView.lines = lines
        if expanding { panel.setFrame(previewFrame, display: true) }
    }

    func show(recording: Bool, field: AXUIElement?, label: String) {
        var badge = DictationBadge(recording: recording, label: label)
        if badge.processing, let content, content.rootView.lines != nil {
            badge.lines = content.rootView.lines
            content.rootView = badge
            return
        }

        let screens = NSScreen.screens
        guard let primary = screens.first else { close(); return }
        let pointer = NSEvent.mouseLocation
        let fallback = screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? primary
        let caret = field.flatMap(Self.bounds).map { Self.convert($0, primaryHeight: primary.frame.height) }
        let control = field.flatMap(Self.smallFieldBounds).map { Self.convert($0, primaryHeight: primary.frame.height) }
        let anchor = Self.anchor(caret: caret, control: control)
        let screen = anchor.flatMap { rect in
            screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }
        }
        let visible = (screen ?? fallback).visibleFrame
        let content = NSHostingController(rootView: badge)
        let target = screen == nil ? nil : anchor
        previewFrame = Self.position(size: DictationBadge.previewSize, caret: target,
                                     pointer: pointer, visible: visible)
        let initialSize = content.sizeThatFits(in: previewFrame.size)
        let frame = Self.position(size: initialSize, caret: target, pointer: pointer, visible: visible,
                                  reservedHeight: recording ? previewFrame.height : 0)
        content.sizingOptions = []
        let hud = panel ?? NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        hud.isReleasedWhenClosed = false
        hud.isRestorable = false
        hud.sharingType = .none
        hud.isExcludedFromWindowsMenu = true
        hud.level = .floating
        hud.hidesOnDeactivate = false
        hud.ignoresMouseEvents = true
        hud.isOpaque = false
        hud.backgroundColor = .clear
        hud.hasShadow = true
        hud.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hud.contentViewController = content
        hud.setFrame(frame, display: true)
        panel = hud
        hud.orderFrontRegardless()
    }

    private static func bounds(_ field: AXUIElement) -> CGRect? {
        // Ask only for geometry at the selection start, never for the selected text.
        var selection: CFTypeRef?
        var range = CFRange()
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &selection) == .success,
              let selection, CFGetTypeID(selection) == AXValueGetTypeID(),
              AXValueGetValue(selection as! AXValue, .cfRange, &range), range.location >= 0 else { return nil }
        range.length = 0
        var value: CFTypeRef?
        var rect = CGRect.zero
        guard let anchor = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(field, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                        anchor, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgRect, &rect),
              rect.size.height > 0, rect.size.width >= 0, rect.midX.isFinite, rect.midY.isFinite else { return nil }
        return rect
    }

    private static func smallFieldBounds(_ field: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, dimensions: CFTypeRef?
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXUIElementCopyAttributeValue(field, kAXPositionAttribute as CFString, &position) == .success,
              let position, CFGetTypeID(position) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXUIElementCopyAttributeValue(field, kAXSizeAttribute as CFString, &dimensions) == .success,
              let dimensions, CFGetTypeID(dimensions) == AXValueGetTypeID(),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size),
              origin.x.isFinite, origin.y.isFinite, size.width > 0, size.width.isFinite,
              size.height > 0, size.height <= 100 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    // AX uses the top left of the primary display for every monitor.
    static func convert(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    // Keep the horizontal anchor at the caret but clear the whole input, when known.
    static func anchor(caret: CGRect?, control: CGRect?) -> CGRect? {
        guard var caret else { return control }
        if let control, control.insetBy(dx: -1, dy: -1).contains(CGPoint(x: caret.midX, y: caret.midY)) {
            caret.origin.y = control.minY
            caret.size.height = control.height
        }
        return caret
    }

    static func position(size: CGSize, caret: CGRect?, pointer: CGPoint, visible: CGRect,
                         reservedHeight: CGFloat = 0) -> CGRect {
        let area = visible.insetBy(dx: 8, dy: 8)
        let width = min(ceil(size.width), area.width)
        let height = min(ceil(size.height), area.height)
        let x = (caret?.midX ?? pointer.x) - width / 2
        let anchor = caret ?? CGRect(origin: pointer, size: .zero).insetBy(dx: -12, dy: -12)
        // Choose the side once, before the first words arrive.
        let fitsBelow = anchor.minY - max(height, reservedHeight) - 6 >= area.minY
        let y = fitsBelow ? anchor.minY - height - 6 : anchor.maxY + 6
        return CGRect(x: max(area.minX, min(x.rounded(), area.maxX - width)),
                      y: max(area.minY, min(y.rounded(), area.maxY - height)), width: width, height: height)
    }
}

struct DictationBadge: View {
    static let previewSize = CGSize(width: 320, height: 80)
    private static let inset: CGFloat = 12
    private static let font = NSFont.systemFont(ofSize: 14)
    private static let shortcut = " · Esc"

    let recording: Bool
    let label: String
    // nil before the first word. A withdrawn hypothesis clears the text without resizing.
    var lines: [String]?
    var processing: Bool { !recording && label.hasSuffix(Self.shortcut) }
    private var title: String {
        label.hasSuffix(Self.shortcut) ? String(label.dropLast(Self.shortcut.count)) : label
    }

    // Break from the start so the first line stays put as new words arrive.
    // Core Text handles scripts without spaces and composed characters.
    static func lastLines(_ text: String, width: CGFloat) -> [String] {
        let phrase = text.suffix(2048).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let source = NSAttributedString(string: phrase, attributes: [.font: font])
        let typesetter = CTTypesetterCreateWithAttributedString(source)
        let available = max(1, width - 2 * inset - 2)
        var start = 0
        var ranges: [NSRange] = []
        while start < source.length {
            let length = CTTypesetterSuggestLineBreak(typesetter, start, available)
            guard length > 0 else { break }
            ranges.append(NSRange(location: start, length: length))
            start += length
        }
        return ranges.suffix(2).map {
            (phrase as NSString).substring(with: $0).trimmingCharacters(in: .whitespaces)
        }
    }

    var body: some View {
        let expanded = lines != nil
        let shape = RoundedRectangle(cornerRadius: expanded ? 16 : 18, style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                BrandMark(size: 20)
                Text(verbatim: title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(expanded ? 0.78 : 1))
                    .lineLimit(recording || processing ? 1 : 3)
                    .fixedSize(horizontal: false, vertical: true)
                if expanded { Spacer(minLength: 0) }
                if recording {
                    Image(systemName: "waveform")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.orange)
                } else if processing {
                    ProgressView().controlSize(.small).frame(width: 16, height: 16)
                }
                if recording || processing {
                    Text(verbatim: "Esc")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 6).frame(height: 19)
                        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            if let lines {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { i in
                        Text(verbatim: lines[i])
                            .font(Font(Self.font))
                            .lineLimit(1).truncationMode(.head)
                            .frame(height: 19)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .topLeading)
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.vertical, expanded ? 9 : 8)
        .background(Color(nsColor: .windowBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.16), lineWidth: 0.75))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: lines?.joined(separator: " ") ?? ""))
    }
}
