import AppKit
import SwiftUI

@MainActor final class DictationHUD {
    private var panel: NSPanel?

    func close() {
        panel?.close()
        panel = nil
    }

    func show(recording: Bool, field: AXUIElement?, label: String) {
        guard let primary = NSScreen.screens.first else { close(); return }
        let pointer = NSEvent.mouseLocation
        let fallback = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? primary
        let caret = field.flatMap { Self.bounds($0) ?? Self.smallFieldBounds($0) }.map { Self.convert($0, primaryHeight: primary.frame.height) }
        let screen = caret.flatMap { rect in
            NSScreen.screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }
        }
        let visible = (screen ?? fallback).visibleFrame
        let content = NSHostingView(rootView: DictationBadge(recording: recording, label: label))
        let frame = Self.position(size: content.fittingSize, caret: screen == nil ? nil : caret, pointer: pointer, visible: visible)
        let hud = panel ?? NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        hud.isReleasedWhenClosed = false
        hud.level = .floating
        hud.hidesOnDeactivate = false
        hud.ignoresMouseEvents = true
        hud.isOpaque = false
        hud.backgroundColor = .clear
        hud.hasShadow = true
        hud.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hud.contentView = content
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
              size.width > 0, size.width <= 800, size.height > 0, size.height <= 100 else { return nil }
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
        let below = anchor.minY - height - 6
        let y = below >= area.minY ? below : anchor.maxY + 6
        return CGRect(x: max(area.minX, min(x.rounded(), area.maxX - width)),
                      y: max(area.minY, min(y.rounded(), area.maxY - height)), width: width, height: height)
    }
}

private struct DictationBadge: View {
    let recording: Bool
    let label: String

    var body: some View {
        HStack(spacing: 7) {
            BrandMark(size: 21)
            if recording {
                Image(systemName: "waveform").font(.system(size: 15, weight: .medium))
                Text(verbatim: "Esc")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 5).frame(height: 18)
                    .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 5))
            } else if label.hasSuffix(" · Esc") {
                ProgressView().controlSize(.small).frame(width: 16, height: 16)
            } else {
                Text(verbatim: label).font(.system(size: 12, weight: .medium))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
        .lineLimit(1)
        .padding(.leading, 7).padding(.trailing, 11).frame(height: 34)
        .foregroundStyle(.white)
        .background(Color(white: 0.13), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
        .environment(\.colorScheme, .dark)
    }
}
