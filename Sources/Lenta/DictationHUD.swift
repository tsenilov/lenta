import AppKit
import SwiftUI

@MainActor final class DictationHUD {
    enum Phase {
        case recording, processing, message
    }

    private var panel: NSPanel?

    func close() {
        panel?.close()
        panel?.contentViewController = nil
        panel = nil
    }

    func show(phase: Phase = .message, field: AXUIElement?, label: String) {
        let badge = DictationBadge(phase: phase, label: label)
        // Recording and processing share a fixed-size badge. Reuse its
        // host and last confirmed location without asking a busy editor for
        // geometry again at stop. Losing the recipient resets the position.
        if phase != .message, let panel,
           let host = panel.contentViewController as? NSHostingController<DictationBadge>,
           host.rootView.phase != .message {
            host.rootView = badge
            if field == nil {
                let frame = indicatorFrame(field: nil, size: panel.frame.size)
                if panel.frame != frame { panel.setFrame(frame, display: true) }
            }
            return
        }
        let content = NSHostingController(rootView: badge)
        let size = content.sizeThatFits(in: DictationBadge.maximumSize)
        let frame: CGRect
        if phase != .message {
            frame = indicatorFrame(field: field, size: size)
        } else {
            guard let primary = NSScreen.screens.first else { close(); return }
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? primary
            frame = Self.position(size: size, caret: nil, pointer: pointer, visible: screen.visibleFrame)
        }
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

    // Move on confirmed changes only. Do not poll AX on a display timer.
    func follow(_ field: AXUIElement) {
        guard let panel, let host = panel.contentViewController as? NSHostingController<DictationBadge>,
              host.rootView.phase == .recording else { return }
        let frame = indicatorFrame(field: field, size: panel.frame.size)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func indicatorFrame(field: AXUIElement?, size: CGSize) -> CGRect {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return CGRect(origin: .zero, size: size) }
        let height = primary.frame.height
        let caret = field.flatMap(Self.bounds).map { Self.convert($0, primaryHeight: height) }
        let control = field.flatMap(Self.fieldBounds).map { Self.convert($0, primaryHeight: height) }
        let aligned = caret.flatMap { rect -> CGRect? in
            guard let control else { return rect }
            return control.insetBy(dx: -2, dy: -2).contains(CGPoint(x: rect.midX, y: rect.midY)) ? rect : nil
        }
        let selected = [aligned, control].compactMap { $0 }.lazy.compactMap { rect in
            screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }
        }.first
        let visible = (selected ?? NSScreen.main ?? primary).visibleFrame
        return Self.indicatorPosition(size: size, caret: aligned, control: control, visible: visible)
    }

    static func indicatorPosition(size: CGSize, caret: CGRect?, control: CGRect?, visible: CGRect) -> CGRect {
        let area = visible.insetBy(dx: 2, dy: 2)
        let box = control?.intersection(area)
        let field = box.flatMap { $0.width >= size.width && $0.height >= size.height ? $0 : nil }
        let valid = caret.flatMap { rect -> CGRect? in
            guard rect.height > 0, rect.height <= 120, rect.width <= 8,
                  area.contains(CGPoint(x: rect.midX, y: rect.midY)) else { return nil }
            return rect
        }
        let region = field ?? area
        var x: CGFloat
        var y: CGFloat
        if let valid, field == nil || region.insetBy(dx: -2, dy: -2).contains(CGPoint(x: valid.midX, y: valid.midY)) {
            x = valid.midX - size.width / 2
            y = valid.minY - size.height - 2
            if y < region.minY {
                if valid.maxX + 4 + size.width <= region.maxX {
                    x = valid.maxX + 4
                    y = valid.midY - size.height / 2
                } else if valid.maxY + 2 + size.height <= region.maxY {
                    y = valid.maxY + 2
                } else {
                    x = valid.minX - size.width - 4
                    y = valid.midY - size.height / 2
                }
            }
        } else if let box, !box.isEmpty {
            x = box.maxX - size.width - 4
            y = box.minY + 3
        } else {
            // No text geometry, e.g. after switching apps. Use a fixed
            // recording indicator below the menu bar, never the mouse.
            x = area.midX - size.width / 2
            y = area.maxY - size.height - 4
        }
        return CGRect(x: max(region.minX, min(x.rounded(), region.maxX - size.width)),
                      y: max(region.minY, min(y.rounded(), region.maxY - size.height)),
                      width: size.width, height: size.height)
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

    private static func fieldBounds(_ field: AXUIElement) -> CGRect? {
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
              size.height > 0, size.height.isFinite else { return nil }
        return CGRect(origin: origin, size: size)
    }

    // AX uses the top left of the primary display for every monitor.
    static func convert(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func position(size: CGSize, caret: CGRect?, pointer: CGPoint, visible: CGRect) -> CGRect {
        let area = visible.insetBy(dx: 8, dy: 8)
        let width = min(ceil(size.width), area.width)
        let height = min(ceil(size.height), area.height)
        let x = (caret?.midX ?? pointer.x) - width / 2
        let anchor = caret ?? CGRect(origin: pointer, size: .zero).insetBy(dx: -12, dy: -12)
        let fitsBelow = anchor.minY - height - 6 >= area.minY
        let y = fitsBelow ? anchor.minY - height - 6 : anchor.maxY + 6
        return CGRect(x: max(area.minX, min(x.rounded(), area.maxX - width)),
                      y: max(area.minY, min(y.rounded(), area.maxY - height)), width: width, height: height)
    }
}

struct DictationBadge: View {
    static let maximumSize = CGSize(width: 320, height: 80)

    let phase: DictationHUD.Phase
    let label: String

    var body: some View {
        Group {
            switch phase {
            case .recording, .processing:
                indicator
            case .message:
                message
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
    }

    private var indicator: some View {
        ZStack {
            Circle().fill(Color(nsColor: .controlAccentColor))
            if phase == .recording {
                Image(nsImage: LentaBrand.image)
                    .renderingMode(.template).resizable().scaledToFit()
                    .foregroundStyle(.white).frame(width: 14, height: 14)
            } else {
                ProgressView().controlSize(.mini).environment(\.colorScheme, .dark)
            }
        }
        .frame(width: 20, height: 20)
        .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
    }

    private var message: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return HStack(spacing: 7) {
            BrandMark(size: 20)
            Text(verbatim: label)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.16), lineWidth: 0.75))
    }
}
