import AppKit
import SwiftUI
import LentaCore

/// A non-key panel keeps the insertion point in the destination until the user chooses Settings.
@MainActor final class ManualPasteNotice {
    private var panel: NSPanel?
    private var timeout: Task<Void, Never>?

    func dismiss() {
        timeout?.cancel()
        timeout = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func show(restart: Bool, configure: @escaping () -> Void) {
        dismiss()
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let notice = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        notice.level = .floating
        notice.hidesOnDeactivate = false
        notice.isOpaque = false
        notice.backgroundColor = .clear
        notice.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSHostingView(rootView: HStack(spacing: 14) {
            Image(systemName: "doc.on.clipboard")
            Text(L10n.tr("Скопировано · нажмите ⌘V в нужном приложении."))
            Button(restart ? L10n.tr("Доступ выдан — перезапустите Lenta") : L10n.tr("Настроить…")) { [weak self] in
                self?.dismiss()
                configure()
            }
            Button { [weak self] in self?.dismiss() } label: {
                Image(systemName: "xmark")
            }.buttonStyle(.plain).accessibilityLabel(L10n.tr("Закрыть"))
        }.padding(14).frame(maxWidth: min(580, screen.visibleFrame.width - 32))
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)))
        notice.contentView = view
        let size = view.fittingSize
        notice.setFrame(NSRect(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.minY + 28,
                               width: size.width, height: size.height), display: true)
        panel = notice
        notice.orderFrontRegardless()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.dismiss()
        }
    }
}
