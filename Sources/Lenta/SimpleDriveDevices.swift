import Foundation
import LentaCore

/// Cooperative device management for clients sharing a Google account. This
/// stops future sync on conforming clients, not access to Google itself.
/// One listing normally suffices. No clipboard contents or keys are included.
@MainActor struct SimpleDriveDevices {
    struct Member: Identifiable, Equatable, Sendable {
        let id: UUID
        let device: SyncDevice
        let isCurrent: Bool
    }

    enum Failure: Error, Equatable { case disconnected }

    nonisolated static let prefix = "lenta-simple-devices-v1-"
    nonisolated static let presencePrefix = prefix + "active-"
    private static let stopPrefix = prefix + "stop-"
    private static let heartbeat: TimeInterval = 3 * 3600

    // A pending ID survives an interrupted create. A connected ID is never
    // recreated by polling if its registration disappears from the account.
    private struct Enrollment: Codable, Equatable {
        enum State: String, Codable { case pending, connected, disconnected }
        let id: UUID
        var state: State
    }

    private struct Presence {
        let object: RemoteObject
        let device: SyncDevice
    }

    private struct Snapshot {
        var registrations: [UUID: Presence] = [:]
        var stopped = Set<UUID>()
        var count = 0
    }

    private let drive: GoogleDriveProvider
    private let store: any SecretStore
    private let current: SyncDevice
    private let enabled: @MainActor () -> Bool
    private let record: String

    init(drive: GoogleDriveProvider, store: any SecretStore, current: SyncDevice,
         enabled: @escaping @MainActor () -> Bool) throws {
        guard current.valid, drive.location.valid, drive.location.folderID == nil,
              let account = drive.protectedAccount else { throw HistoryError.invalidOperation }
        let generation = drive.protectedGeneration
        self.drive = drive
        self.store = store
        self.current = current
        self.enabled = {
            !Task.isCancelled && generation == drive.protectedGeneration && account == drive.protectedAccount && enabled()
        }
        record = "simple-device-v1-" + account
    }

    private func local() throws -> Enrollment? {
        guard enabled() else { throw CancellationError() }
        guard let data = try store.get(record) else { return nil }
        return try JSONDecoder().decode(Enrollment.self, from: data)
    }

    private func save(_ value: Enrollment) throws {
        guard enabled() else { throw CancellationError() }
        try store.set(JSONEncoder().encode(value), account: record)
        guard try local() == value else { throw HistoryError.corruptRecord }
    }

    private func snapshot() async throws -> Snapshot {
        let rows = try await drive.simpleDeviceRows(enabled: enabled)
        var snapshot = Snapshot()
        snapshot.count = rows.count
        for (object, description) in rows {
            let stop = object.name.hasPrefix(Self.stopPrefix)
            let prefix = stop ? Self.stopPrefix : Self.presencePrefix
            guard let id = UUID(uuidString: String(object.name.dropFirst(prefix.count))),
                  object.name == prefix + id.uuidString,
                  object.sha256 == CloudVault.identity(Data(object.name.utf8)) else { throw HistoryError.corruptRecord }
            if stop {
                snapshot.stopped.insert(id)
                continue
            }
            guard let description, let device = try? JSONDecoder().decode(SyncDevice.self, from: Data(description.utf8)),
                  device.valid, let seen = device.lastSeen else { throw HistoryError.corruptRecord }
            if let previous = snapshot.registrations[id] {
                guard previous.device.id == device.id else { throw HistoryError.identityCollision }
                // A timed-out POST can leave duplicates. Pick the newest
                // heartbeat and use the physical file ID for a stable tie break.
                if (seen, object.id) <= (previous.device.lastSeen ?? .distantPast, previous.object.id) { continue }
            }
            snapshot.registrations[id] = Presence(object: object, device: device)
        }
        for id in snapshot.stopped { snapshot.registrations[id] = nil }
        return snapshot
    }

    private func validate(_ enrollment: Enrollment, in snapshot: Snapshot) throws {
        guard try local() == enrollment else { throw CancellationError() }
        if enrollment.state == .disconnected || snapshot.stopped.contains(enrollment.id) ||
            (enrollment.state == .connected && snapshot.registrations[enrollment.id] == nil) {
            if enrollment.state != .disconnected {
                try save(Enrollment(id: enrollment.id, state: .disconnected))
            }
            throw Failure.disconnected
        }
        if let own = snapshot.registrations[enrollment.id], own.device.id != current.id {
            throw HistoryError.identityCollision
        }
    }

    /// Set reconnect only after an explicit user action, never on a token refresh.
    func check(reconnect: Bool = false) async throws -> [Member] {
        let original = try local()
        if original?.state == .disconnected && !reconnect { throw Failure.disconnected }
        var view = try await snapshot()
        guard try local() == original else { throw CancellationError() }
        var enrollment = original ?? Enrollment(id: UUID(), state: .pending)
        if let original {
            do { try validate(original, in: view) }
            catch Failure.disconnected where reconnect { enrollment = Enrollment(id: UUID(), state: .pending) }
        }
        if enrollment != original { try save(enrollment) }
        let id = enrollment.id
        let prior = view.registrations[id]
        let now = Date()
        let age = now.timeIntervalSince(prior?.device.lastSeen ?? .distantPast)
        if prior?.device.name != current.name || age >= Self.heartbeat || age < -Self.heartbeat {
            // Reserve room for corresponding stop records even for inactive installations.
            guard prior != nil || view.count < 512 else { throw HistoryError.oversizedRecord }
            var updated = current
            updated.lastSeen = now
            let description = String(decoding: try JSONEncoder().encode(updated), as: UTF8.self)
            try await drive.simplePresence(name: Self.presencePrefix + id.uuidString, description: description,
                                           replacing: prior?.object, enabled: enabled)
            view = try await snapshot()
            try validate(enrollment, in: view)
        }
        guard view.registrations[id] != nil else { throw HistoryError.corruptRecord }
        if enrollment.state == .pending {
            enrollment.state = .connected
            try save(enrollment)
        }
        return view.registrations.map { Member(id: $0.key, device: $0.value.device, isCurrent: $0.key == id) }
            .sorted { lhs, rhs in
                if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
                return (lhs.device.lastSeen ?? .distantPast, lhs.id.uuidString) >
                    (rhs.device.lastSeen ?? .distantPast, rhs.id.uuidString)
            }
    }

    /// A stop record is independent of every heartbeat. Delayed writes,
    /// duplicates and concurrent disconnects cannot undo a visible stop.
    func disconnect(_ id: UUID) async throws {
        guard let own = try local(), own.state == .connected else { throw Failure.disconnected }
        let before = try await snapshot()
        if id == own.id && before.stopped.contains(id) {
            try validateLocalDisconnect(own)
            return
        }
        try validate(own, in: before)
        if before.stopped.contains(id) { return }
        guard before.registrations[id] != nil else { throw HistoryError.invalidOperation }
        let name = Self.stopPrefix + id.uuidString
        try await drive.simpleAppend(name: name, bytes: Data(name.utf8), enabled: enabled)
        let after = try await snapshot()
        guard after.stopped.contains(id) else { throw HistoryError.corruptRecord }
        if id == own.id { try validateLocalDisconnect(own) }
        else { try validate(own, in: after) }
    }

    private func validateLocalDisconnect(_ own: Enrollment) throws {
        guard try local() == own else { throw CancellationError() }
        try save(Enrollment(id: own.id, state: .disconnected))
    }
}
