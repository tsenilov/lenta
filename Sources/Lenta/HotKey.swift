import LentaCore
import AppKit
import Carbon

@MainActor final class HotKey {
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let identifier: UInt32
    private var current: KeyBinding?
    var action: (() -> Void)?
    var isRegistered: Bool { reference != nil }
    init(id: UInt32 = 1) { identifier = id }
    func unregister() {
        if let reference { UnregisterEventHotKey(reference); self.reference = nil }
        current = nil
    }
    deinit { if let reference { UnregisterEventHotKey(reference) }; if let handler { RemoveEventHandler(handler) } }
    // Escape cancels an active operation even while editing another shortcut.
    static func dispatch(_ binding: KeyBinding, action: () -> Void) {
        if binding.code == UInt16(kVK_Escape) { action() }
        else { ShortcutCapture.dispatch(binding, otherwise: action) }
    }

    func register(_ binding: KeyBinding = ShortcutAction.open.initial) throws {
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let pointer = Unmanaged.passUnretained(self).toOpaque()
            let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else { return OSStatus(eventNotHandledErr) }
                let object = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
                guard id.id == object.identifier else { return OSStatus(eventNotHandledErr) }
                Task { @MainActor in
                    guard object.isRegistered, let binding = object.current else { return }
                    HotKey.dispatch(binding) { object.action?() }
                }; return noErr
            }, 1, &spec, pointer, &handler)
            guard installed == noErr else { throw LentaError.message(L10n.tr("Не удалось зарегистрировать горячую клавишу.")) }
        }
        let previous = current
        if let reference { UnregisterEventHotKey(reference); self.reference = nil }
        func install(_ binding: KeyBinding) -> OSStatus {
            RegisterEventHotKey(UInt32(binding.code), binding.carbonModifiers, EventHotKeyID(signature: OSType(0x4C4E5441), id: identifier), GetApplicationEventTarget(), 0, &reference)
        }
        guard install(binding) == noErr else {
            if let previous { _ = install(previous) }
            throw LentaError.message(L10n.tr("{0} занято другим приложением. Выберите другое сочетание.", arguments: [String(describing: binding.title)]))
        }
        current = binding
    }
}
