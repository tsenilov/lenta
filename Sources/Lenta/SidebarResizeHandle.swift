import AppKit
import SwiftUI

struct SidebarResizeHandle: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> SidebarResizeEdge { let view = SidebarResizeEdge(); view.model = model; return view }
    func updateNSView(_ view: SidebarResizeEdge, context: Context) { view.model = model }
}
final class SidebarResizeEdge: NSView {
    weak var model: AppModel?
    private var dragStart: (x: CGFloat, width: Double)?
    override func resetCursorRects() { addCursorRect(bounds,cursor:.resizeLeftRight) }
    override func mouseDown(with event: NSEvent) {
        dragStart = nil
        guard let model else { return }
        if event.clickCount == 2 { model.setSidebarWidth(216); return }
        dragStart = (NSEvent.mouseLocation.x, model.sidebarWidth)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let dragStart else { return }
        let delta = Double(NSEvent.mouseLocation.x - dragStart.x)
        model?.setSidebarWidth(dragStart.width + delta, persist: false)
    }
    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        if let model { model.setSidebarWidth(model.sidebarWidth) }
    }
}
