import AppKit
import SwiftUI

/// Style only the enclosing SwiftUI scroll view, preserving native hit testing,
/// accessibility, wheel handling and ScrollViewReader/card drag behavior.
struct ThinScrollbars: NSViewRepresentable {
    var horizontalWheel = false
    var identifier: String? = nil
    func makeNSView(context: Context) -> ScrollbarStyleAnchor {
        let view = ScrollbarStyleAnchor(); view.horizontalWheel = horizontalWheel; view.scrollIdentifier = identifier; return view
    }
    func updateNSView(_ view: ScrollbarStyleAnchor, context: Context) { view.horizontalWheel = horizontalWheel; view.scrollIdentifier = identifier; view.applyStyle() }
}
final class ScrollbarStyleAnchor: NSView {
    var horizontalWheel = false
    var scrollIdentifier: String?
    private var wheelMonitor: Any?
    private var stylePending = false
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); configureWheelMonitor(); applyStyle() }
    override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); applyStyle() }
    deinit { if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) } }
    private func configureWheelMonitor() {
        if horizontalWheel && window != nil {
            guard wheelMonitor == nil else { return }
            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching:.scrollWheel) { [weak self] event in
                guard let self, self.horizontalWheel, let scroll = self.enclosingScrollView,
                      event.window === scroll.window,
                      scroll.contentView.bounds.contains(scroll.contentView.convert(event.locationInWindow,from:nil)),
                      Self.scrollWheelHorizontally(event,in:scroll) else { return event }
                return nil
            }
        } else if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor); self.wheelMonitor = nil }
    }
    /// Only discrete mouse-wheel input (or our own smoothed wheel frames) is
    /// remapped, only inside the card viewport. Trackpad axes remain native.
    @discardableResult static func scrollWheelHorizontally(_ event:NSEvent, in scroll:NSScrollView) -> Bool {
        let ownSmoothWheel = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == MouseScrollController.marker
        guard event.type == .scrollWheel, (!event.hasPreciseScrollingDeltas || ownSmoothWheel),
              event.phase.isEmpty, event.momentumPhase.isEmpty,
              event.modifierFlags.intersection([.command,.control]).isEmpty,
              event.scrollingDeltaX == 0, event.scrollingDeltaY.isFinite, event.scrollingDeltaY != 0,
              let document = scroll.documentView, document.bounds.width > scroll.contentView.bounds.width else { return false }
        let clip = scroll.contentView
        var proposed = clip.bounds
        proposed.origin.x -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 18)
        clip.scroll(to:clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip); scroll.flashScrollers()
        return true
    }
    func applyStyle() {
        configureWheelMonitor()
        guard !stylePending else { return }
        stylePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stylePending = false
            guard let scroll = self.enclosingScrollView else { return }
            // Native overlay scrollers retain macOS hover, dragging, appearance
            // and accessibility behavior without drawing an opaque custom track.
            scroll.drawsBackground = false
            scroll.contentView.drawsBackground = false
            scroll.scrollerStyle = .overlay
            scroll.verticalScroller?.controlSize = .small
            scroll.horizontalScroller?.controlSize = .small
            if let identifier = self.scrollIdentifier {
                scroll.identifier = NSUserInterfaceItemIdentifier(identifier)
            }
            scroll.autohidesScrollers = true
        }
    }
}
