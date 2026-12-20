import AppKit
import LentaCore
import SwiftUI

enum HotCorner: String, CaseIterable {
    case off, topLeft, topRight, bottomLeft, bottomRight

    var title: String {
        switch self {
        case .off: L10n.tr("Выключено")
        case .topLeft: L10n.tr("Слева вверху")
        case .topRight: L10n.tr("Справа вверху")
        case .bottomLeft: L10n.tr("Слева внизу")
        case .bottomRight: L10n.tr("Справа внизу")
        }
    }

    func hit(_ point: CGPoint, in frame: CGRect) -> Bool {
        guard self != .off, frame.contains(point) else { return false }
        let left = self == .topLeft || self == .bottomLeft
        let top = self == .topLeft || self == .topRight
        let dx = left ? point.x - frame.minX : frame.maxX - point.x
        let dy = top ? frame.maxY - point.y : point.y - frame.minY
        return dx <= 4 && dy <= 4
    }
}

struct HotCornerPreferences: View {
    @ObservedObject var model: AppModel
    var body: some View {
        PreferenceControl(title: L10n.tr("Открывать панель из угла экрана")) {
            Picker(L10n.tr("Открывать панель из угла экрана"), selection: $model.hotCorner) {
                ForEach(HotCorner.allCases, id: \.self) { Text($0.title).tag($0) }
            }.labelsHidden()
        }
        .help(L10n.tr("Задержите указатель в выбранном углу, чтобы открыть ленту. Задержка помогает избежать случайных открытий."))
        Group {
            PreferenceControl(title: L10n.tr("Задержка")) {
                Picker(L10n.tr("Задержка"), selection: $model.cornerDelay) {
                    ForEach([200, 400, 800], id: \.self) { delay in
                        Text(L10n.tr("{0} мс", arguments: [String(delay)])).lineLimit(1).minimumScaleFactor(0.75).tag(delay)
                    }
                }.labelsHidden().pickerStyle(.segmented)
            }
            PreferenceControl(title: L10n.tr("Только с клавишей ⌥")) {
                Toggle(L10n.tr("Только с клавишей ⌥"), isOn: $model.cornerOption)
                    .labelsHidden().toggleStyle(.switch)
            }
        }.disabled(model.hotCorner == .off)
    }
}

/// Staying in the same corner neither restarts the delay nor reopens a dismissed panel.
struct CornerVisit {
    private var frame: CGRect?

    mutating func changed(to current: CGRect?) -> Bool {
        guard frame != current else { return false }
        frame = current
        return true
    }
}

@MainActor final class HotCornerMonitor {
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var dwell: Task<Void, Never>?
    private var visit = CornerVisit()
    private weak var model: AppModel?
    var show: (() -> Void)?

    func configure(_ model: AppModel) {
        stop()
        guard model.hotCorner != .off else { return }
        self.model = model
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in self?.moved() }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            self?.moved()
            return event
        }) { monitors.append(local) }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.leave() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.leave() }
        })
    }

    func stop() {
        leave()
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func leave() {
        dwell?.cancel()
        dwell = nil
        visit = CornerVisit()
    }

    private func currentFrame() -> CGRect? {
        guard let model, NSEvent.pressedMouseButtons == 0,
              !model.cornerOption || NSEvent.modifierFlags.contains(.option) else { return nil }
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { model.hotCorner.hit(point, in: $0.frame) }?.frame
    }

    private func moved() {
        let frame = currentFrame()
        guard visit.changed(to: frame) else { return }
        dwell?.cancel()
        dwell = nil
        guard let frame, let model else { return }
        let delay = model.cornerDelay
        dwell = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, self.currentFrame() == frame,
                  let session = CGSessionCopyCurrentDictionary() as? [String: Any],
                  session[kCGSessionOnConsoleKey as String] as? Bool == true,
                  session[kCGSessionLoginDoneKey as String] as? Bool == true,
                  session["CGSSessionScreenIsLocked"] as? Bool != true else { return }
            self.show?()
        }
    }
}
