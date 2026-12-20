import AppKit
import SwiftUI

struct PanelResizeHandle: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> ResizeEdge { let view = ResizeEdge(); view.model = model; return view }
    func updateNSView(_ view: ResizeEdge, context: Context) { view.model = model }
}
final class ResizeEdge: NSView {
    weak var model: AppModel?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }
    override func mouseDown(with event: NSEvent) {
        guard let window, let screen = window.screen, let model else { return }
        let start = NSEvent.mouseLocation, initial = window.frame, available = screen.visibleFrame.height
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            let height = min(available * 0.5, max(available * 0.25, initial.height + NSEvent.mouseLocation.y - start.y))
            window.setFrame(NSRect(x: initial.minX, y: initial.minY, width: initial.width, height: height), display: true)
        }
        let percent = window.frame.height / available * 100
        model.panelPercent = percent
    }
}
