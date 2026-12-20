import LentaCore
import Foundation
import Network

@MainActor protocol UpdateFeedListener: AnyObject {
    var port: NWEndpoint.Port? { get }
    var stateUpdateHandler: (@Sendable (NWListener.State) -> Void)? { get set }
    var newConnectionHandler: (@Sendable (NWConnection) -> Void)? { get set }
    func start(queue: DispatchQueue)
    func cancel()
}

extension NWListener: UpdateFeedListener {}

/// Sparkle overwrites Accept for appcasts. Fetch GitHub's appcast asset ourselves, then
/// expose only the validated XML on a random loopback URL. No credential enters that URL.
@MainActor final class UpdateFeedServer {
    // The cancellation handler can run off the main actor and must win before a queued ready event.
    private final class Startup: @unchecked Sendable {
        private enum State { case pending, cancelled, settled }
        private let lock = NSLock()
        private var state = State.pending

        var cancelled: Bool { lock.withLock { state == .cancelled } }

        func claimCancellation() -> Bool {
            lock.withLock {
                guard state == .pending else { return false }
                state = .cancelled
                return true
            }
        }

        func settle(_ result: Result<URL, Error>) -> Result<URL, Error> {
            lock.withLock {
                defer { state = .settled }
                return state == .cancelled ? .failure(CancellationError()) : result
            }
        }
    }

    private let xml: Data
    private let path = "/" + UUID().uuidString + "/appcast.xml"
    private let makeListener: (NWParameters) throws -> any UpdateFeedListener
    private let waitForTimeout: () async throws -> Void
    private var listener: (any UpdateFeedListener)?
    private var startup: Startup?
    private var ready: CheckedContinuation<URL, Error>?
    private var timeout: Task<Void, Never>?

    init(xml: Data, makeListener: @escaping (NWParameters) throws -> any UpdateFeedListener = { try NWListener(using: $0) },
         waitForTimeout: @escaping () async throws -> Void = { try await Task.sleep(nanoseconds: 60_000_000_000) }) {
        self.xml = xml
        self.makeListener = makeListener
        self.waitForTimeout = waitForTimeout
    }

    func start() async throws -> URL {
        try Task.checkCancellation()
        let attempt = Startup()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !attempt.cancelled else { continuation.resume(throwing: CancellationError()); return }
                guard startup == nil else {
                    continuation.resume(throwing: LentaError.message(L10n.tr("Не удалось подготовить список обновлений.")))
                    return
                }
                do {
                    try begin(attempt, continuation: continuation)
                } catch {
                    continuation.resume(with: attempt.settle(.failure(error)))
                }
            }
        } onCancel: { [weak self] in
            guard attempt.claimCancellation() else { return }
            Task { @MainActor in self?.finish(attempt, with: .failure(CancellationError())) }
        }
    }

    private func begin(_ attempt: Startup, continuation: CheckedContinuation<URL, Error>) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try makeListener(parameters)
        self.listener = listener
        startup = attempt
        ready = continuation
        guard !attempt.cancelled else { finish(attempt, with: .failure(CancellationError())); return }

        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.startup === attempt else { return }
                switch state {
                case .ready:
                    guard let port = self.listener?.port?.rawValue,
                          let url = URL(string: "http://127.0.0.1:\(port)\(self.path)") else { return }
                    self.finish(attempt, with: .success(url))
                case .failed:
                    self.finish(attempt, with: .failure(LentaError.message(L10n.tr("Не удалось подготовить список обновлений."))))
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, self.startup === attempt else { connection.cancel(); return }
                self.read(connection, buffer: Data())
            }
        }
        timeout = Task { @MainActor [weak self, waitForTimeout] in
            do { try await waitForTimeout() } catch { return }
            if !Task.isCancelled, self?.startup === attempt { self?.stop() }
        }
        listener.start(queue: .main)
    }

    func stop() {
        if let startup, ready != nil {
            finish(startup, with: .failure(LentaError.message(L10n.tr("Подготовка списка обновлений отменена."))))
        } else {
            stopListener()
        }
    }

    private func finish(_ attempt: Startup, with result: Result<URL, Error>) {
        guard startup === attempt, let ready else { return }
        self.ready = nil
        let result = attempt.settle(result)
        if case .failure = result { stopListener() }
        ready.resume(with: result)
    }

    private func stopListener() {
        startup = nil
        timeout?.cancel(); timeout = nil
        let listener = self.listener
        self.listener = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
    }
    private func read(_ connection: NWConnection, buffer: Data) {
        if buffer.isEmpty { connection.start(queue: .main) }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                let bytes = buffer + (data ?? Data())
                guard bytes.count <= 16384 else { connection.cancel(); return }
                let text = String(decoding: bytes, as: UTF8.self)
                guard text.contains("\r\n\r\n") else {
                    if !done && error == nil { self.read(connection, buffer: bytes) } else { connection.cancel() }
                    return
                }
                let requestPath = text.components(separatedBy: "\r\n").first?.split(separator: " ")
                let valid = requestPath?.count == 3 && requestPath?[0] == "GET" && requestPath?[1].split(separator: "?").first == Substring(self.path)
                let body = valid ? self.xml : Data("Not found".utf8)
                let headers = "HTTP/1.1 \(valid ? "200 OK" : "404 Not Found")\r\nContent-Type: application/rss+xml; charset=utf-8\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(body.count)\r\n\r\n"
                connection.send(content: Data(headers.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
}
