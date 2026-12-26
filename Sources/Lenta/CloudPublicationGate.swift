import Darwin
import Foundation
import LentaCore

/// One durable publication at a time per Google account, across providers,
/// folders, retries and process launches. All state changes are synchronous.
/// Never keep the state lock across a network request: a cutover must be able
/// to close admission immediately while an older response is outstanding.
@MainActor final class CloudPublicationGate {
    struct Intent: Codable, Equatable, Sendable {
        let id: String
        let name: String
        let sha256: String
        let generation: UInt64
        let scope: String
    }

    struct Fence: Codable, Equatable, Sendable {
        fileprivate let id: UUID
        fileprivate let account: String
        fileprivate let scope: String
        fileprivate let through: UInt64
    }

    final class Ticket {
        fileprivate let id: UUID
        fileprivate let account: String
        fileprivate var writer: FileHandle?

        fileprivate init(id: UUID, account: String, writer: FileHandle) {
            self.id = id
            self.account = account
            self.writer = writer
        }
    }

    enum Failure: Error, Equatable {
        case storageUnavailable, blocked, unknownOutcome, staleTicket, wrongGeneration
    }

    // Only confirmed, intermediate responses permit another request for the
    // very same immutable upload. A crash with an outstanding request has the
    // same durable representation as a timeout or cancelled transport.
    private struct Publication: Codable, Equatable {
        let id: UUID
        let intent: Intent?
        var resumable = false
    }

    private struct State: Codable, Equatable {
        let version: Int
        let account: String
        var acknowledged: [String: Fence] = [:]
        var closing: Fence?
        var publication: Publication?
        // Legacy anonymous POSTs carry no fixed identity for a later proof.
        // Another ordinary v1 sync may proceed, but cannot settle this debt.
        var legacyUnknown = false
    }

    private static let legacy = "legacy"
    private let store: LocalSecretStore
    private let account: String
    private let record: String
    private let writerName: String

    init(store: any SecretStore, account: String) throws {
        guard let local = store as? LocalSecretStore, !account.isEmpty, account.utf8.count <= 512 else {
            throw Failure.storageUnavailable
        }
        self.store = local
        self.account = CloudVault.identity(Data(account.utf8))
        record = "cloud-publication-v1-" + self.account
        writerName = record + ".lock"
        try withRoot { root in
            // Losing either half of the pair must fail closed. Recreating a
            // marker would allow a second lock while a sender owns the old one.
            let initial = try local.get(record) == nil
            let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
            let fd = openat(root, writerName, initial ? flags | O_CREAT | O_EXCL : flags, 0o600)
            guard fd >= 0 else { throw Failure.storageUnavailable }
            defer { close(fd) }
            try PrivateFile.secure(fd)
            if initial { try persist(State(version: 1, account: self.account), root: root) }
        }
    }

    func beginLegacyWrite(_ intent: Intent? = nil) throws -> Ticket {
        guard intent == nil || intent?.generation == 0 else { throw Failure.wrongGeneration }
        return try begin(intent)
    }

    func beginWrite(_ intent: Intent, continuingPartial: Bool = false) throws -> Ticket {
        guard intent.generation > 0 else { throw Failure.wrongGeneration }
        return try begin(intent, continuingPartial: continuingPartial)
    }

    private func begin(_ intent: Intent?, continuingPartial: Bool = false) throws -> Ticket {
        try Task.checkCancellation()
        if let intent { try validate(intent) }
        return try update { state, root in
            guard state.closing == nil else { throw Failure.blocked }
            if let intent, intent.generation > 0 {
                guard state.acknowledged[Self.legacy] != nil,
                      intent.generation - 1 == (state.acknowledged[intent.scope]?.through ?? 0) else {
                    throw Failure.wrongGeneration
                }
            } else if state.acknowledged[Self.legacy] != nil { throw Failure.blocked }
            let lock = try writer(root)
            // A sleeping upload must not send another PUT after a different
            // process has retired its abandoned, incomplete session.
            if continuingPartial && state.publication == nil { throw Failure.unknownOutcome }
            if let previous = state.publication {
                if previous.intent == nil, (intent?.generation ?? 0) == 0 {
                    // The lock proves the previous sender is gone, never the
                    // outcome. This flag survives every subsequent v1 success.
                    state.legacyUnknown = true
                } else if !previous.resumable || previous.intent != intent {
                    throw Failure.unknownOutcome
                }
            }
            let ticket = Ticket(id: UUID(), account: account, writer: lock)
            state.publication = Publication(id: ticket.id, intent: intent)
            return ticket
        }
    }

    nonisolated static func definitivelyRejected(statusCode: Int) -> Bool {
        (400..<500).contains(statusCode) && ![408, 409, 425, 429].contains(statusCode)
    }

    /// Call immediately after each HTTP response, even if authorization
    /// changed while awaiting the result. Losing the response fails closed.
    func finish(_ ticket: Ticket, statusCode: Int, resumableIncomplete: Bool = false) throws {
        guard ticket.account == account, ticket.writer != nil else { throw Failure.staleTicket }
        defer { ticket.writer = nil }
        try update { state, _ in
            guard var request = state.publication, request.id == ticket.id else { throw Failure.staleTicket }
            if Self.definitivelyRejected(statusCode: statusCode) {
                state.publication = nil
            } else if [200, 201, 204].contains(statusCode) || (statusCode == 308 && resumableIncomplete) {
                request.resumable = resumableIncomplete && (statusCode == 200 || statusCode == 308)
                state.publication = request.intent == nil ? nil : request
            }
            // A timeout, server error, redirect, conflict or throttling result
            // leaves the original durable outstanding record in place.
        }
    }

    func markUnknown(_ ticket: Ticket) throws {
        guard ticket.account == account, ticket.writer != nil else { throw Failure.staleTicket }
        // No disk write is required here, including when the task was cancelled.
        ticket.writer = nil
    }

    func hasPendingWrite() throws -> Bool {
        try update { state, _ in state.legacyUnknown || state.publication != nil }
    }
    func pendingIntent() throws -> Intent? { try update { state, _ in state.publication?.intent } }

    /// Only after a scoped metadata GET returns 404. The last acknowledged
    /// request must have opened the session or confirmed a strict prefix.
    /// Each dispatch replaces that marker before starting any I/O.
    func abandonConfirmedPartial(_ intent: Intent) throws {
        try validate(intent)
        try update { state, root in
            guard intent.generation > 0, state.acknowledged[Self.legacy] != nil,
                  intent.generation - 1 == (state.acknowledged[intent.scope]?.through ?? 0)
            else { throw Failure.wrongGeneration }
            guard !state.legacyUnknown, let request = state.publication,
                  request.intent == intent, request.resumable else { throw Failure.unknownOutcome }
            let lock = try writer(root)
            defer { try? lock.close() }
            state.publication = nil
        }
    }

    /// The caller obtains this exact receipt from a fresh read of the
    /// preallocated object ID, checking namespace, name and downloaded bytes.
    /// A missing file, a timeout or merely finding a matching name is no proof.
    func reconcile(_ verified: Intent) throws {
        try validate(verified)
        try update { state, root in
            guard let request = state.publication else {
                if state.legacyUnknown { throw Failure.unknownOutcome }
                return
            }
            guard request.intent == verified else { throw Failure.unknownOutcome }
            let lock = try writer(root)
            defer { try? lock.close() }
            state.publication = nil
        }
    }

    func blockLegacyWrites() throws -> Fence {
        try block(scope: Self.legacy, through: 0)
    }

    func blockWrites(through generation: UInt64, scope: String) throws -> Fence {
        guard generation > 0, Self.digest(scope) else { throw Failure.wrongGeneration }
        return try block(scope: scope, through: generation)
    }

    private func block(scope: String, through generation: UInt64) throws -> Fence {
        try update { state, _ in
            if let previous = state.acknowledged[scope], previous.through == generation,
               state.closing?.scope != scope { return previous }
            if let closing = state.closing {
                guard closing.scope == scope, closing.through == generation else { throw Failure.blocked }
                return closing
            }
            if let previous = state.acknowledged[scope] {
                guard generation >= previous.through else { throw Failure.wrongGeneration }
            }
            guard scope == Self.legacy || state.acknowledged[Self.legacy] != nil else { throw Failure.blocked }
            let fence = Fence(id: UUID(), account: account, scope: scope, through: generation)
            state.closing = fence
            return fence
        }
    }

    func acknowledge(_ fence: Fence) throws {
        try update { state, root in
            guard fence.account == account else { throw Failure.staleTicket }
            guard state.publication == nil, !state.legacyUnknown else { throw Failure.unknownOutcome }
            if state.closing?.scope != fence.scope, state.acknowledged[fence.scope] == fence { return }
            guard state.closing == fence else { throw Failure.staleTicket }
            let lock = try writer(root)
            defer { try? lock.close() }
            state.acknowledged[fence.scope] = fence
            state.closing = nil
        }
    }

    private func validate(_ intent: Intent) throws {
        guard Self.digest(intent.scope), Self.digest(intent.sha256),
              (1...512).contains(intent.id.utf8.count), (1...1024).contains(intent.name.utf8.count) else {
            throw HistoryError.invalidOperation
        }
    }

    private static func digest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private func withRoot<Result>(_ action: (Int32) throws -> Result) throws -> Result {
        let root = Darwin.open(store.directory.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard root >= 0 else { throw Failure.storageUnavailable }
        defer { close(root) }
        guard flock(root, LOCK_EX | LOCK_NB) == 0 else { throw Failure.blocked }
        return try action(root)
    }

    // Unlike the short transaction lock, this lock survives suspension and
    // prevents any second provider from settling a still-running request.
    private func writer(_ root: Int32) throws -> FileHandle {
        let fd = openat(root, writerName, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.storageUnavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try PrivateFile.secure(fd)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.blocked }
        return handle
    }

    private func update<Result>(_ action: (inout State, Int32) throws -> Result) throws -> Result {
        try withRoot { root in
            guard let data = try store.get(record), data.count <= 1_000_000 else { throw Failure.storageUnavailable }
            let previous = try JSONDecoder().decode(State.self, from: data)
            guard previous.version == 1, previous.account == account else { throw Failure.storageUnavailable }
            var state = previous
            let result = try action(&state, root)
            if state != previous { try persist(state, root: root) }
            return result
        }
    }

    private func persist(_ state: State, root: Int32) throws {
        let bytes = try JSONEncoder().encode(state)
        guard bytes.count <= 1_000_000 else { throw HistoryError.oversizedRecord }
        try store.set(bytes, account: record)
        let fd = openat(root, record + ".secret", O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.storageUnavailable }
        defer { close(fd) }
        try PrivateFile.secure(fd)
        try synchronize(fd)
        try synchronize(root)
        guard try store.get(record) == bytes else { throw Failure.storageUnavailable }
    }

    private func synchronize(_ fd: Int32) throws {
        while fsync(fd) != 0 {
            if errno != EINTR { throw Failure.storageUnavailable }
        }
    }
}
