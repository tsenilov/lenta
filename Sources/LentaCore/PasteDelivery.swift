import Foundation

public enum PasteResult: Equatable, Sendable {
    case sent, permissionRequired, noTarget, timedOut, cancelled, eventFailed
}

/// Delivery is gated by both focus and released physical keys; never posts to another app.
@MainActor public struct PasteDelivery {
    public var trusted: () -> Bool
    public var frontmost: () -> Int32?
    public var keysHeld: () -> Bool
    public var activate: (Int32) -> Void
    public var post: (Int32) async -> Bool
    public var pause: () async throws -> Void
    public init(trusted: @escaping () -> Bool, frontmost: @escaping () -> Int32?,
                keysHeld: @escaping () -> Bool, activate: @escaping (Int32) -> Void,
                post: @escaping (Int32) async -> Bool,
                pause: @escaping () async throws -> Void = { try await Task.sleep(nanoseconds: 25_000_000) }) {
        self.trusted = trusted; self.frontmost = frontmost; self.keysHeld = keysHeld
        self.activate = activate; self.post = post; self.pause = pause
    }
    public func deliver(to target: Int32?, attempts: Int = 100) async -> PasteResult {
        guard let target, target > 0, target != ProcessInfo.processInfo.processIdentifier else { return .noTarget }
        guard trusted() else { return .permissionRequired }
        guard !Task.isCancelled else { return .cancelled }
        if frontmost() != target { activate(target) }
        var stable = 0
        for _ in 0..<attempts {
            do { try await pause() } catch { return .cancelled }
            guard !Task.isCancelled else { return .cancelled }
            guard trusted() else { return .permissionRequired }
            if frontmost() == target && !keysHeld() { stable += 1 } else { stable = 0 }
            // Require consecutive observations to let the receiving window regain key focus.
            if stable >= 3 {
                guard frontmost() == target, !keysHeld() else {
                    stable = 0
                    continue
                }
                if await post(target) { return .sent }
                return Task.isCancelled ? .cancelled : .eventFailed
            }
        }
        return .timedOut
    }
}

public enum ClipShortcut {
    /// ANSI physical digit keys also work with Russian layouts and Shift held.
    public static func slot(keyCode: UInt16, command: Bool, option: Bool, control: Bool, repeated: Bool) -> Int? {
        guard command, !option, !control, !repeated else { return nil }
        return [UInt16(18): 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8][keyCode]
    }
}
