import AppKit
import SwiftUI
import UniformTypeIdentifiers
import LentaCore

extension UTType {
    static let lentaClipReference = UTType(exportedAs: "org.lenta.clip-reference", conformingTo: .data)
}

struct ClipReference: Codable {
    let id: UUID
    @MainActor static var localDragIDs: [UUID] = []
    static let pasteboardType = NSPasteboard.PasteboardType(UTType.lentaClipReference.identifier)
    private static let prefix = "org.lenta.clip-reference:"
    private static let referenceLimit = 256
    var itemProvider: NSItemProvider {
        let provider = NSItemProvider(object: (Self.prefix + id.uuidString) as NSString)
        let bytes = try! JSONEncoder().encode(self)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.lentaClipReference.identifier, visibility: .all) { completion in
            completion(bytes, nil); return nil
        }
        return provider
    }
    @MainActor func itemProvider(content: ClipContent?) -> NSItemProvider {
        Self.localDragIDs = [id]
        guard let content else { return itemProvider }
        return ClipboardTransfer.provider(self, content: content)
    }
    @MainActor static func read(_ sender: any NSDraggingInfo) -> [UUID] {
        let decoded = read(sender.draggingPasteboard)
        if !decoded.isEmpty { return decoded }
        // AppKit's SwiftUI bridge advertises custom data but may not supply it
        // synchronously to a native destination. Never put the ID in public text.
        // draggingSource is non-nil only for a drag from this application.
        guard sender.draggingSource != nil,
              sender.draggingPasteboard.types?.contains(pasteboardType) == true,
              !localDragIDs.isEmpty else { return [] }
        return localDragIDs
    }
    static func read(_ pasteboard: NSPasteboard) -> [UUID] {
        read(items: pasteboard.pasteboardItems ?? [])
    }
    static func read(items: [NSPasteboardItem]) -> [UUID] {
        var result:[UUID] = [], seen = Set<UUID>()
        for item in items.prefix(referenceLimit) {
            var ids:[UUID] = []
            if let data = item.data(forType: pasteboardType), data.count <= 65536 {
                if let references = try? JSONDecoder().decode([Self].self,from:data) { ids = references.prefix(referenceLimit).map(\.id) }
                else if let reference = try? JSONDecoder().decode(Self.self,from:data) { ids = [reference.id] }
            } else if let text = item.string(forType:.string), text.hasPrefix(prefix), let id = UUID(uuidString:String(text.dropFirst(prefix.count))) { ids = [id] }
            for id in ids where seen.insert(id).inserted {
                result.append(id)
                if result.count == referenceLimit { return result }
            }
        }
        return result
    }
}

/// Native destination also works in a nonactivating NSPanel. It does not rely on a SwiftUI
/// Button accepting a custom Transferable drop. Both drag source and destination carry IDs only.
class ClipDropView: NSView, NSDraggingSource {
    static var dragTrace: ((String) -> Void)?
    var receive: ([UUID]) -> Bool = { _ in false }
    var canReceive: ([UUID]) -> Bool = { _ in true }
    var targeted: (Bool) -> Void = { _ in }
    var select: () -> Void = {}
    var collectionName: String?
    var collectionColor: NSColor = .controlAccentColor
    var collectionCount: Int?
    var receiveCollection: (String) -> Bool = { _ in false }
    var receivePositioned: (([UUID], Bool) -> Bool)?
    var receiveCollectionPositioned: ((String, Bool) -> Bool)?
    var insertionChanged: (Bool?) -> Void = { _ in }
    var horizontalInsertion = false
    private var insertionAfter = false
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([ClipReference.pasteboardType, .string])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func draggedCollection(_ pasteboard: NSPasteboard) -> String? {
        guard pasteboard.types?.contains(ClipReference.pasteboardType) != true,
              let text = pasteboard.string(forType: .string), text.hasPrefix("org.lenta.collection:") else { return nil }
        return String(text.dropFirst("org.lenta.collection:".count))
    }
    var sourceMask: NSDragOperation = .move
    var ignoreSourceModifiers = false
    var sourceMoved: ((NSPoint) -> Void)?
    var sourceEnded: ((NSPoint, NSDragOperation) -> Void)?
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { sourceMask }
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { ignoreSourceModifiers }
    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) { sourceMoved?(screenPoint) }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { sourceEnded?(screenPoint, operation) }
    override func rightMouseDown(with event: NSEvent) { select(); super.rightMouseDown(with: event) }
    override func menu(for event: NSEvent) -> NSMenu? { select(); return super.menu(for: event) }
    override func mouseDown(with event: NSEvent) {
        select()
        guard let collectionName, let window else { return }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { return }
            let start = event.locationInWindow, current = next.locationInWindow
            if hypot(current.x - start.x, current.y - start.y) < 4 { continue }
            let item = NSPasteboardItem(); item.setString("org.lenta.collection:" + collectionName, forType: .string)
            let dragging = NSDraggingItem(pasteboardWriter: item)
            dragging.setDraggingFrame(bounds, contents: collectionDragImage())
            beginDraggingSession(with: [dragging], event: next, source: self); return
        }
    }
    func collectionDragImage() -> NSImage {
        let size = NSSize(width: max(80, bounds.width), height: 30)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        let symbol = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [collectionColor]))
        symbol?.draw(in: NSRect(x: 11, y: 8, width: 16, height: 14))
        let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingMiddle
        let name = collectionName ?? ""
        (name as NSString).draw(in: NSRect(x: 36, y: 7, width: size.width - 65, height: 17), withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
        if let collectionCount {
            let text = "\(collectionCount)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor]
            text.draw(at: NSPoint(x: size.width - text.size(withAttributes: attrs).width - 12, y: 8), withAttributes: attrs)
        }
        image.unlockFocus(); return image
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Self.dragTrace?("entered: \(collectionName ?? "card") mask=\(sender.draggingSourceOperationMask.rawValue)")
        if let name = draggedCollection(sender.draggingPasteboard) {
            let valid = collectionName != nil && collectionName != name
            insertionAfter = convert(sender.draggingLocation, from: nil).y < bounds.midY
            insertionChanged(valid ? insertionAfter : nil)
            return valid ? .move : []
        }
        let ids = ClipReference.read(sender)
        let valid = !ids.isEmpty && canReceive(ids)
        Self.dragTrace?("references=\(ids.count) valid=\(valid)")
        if receivePositioned != nil {
            insertionAfter = convert(sender.draggingLocation, from: nil).x > bounds.midX
            insertionChanged(valid ? insertionAfter : nil)
        } else { targeted(valid) }
        guard valid else { return [] }
        // SwiftUI data providers may advertise copy only, even within the same app.
        // Accept that transport operation; the stable ID still performs a reorder.
        if receivePositioned != nil, sender.draggingSourceOperationMask.contains(.move) { return .move }
        return sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
    }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { targeted(false); insertionChanged(nil) }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { draggedCollection(sender.draggingPasteboard) != nil || !ClipReference.read(sender).isEmpty }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { accept(sender.draggingPasteboard, references: ClipReference.read(sender)) }
    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) { ClipReference.localDragIDs = [] }
    @discardableResult func accept(_ pasteboard: NSPasteboard, references: [UUID]? = nil) -> Bool {
        Self.dragTrace?("accepted: " + (collectionName ?? "card"))
        targeted(false); insertionChanged(nil)
        let ids = references ?? ClipReference.read(pasteboard)
        if ids.isEmpty, let name = draggedCollection(pasteboard) {
            return receiveCollectionPositioned?(name, insertionAfter) ?? receiveCollection(name)
        }
        return !ids.isEmpty && canReceive(ids) && (receivePositioned?(ids, insertionAfter) ?? receive(ids))
    }
}

private struct NativeClipDrop: NSViewRepresentable {
    let receive: ([UUID]) -> Bool
    let targeted: (Bool) -> Void
    let select: () -> Void
    let collectionName: String?
    let color: Color
    let count: Int?
    let receiveCollection: (String) -> Bool
    let insertionChanged: (Bool?) -> Void
    let receiveCollectionPositioned: (String, Bool) -> Bool
    func makeNSView(context: Context) -> ClipDropView { let view = ClipDropView(); configure(view); return view }
    func updateNSView(_ view: ClipDropView, context: Context) { configure(view) }
    private func configure(_ view: ClipDropView) { view.receive = receive; view.targeted = targeted; view.select = select; view.collectionName = collectionName; view.collectionColor = NSColor(color); view.collectionCount = count; view.receiveCollection = receiveCollection; view.insertionChanged = insertionChanged; view.receiveCollectionPositioned = receiveCollectionPositioned }
}

struct SidebarDestination: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: AppModel
    let title: String
    let icon: String
    let color: Color
    let count: Int?
    var sectionID: String? = nil
    var acceptsDrop = true
    var displayTitle: String? = nil
    var iconsOnly = false
    private var selectionKey: String { sectionID ?? title }
    @State private var targeted = false
    @State private var insertion: Bool?
    private var selectedSection: Bool { model.section == selectionKey && (selectionKey.hasPrefix("device:@smart/") ? model.activeRule != nil : !model.isGlobalSearch) }
    func select() { model.openSection(selectionKey) }
    var body: some View {
        Button(action: select) {
            HStack(spacing: 9) {
                Image(systemName: targeted ? "plus.circle.fill" : icon).foregroundStyle(color).frame(width: iconsOnly ? nil : 16)
                if !iconsOnly {
                    Text(displayTitle ?? title).font(.system(size: 12, weight: selectedSection ? .medium : .regular)).lineLimit(1).truncationMode(.tail).help(displayTitle ?? title)
                    Spacer()
                    if let count { Text("\(count)").font(.system(size: 10)).foregroundStyle(.secondary).fixedSize() }
                }
            }.padding(.horizontal, iconsOnly ? 0 : 12).frame(maxWidth: .infinity).frame(height: 30)
                .background(targeted ? color.opacity(0.18) : selectedSection ? Color.primary.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(targeted ? color : .clear, lineWidth: 1.5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(displayTitle ?? title)
            .accessibilityAddTraits(selectedSection ? .isSelected : [])
            .accessibilityIdentifier("lenta.sidebar." + selectionKey)
            .overlay {
                if acceptsDrop { NativeClipDrop(receive: { model.requestDrop($0, into: title) }, targeted: { targeted = $0 }, select: select, collectionName: model.collections.contains(title) ? title : nil, color: color, count: count, receiveCollection: { model.moveCollection($0, onto: title) }, insertionChanged: { insertion = $0 }, receiveCollectionPositioned: { model.moveCollection($0, adjacentTo: title, after: $1) }) }
            }
            .overlay(alignment: insertion == true ? .bottom : .top) {
                if insertion != nil { Capsule().fill(Color.accentColor).frame(height: 3).padding(.horizontal, 6).offset(y: insertion == true ? 2 : -2).allowsHitTesting(false) }
            }
            .padding(.top, insertion == false ? 5 : 0).padding(.bottom, insertion == true ? 5 : 0)
            .animation(ShelfMotion.insertion.animation(reduceMotion: reduceMotion), value: insertion)
            .help(iconsOnly || !acceptsDrop ? (displayTitle ?? title) : title == "Избранное" ? L10n.tr("Перетащите сюда карточку, чтобы добавить в избранное") : L10n.tr("Перетащите сюда карточку"))
    }
}

/// Hosted cards can keep their visual tree while the parent replaces its actions.
/// Each native target owns a separate coordinator for the lifetime of the view.
@MainActor final class CardButtonActions {
    var favorite: () -> Void = {}
    var preview: () -> Void = {}
}

/// The native destination is an ancestor of the hosted card, so its SwiftUI
/// gestures, star button and context menu keep receiving their normal events.
struct CardReorderTarget<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let enabled: Bool
    let target: UUID
    let receive: ([UUID]) -> Bool
    var receivePositioned: (([UUID], Bool) -> Bool)? = nil
    var cardWidth: CGFloat = 218
    var cardHeight: CGFloat? = nil
    var preview: () -> Void = {}
    var externalDrag: (() -> [NSPasteboardItem]?)? = nil
    var groupedDrag: () -> Bool = { false }
    var click: () -> Void = {}
    var favorite: () -> Void = {}
    @ViewBuilder let content: (CardButtonActions) -> Content
    @State private var insertion: Bool?
    var body: some View {
        NativeCardReorderTarget(enabled: enabled, target: target, receive: receive, receivePositioned: receivePositioned,
            insertionChanged: { insertion = $0 }, preview: preview, externalDrag: externalDrag, groupedDrag: groupedDrag, click: click, favorite: favorite, content: content)
            .frame(width: cardWidth, height: cardHeight).padding(.leading, insertion == false ? 10 : 0).padding(.trailing, insertion == true ? 10 : 0)
            .overlay(alignment: insertion == true ? .trailing : .leading) {
                if insertion != nil {
                    Capsule().fill(Color.accentColor).frame(width: 3).padding(.vertical, 8).padding(.horizontal, 3).allowsHitTesting(false)
                }
            }.animation(ShelfMotion.insertion.animation(reduceMotion: reduceMotion), value: insertion)
    }
}
private struct NativeCardReorderTarget<Content: View>: NSViewRepresentable {
    let enabled: Bool
    let target: UUID
    let receive: ([UUID]) -> Bool
    let receivePositioned: (([UUID], Bool) -> Bool)?
    let insertionChanged: (Bool?) -> Void
    let preview: () -> Void
    let externalDrag: (() -> [NSPasteboardItem]?)?
    let groupedDrag: () -> Bool
    let click: () -> Void
    var favorite: () -> Void = {}
    @ViewBuilder let content: (CardButtonActions) -> Content
    func makeCoordinator() -> CardButtonActions { CardButtonActions() }
    func makeNSView(context: Context) -> CardReorderContainer<Content> {
        let view = CardReorderContainer(content: content(context.coordinator)); configure(view, context.coordinator); return view
    }
    func updateNSView(_ view: CardReorderContainer<Content>, context: Context) { configure(view, context.coordinator); view.host.rootView = content(context.coordinator) }
    private func configure(_ view: CardReorderContainer<Content>, _ actions: CardButtonActions) {
        actions.favorite = favorite
        actions.preview = preview
        view.canReceive = { enabled && !$0.contains(target) }; view.receive = receive
        view.receivePositioned = receivePositioned; view.insertionChanged = insertionChanged
        view.preview = preview; view.externalDrag = externalDrag; view.groupedDrag = groupedDrag; view.click = click
    }
}
/// Whether the source panel must hide to expose the drop destination, or return after cancellation.
enum DragPanelVisibility {
    case visible, trackingUpperEdge, hidden

    init(controlHeld: Bool) {
        self = controlHeld ? .trackingUpperEdge : .visible
    }

    mutating func shouldHide(pointerY: @autoclosure () -> CGFloat, panelTop: CGFloat) -> Bool {
        guard self == .trackingUpperEdge, pointerY() > panelTop + 4 else { return false }
        self = .hidden
        return true
    }

    mutating func shouldRestore(after operation: NSDragOperation) -> Bool {
        defer { self = .visible }
        return self == .hidden && operation.isEmpty
    }
}

/// Only the drag that hid a panel may restore it, and only in the same privacy session.
@MainActor struct DragPanelSource {
    private weak var window: NSWindow?
    private let generation: UInt64?

    init(_ window: NSWindow) {
        self.window = window
        generation = (window as? ClipboardPanel)?.panelState.privacyGeneration
    }

    var current: NSWindow? {
        guard (window as? ClipboardPanel)?.panelState.privacyGeneration == generation else { return nil }
        return window
    }
}

final class CardReorderContainer<Content: View>: ClipDropView {
    let host: NSHostingView<Content>
    var preview: () -> Void = {}
    var externalDrag: (() -> [NSPasteboardItem]?)?
    var groupedDrag: () -> Bool = { false }
    var click: () -> Void = {}
    private var panelVisibility = DragPanelVisibility.visible
    private var dragSource: DragPanelSource?
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point,from:superview)
        if bounds.contains(local), let event = NSApp.currentEvent, externalDrag != nil {
            if [.leftMouseDown,.rightMouseDown].contains(event.type), event.modifierFlags.contains(.control) { return self }
            let fromTop = isFlipped ? local.y : bounds.height-local.y
            let headerControls = fromTop <= 40 && local.x > bounds.maxX-72
            if event.type == .leftMouseDown, groupedDrag(), !headerControls,
               event.modifierFlags.intersection([.command,.shift,.option]).isEmpty { return self }
        }
        return super.hitTest(point)
    }
    override func rightMouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), externalDrag != nil { mouseDown(with: event) }
        else { super.rightMouseDown(with: event) }
    }
    override func mouseDown(with event: NSEvent) {
        Self.dragTrace?("card source down type=\(event.type.rawValue) control=\(event.modifierFlags.contains(.control))")
        guard event.modifierFlags.contains(.control) || groupedDrag(), let window, let externalDrag else { super.mouseDown(with: event); return }
        cancelPress()
        let source = DragPanelSource(window)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .rightMouseDragged, .rightMouseUp]) {
            guard source.current != nil else { return }
            if next.type == .leftMouseUp || next.type == .rightMouseUp {
                if event.modifierFlags.contains(.control) { host.rightMouseDown(with:event) } else { click() }; return
            }
            guard hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) >= 4 else { continue }
            guard let items = externalDrag(), !items.isEmpty else { return }
            let image = NSImage(size: bounds.size)
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds, to: rep); image.addRepresentation(rep) }
            if ClipReference.localDragIDs.count > 1 {
                image.lockFocus()
                let badge = NSRect(x:max(4,bounds.width-42),y:max(4,bounds.height-32),width:34,height:24)
                NSColor.controlAccentColor.setFill(); NSBezierPath(roundedRect:badge,xRadius:12,yRadius:12).fill()
                let count = String(ClipReference.localDragIDs.count) as NSString
                let attributes:[NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize:12,weight:.semibold),.foregroundColor:NSColor.white]
                let size = count.size(withAttributes:attributes)
                count.draw(at:NSPoint(x:badge.midX-size.width/2,y:badge.midY-size.height/2),withAttributes:attributes)
                image.unlockFocus()
            }
            let dragging = items.enumerated().map { index,item in
                let value = NSDraggingItem(pasteboardWriter:item)
                let offset = CGFloat(min(index,3))*4
                value.setDraggingFrame(bounds.offsetBy(dx:offset,dy:-offset),contents:image)
                return value
            }
            Self.dragTrace?("native card drag began items=\(items.count)")
            dragSource = source
            panelVisibility = DragPanelVisibility(controlHeld: event.modifierFlags.contains(.control))
            sourceMask = .copy; ignoreSourceModifiers = true
            let session = beginDraggingSession(with:dragging,event:next,source:self)
            session.draggingFormation = .stack
            return
        }
    }
    private func sourceMovedTo(_ screenPoint: NSPoint) {
        guard let dragWindow = dragSource?.current, panelVisibility.shouldHide(pointerY: NSEvent.mouseLocation.y, panelTop: dragWindow.frame.maxY) else { return }
        Self.dragTrace?("native control drag concealed")
        dragWindow.orderOut(nil)
    }
    private func sourceEndedAt(_ screenPoint: NSPoint, operation: NSDragOperation) {
        Self.dragTrace?("native control drag ended op=\(operation.rawValue)")
        if panelVisibility.shouldRestore(after: operation) { dragSource?.current?.makeKeyAndOrderFront(nil) }
        dragSource = nil; ClipReference.localDragIDs = []
    }
    private var pressMonitor: Any?
    private var pressTimer: Timer?
    private var pressOrigin = NSPoint.zero
    init(content: Content) {
        host = NSHostingView(rootView: content); host.sizingOptions = []
        super.init(frame: .zero)
        sourceMoved = { [weak self] in self?.sourceMovedTo($0) }
        sourceEnded = { [weak self] in self?.sourceEndedAt($0, operation: $1) }
        host.frame = bounds; host.autoresizingMask = [.width, .height]; addSubview(host)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cancelPress()
        if let pressMonitor { NSEvent.removeMonitor(pressMonitor); self.pressMonitor = nil }
        guard window != nil else { return }
        // Observe without consuming events: native drag and SwiftUI buttons retain
        // their normal behavior. A gesture recognizer competes with onDrag here.
        pressMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown]) { [weak self] event in
            self?.observePress(event); return event
        }
    }
    deinit { pressTimer?.invalidate(); if let pressMonitor { NSEvent.removeMonitor(pressMonitor) } }
    private func cancelPress() { pressTimer?.invalidate(); pressTimer = nil }
    private func observePress(_ event: NSEvent) {
        if event.type == .leftMouseUp || event.type == .rightMouseDown { cancelPress(); return }
        guard event.window === window else { if event.type == .leftMouseDown { cancelPress() }; return }
        if event.type == .leftMouseDragged {
            if hypot(NSEvent.mouseLocation.x - pressOrigin.x, NSEvent.mouseLocation.y - pressOrigin.y) > 6 { cancelPress() }
            return
        }
        cancelPress()
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        // Header buttons (star and magnifier) keep their own click behavior.
        let distanceFromTop = isFlipped ? point.y : bounds.height - point.y
        guard distanceFromTop > 40, !event.modifierFlags.contains(.control) else { return }
        pressOrigin = NSEvent.mouseLocation
        let timer = Timer(timeInterval: 0.55, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pressTimer = nil
                guard self.window?.isVisible == true, NSEvent.pressedMouseButtons & 1 == 1,
                      hypot(NSEvent.mouseLocation.x - self.pressOrigin.x, NSEvent.mouseLocation.y - self.pressOrigin.y) <= 6 else { return }
                self.preview()
            }
        }
        pressTimer = timer; RunLoop.main.add(timer, forMode: .common)
    }
}
