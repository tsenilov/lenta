import LentaCore
import AppKit
import SwiftUI
import Combine
import Carbon

struct KeyBinding: Codable, Equatable {
    var code: UInt16
    var modifiers: UInt
    var key: String
    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }
    var title: String {
        (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") +
        (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + (key == "1–9" ? key : code == 49 ? L10n.tr("Пробел") : LatinKey.label(code) ?? key)
    }
    func matches(_ event: NSEvent) -> Bool {
        code == event.keyCode && flags.intersection([.command, .shift, .option, .control]) == event.modifierFlags.intersection([.command, .shift, .option, .control])
    }
    var carbonModifiers: UInt32 {
        (flags.contains(.command) ? UInt32(cmdKey) : 0) | (flags.contains(.shift) ? UInt32(shiftKey) : 0) |
        (flags.contains(.option) ? UInt32(optionKey) : 0) | (flags.contains(.control) ? UInt32(controlKey) : 0)
    }
}

enum ShortcutAction: String, CaseIterable, Codable {
    case open, quickSearch, favorites, pause, queueNext, paste, plainPaste, preview, search, sidebar, slots, plainSlots
    var title: String {
        switch self { case .open: return L10n.tr("Открыть ленту"); case .favorites: return L10n.tr("Открыть избранное"); case .pause: return L10n.tr("Пауза / продолжить запись")
        case .quickSearch: return L10n.tr("Быстрый поиск")
        case .queueNext: return L10n.tr("Начать с последней карточки"); case .paste: return L10n.tr("Вставить выбранное"); case .plainPaste: return L10n.tr("Вставить обычным текстом"); case .preview: return L10n.tr("Быстрый просмотр")
        case .search: return L10n.tr("Перейти к поиску"); case .sidebar: return L10n.tr("Свернуть / развернуть левое меню"); case .slots: return L10n.tr("Вставить слот 1–9"); case .plainSlots: return L10n.tr("Слот 1–9 обычным текстом") }
    }
    var global: Bool { [.open, .quickSearch, .favorites, .pause, .queueNext].contains(self) }
    var initial: KeyBinding {
        let cmd = NSEvent.ModifierFlags.command, shift = NSEvent.ModifierFlags.shift, opt = NSEvent.ModifierFlags.option
        switch self {
        case .open: return .init(code: 9, modifiers: cmd.union(.control).rawValue, key: "V")
        case .quickSearch: return .init(code: 9, modifiers: cmd.union(.control).union(shift).rawValue, key: "V")
        case .favorites: return .init(code: 3, modifiers: cmd.union(shift).union(opt).rawValue, key: "F")
        case .pause: return .init(code: 35, modifiers: cmd.union(shift).union(opt).rawValue, key: "P")
        case .queueNext: return .init(code: 11, modifiers: cmd.union(.control).rawValue, key: "B")
        case .paste: return .init(code: 36, modifiers: 0, key: "↵")
        case .plainPaste: return .init(code: 36, modifiers: shift.rawValue, key: "↵")
        case .preview: return .init(code: 49, modifiers: 0, key: L10n.tr("Пробел"))
        case .search: return .init(code: 3, modifiers: cmd.rawValue, key: "F")
        case .sidebar: return .init(code: 1, modifiers: cmd.union(.control).rawValue, key: "S")
        case .slots: return .init(code: 18, modifiers: cmd.rawValue, key: "1–9")
        case .plainSlots: return .init(code: 18, modifiers: cmd.union(shift).rawValue, key: "1–9")
        }
    }
}

@MainActor final class KeyboardShortcuts: ObservableObject {
    @Published private(set) var custom: [String: KeyBinding] = [:]
    var validateGlobals: (([ShortcutAction: KeyBinding]) throws -> Void)?
    var validateGlobal: ((ShortcutAction, KeyBinding) throws -> Void)?
    private let defaults: UserDefaults
    private var requested: [String: KeyBinding] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var saved: [String: KeyBinding] = [:]
        if let data = defaults.data(forKey: "keyboard.shortcuts"), let value = try? JSONDecoder().decode([String: KeyBinding].self, from: data) { saved = value }
        if !defaults.bool(forKey: "keyboard.controlCommandV.defaultMigrated") {
            if let old = saved[ShortcutAction.open.rawValue], old.code == 9,
               old.flags == NSEvent.ModifierFlags.command.union(.shift) {
                saved.removeValue(forKey: ShortcutAction.open.rawValue)
                if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: "keyboard.shortcuts") }
            }
            defaults.set(true, forKey: "keyboard.controlCommandV.defaultMigrated")
        }
        requested = Self.normalized(saved)
        custom = Self.effective(requested)
    }

    private nonisolated static func normalized(_ bindings: [String: KeyBinding]) -> [String: KeyBinding] {
        var bindings = bindings
        // Older local settings and shared backups may already use the new default.
        let action = ShortcutAction.quickSearch
        if bindings[action.rawValue] == nil,
           bindings.values.contains(where: { $0.carbonModifiers == action.initial.carbonModifiers && $0.code == action.initial.code }) {
            for code: UInt16 in [40, 38, 37, 45, 46, 11, 8, 7, 6, 2, 1, 0, 3, 5, 4] {
                guard !bindings.values.contains(where: { $0.modifiers == action.initial.modifiers && $0.code == code }) else { continue }
                bindings[action.rawValue] = KeyBinding(code: code, modifiers: action.initial.modifiers, key: LatinKey.label(code)!)
                break
            }
        }
        return bindings.mapValues { value in
            var value = value
            if value.key != "1–9" { value.key = LatinKey.label(value.code) ?? value.key }
            return value
        }
    }

    private nonisolated static func firstConflict(in bindings: [String: KeyBinding]) -> (ShortcutAction, ShortcutAction)? {
        let actions = ShortcutAction.allCases
        let slots: Set<ShortcutAction> = [.slots, .plainSlots]
        let digits: Set<UInt16> = [18,19,20,21,23,22,26,28,25]
        for (index, action) in actions.enumerated() {
            let value = bindings[action.rawValue] ?? action.initial
            for other in actions.dropFirst(index + 1) {
                let existing = bindings[other.rawValue] ?? other.initial
                guard existing.modifiers == value.modifiers else { continue }
                if existing.code == value.code || (slots.contains(action) && digits.contains(existing.code))
                    || (slots.contains(other) && digits.contains(value.code)) { return (action, other) }
            }
        }
        return nil
    }

    private static func effective(_ requested: [String: KeyBinding]) -> [String: KeyBinding] {
        var bindings = requested
        while let (first, second) = firstConflict(in: bindings) {
            // Built-in defaults are distinct. Keep an occupied default, otherwise
            // prefer the earlier action in the same order used for registration.
            let loser = bindings[second.rawValue] == nil ? first : second
            guard bindings.removeValue(forKey: loser.rawValue) != nil else { break }
        }
        return bindings
    }
    func binding(_ action: ShortcutAction) -> KeyBinding { custom[action.rawValue] ?? action.initial }
    func set(_ value: KeyBinding, for action: ShortcutAction) throws {
        guard value.code < 128, value.code != 53 else { throw LentaError.message(L10n.tr("Escape оставлен для закрытия окна.")) }
        var value = value
        value.key = LatinKey.label(value.code) ?? value.key
        if [.slots, .plainSlots].contains(action) {
            guard [UInt16(18),19,20,21,23,22,26,28,25].contains(value.code), !value.flags.isEmpty else { throw LentaError.message(L10n.tr("Для слотов нажмите модификаторы и цифру 1. Они будут действовать на все 1–9.")) }
            value.code = 18; value.key = "1–9"
        }
        if action.global || [.slots, .plainSlots].contains(action) {
            guard !value.flags.intersection([.command, .control, .option]).isEmpty else { throw LentaError.message(L10n.tr("Добавьте ⌘, ⌃ или ⌥, чтобы не перехватывать обычный ввод.")) }
        }
        var next = custom; next[action.rawValue] = value
        if action != .quickSearch { next[ShortcutAction.quickSearch.rawValue] = binding(.quickSearch) }
        try Self.validate(next)
        var desired = requested
        desired[action.rawValue] = value
        try commit(Self.effective(desired), storing: desired)
    }

    nonisolated static func validate(_ next: [String: KeyBinding]) throws {
        let next = normalized(next)
        guard next.keys.allSatisfy({ ShortcutAction(rawValue: $0) != nil }) else { throw LentaError.message(L10n.tr("Неизвестное действие клавиатуры.")) }
        for action in ShortcutAction.allCases {
            let value = next[action.rawValue] ?? action.initial
            guard value.code < 128, value.code != 53, value.key.count <= 40,
                  value.modifiers == value.flags.intersection([.command,.shift,.option,.control]).rawValue else { throw LentaError.message(L10n.tr("Неверное сочетание клавиш.")) }
            if action == .quickSearch && (
                (value.flags == .command && [0, 6, 7, 8, 9, 12, 13, 43, 46, 4, 48, 49].contains(value.code)) ||
                (value.flags == [.command, .shift] && [6, 9, 12, 20, 21, 23].contains(value.code)) ||
                (value.flags == [.command, .option] && value.code == 49)
            ) { throw LentaError.message(L10n.tr("Сочетание занято системной командой.")) }
            if action.global || [.slots, .plainSlots].contains(action) {
                guard !value.flags.intersection([.command,.control,.option]).isEmpty else { throw LentaError.message(L10n.tr("Для глобальных действий и слотов нужен ⌘, ⌃ или ⌥.")) }
            }
            if [.slots, .plainSlots].contains(action), value.code != 18 { throw LentaError.message(L10n.tr("Группа слотов должна использовать цифры 1–9.")) }
        }
        if let (_, other) = firstConflict(in: next) {
            throw LentaError.message(L10n.tr("Сочетание повторяется: {0}.", arguments: [String(describing: other.title)]))
        }
    }

    func replace(_ next: [String: KeyBinding], beforeCommit: () throws -> Void = {}) throws {
        let next = Self.normalized(next)
        try Self.validate(next)
        try beforeCommit()
        try commit(next, storing: next)
    }

    private func commit(_ next: [String: KeyBinding], storing desired: [String: KeyBinding]) throws {
        let data = try JSONEncoder().encode(desired)
        do {
            if let validateGlobals {
                try validateGlobals(Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.filter(\.global).map { ($0, next[$0.rawValue] ?? $0.initial) }))
            } else {
            for action in ShortcutAction.allCases where action.global && binding(action) != (next[action.rawValue] ?? action.initial) {
                try validateGlobal?(action, next[action.rawValue] ?? action.initial)
            }
            }
        } catch {
            for action in ShortcutAction.allCases where action.global { try? validateGlobal?(action, binding(action)) }
            throw error
        }
        defaults.set(data, forKey: "keyboard.shortcuts")
        requested = desired
        custom = next
    }
    func reset(_ action: ShortcutAction) throws { try set(action.initial, for: action) }
    func slot(_ event: NSEvent, plain: Bool) -> Int? {
        guard !event.isARepeat else { return nil }
        let binding = binding(plain ? .plainSlots : .slots)
        guard binding.flags.intersection([.command,.shift,.option,.control]) == event.modifierFlags.intersection([.command,.shift,.option,.control]) else { return nil }
        return [UInt16(18),19,20,21,23,22,26,28,25].firstIndex(of: event.keyCode)
    }
}

@MainActor enum ShortcutCapture {
    static var receive: ((KeyBinding) -> Bool)?
    static func dispatch(_ binding: KeyBinding, otherwise action: () -> Void) {
        if receive?(binding) == true { return }; action()
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let value: KeyBinding
    let changed: (KeyBinding) -> Void
    func makeNSView(context: Context) -> RecorderButton { let v = RecorderButton(); v.changed = changed; return v }
    func updateNSView(_ view: RecorderButton, context: Context) { view.value = value; view.changed = changed; if !view.recording { view.title = value.title } }
}
final class RecorderButton: NSButton {
    private static weak var captureOwner: RecorderButton?

    var value = ShortcutAction.open.initial
    var changed: (KeyBinding) -> Void = { _ in }
    var recording = false
    private var focusObserver: NSObjectProtocol?
    override var acceptsFirstResponder: Bool { true }
    init() { super.init(frame: .zero); bezelStyle = .rounded; target = self; action = #selector(record); setButtonType(.momentaryPushIn) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
        if let window {
            focusObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.stopRecording() }
            }
        }
    }
    deinit { if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) } }
    @objc private func record() {
        window?.makeFirstResponder(self); recording = true; title = L10n.tr("Нажмите клавиши…")
        Self.captureOwner = self
        ShortcutCapture.receive = { [weak self] value in
            guard let self, self.recording, NSApp.isActive, self.window?.isKeyWindow == true else { return false }
            self.accept(value); return true
        }
    }
    private func stopRecording() {
        guard recording else { return }
        recording = false; title = value.title
        if Self.captureOwner === self {
            Self.captureOwner = nil
            ShortcutCapture.receive = nil
        }
    }
    private func accept(_ next: KeyBinding) { changed(next); stopRecording(); window?.makeFirstResponder(nil) }
    override func resignFirstResponder() -> Bool { stopRecording(); return super.resignFirstResponder() }
    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if event.keyCode != 53 {
            let key = LatinKey.label(event.keyCode) ?? L10n.tr("Клавиша {0}", arguments: [String(describing: event.keyCode)])
            accept(KeyBinding(code: event.keyCode, modifiers: event.modifierFlags.intersection([.command,.shift,.option,.control]).rawValue, key: key)); return
        }
        stopRecording(); window?.makeFirstResponder(nil)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { if recording { keyDown(with: event); return true }; return super.performKeyEquivalent(with: event) }
}


/// Physical US Latin key labels, independent of the active input source.
enum LatinKey {
    static func label(_ code: UInt16) -> String? {
        [UInt16(0): "A", 1:"S", 2:"D", 3:"F", 4:"H", 5:"G", 6:"Z", 7:"X", 8:"C", 9:"V", 11:"B",
         12:"Q", 13:"W", 14:"E", 15:"R", 16:"Y", 17:"T", 18:"1", 19:"2", 20:"3", 21:"4", 22:"6", 23:"5",
         24:"=", 25:"9", 26:"7", 27:"−", 28:"8", 29:"0", 30:"]", 31:"O", 32:"U", 33:"[", 34:"I", 35:"P",
         36:"↵", 37:"L", 38:"J", 39:"'", 40:"K", 41:";", 42:"\\", 43:",", 44:"/", 45:"N", 46:"M", 47:".",
         48:"⇥", 49:L10n.tr("Пробел"), 50:"`", 51:"⌫", 53:"Esc", 64:"F17", 65:"Keypad .", 67:"Keypad *", 69:"Keypad +",
         71:"Clear", 75:"Keypad /", 76:"↵", 78:"Keypad −", 81:"Keypad =", 82:"Keypad 0", 83:"Keypad 1",
         84:"Keypad 2", 85:"Keypad 3", 86:"Keypad 4", 87:"Keypad 5", 88:"Keypad 6", 89:"Keypad 7", 91:"Keypad 8", 92:"Keypad 9",
         96:"F5", 97:"F6", 98:"F7", 99:"F3", 100:"F8", 101:"F9", 103:"F11", 105:"F13", 106:"F16", 107:"F14",
         109:"F10", 111:"F12", 113:"F15", 114:"Help", 115:"↖", 116:"⇞", 117:"⌦", 118:"F4", 119:"↘", 120:"F2", 121:"⇟", 122:"F1", 123:"←", 124:"→", 125:"↓", 126:"↑"][code]
    }
}
