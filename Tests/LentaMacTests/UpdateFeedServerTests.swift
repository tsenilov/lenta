import Foundation
import Network
import XCTest
@testable import Lenta

final class UpdateFeedServerTests: XCTestCase {
    @MainActor func testClosingAFeedRequestFreesItsConnectionSlot() async throws {
        let fixture = FeedStartupFixture(), server = fixture.server()
        defer { server.stop() }
        let attempt = FeedStartAttempt(server)
        await fulfillment(of: [fixture.listener.started, fixture.timeout.started], timeout: 2)
        try XCTUnwrap(fixture.listener.stateUpdateHandler)(.ready)
        await fulfillment(of: [attempt.completed], timeout: 2)
        let url = try XCTUnwrap(attempt.result).get()

        let active = (0..<UpdateFeedServer.maximumConnections).map { _ in ManualFeedConnection() }
        for connection in active { server.accept(connection) }
        let overflow = ManualFeedConnection()
        server.accept(overflow)
        XCTAssertNil(overflow.chunk)
        XCTAssertEqual(overflow.cancelCalls, 1)

        active[0].chunk?(Data("GET \(url.path) HTTP/1.1\r\n\r\n".utf8), false)
        active[0].sent?()
        let waiting = ManualFeedConnection()
        server.accept(waiting)
        XCTAssertNotNil(waiting.chunk)
        XCTAssertEqual(waiting.cancelCalls, 0)
    }

    @MainActor func testStopAndFailureCloseActiveConnectionsAndIgnoreLateCallbacks() async throws {
        for failure in [false, true] {
            let fixture = FeedStartupFixture()
            let server = fixture.server()
            defer { server.stop() }
            let attempt = FeedStartAttempt(server)
            await fulfillment(of: [fixture.listener.started, fixture.timeout.started], timeout: 2)
            let state = try XCTUnwrap(fixture.listener.stateUpdateHandler)
            state(.ready)
            await fulfillment(of: [attempt.completed], timeout: 2)
            let url = try XCTUnwrap(attempt.result).get()
            let request = Data("GET \(url.path) HTTP/1.1\r\n\r\n".utf8)
            let reading = ManualFeedConnection(), sending = ManualFeedConnection(), finished = ManualFeedConnection()
            for client in [reading, sending, finished] { server.accept(client) }
            reading.chunk?(Data("GET ".utf8), false)
            sending.chunk?(request, false)
            finished.chunk?(request, false)
            XCTAssertTrue(String(decoding: try XCTUnwrap(sending.response), as: UTF8.self).hasPrefix("HTTP/1.1 200"))
            finished.sent?()
            XCTAssertEqual(finished.cancelCalls, 1)
            if failure { state(.failed(.posix(.EIO))) } else { server.stop() }
            await fulfillment(of: [fixture.timeout.cancelled], timeout: 2)
            XCTAssertEqual(reading.cancelCalls, 1)
            XCTAssertEqual(sending.cancelCalls, 1)
            reading.chunk?(Data(request.dropFirst(4)), false)
            sending.sent?()
            server.stop()
            XCTAssertNil(reading.response)
            XCTAssertEqual(sending.cancelCalls, 1)
            XCTAssertEqual(finished.cancelCalls, 1)
        }
    }

    @MainActor func testConcurrentStartRejectsOnlySecondAttempt() async throws {
        let fixture = FeedStartupFixture()
        let server = fixture.server()
        defer { server.stop() }
        let first = FeedStartAttempt(server)
        defer { first.task.cancel() }
        await fulfillment(of: [fixture.listener.started, fixture.timeout.started], timeout: 2)

        let second = FeedStartAttempt(server)
        defer { second.task.cancel() }
        await fulfillment(of: [second.completed], timeout: 2)
        guard case .failure(let error)? = second.result,
              case .message(_)? = error as? LentaError else {
            XCTFail("Second start must report a LentaError while the first is waiting for ready")
            return
        }
        XCTAssertNil(first.result)
        XCTAssertEqual(fixture.listenerCreations, 1)
        XCTAssertEqual(fixture.timeout.waitCalls, 1)
        XCTAssertEqual(fixture.listener.cancelCalls, 0)

        let deliver = try XCTUnwrap(fixture.listener.stateUpdateHandler)
        deliver(.ready)
        await fulfillment(of: [first.completed], timeout: 2)
        let url = try XCTUnwrap(first.result).get()
        XCTAssertEqual(url.scheme, "http")
        XCTAssertEqual(url.host, "127.0.0.1")
        XCTAssertEqual(url.port, 43111)
        XCTAssertTrue(url.path.hasSuffix("/appcast.xml"))
        XCTAssertEqual(fixture.listenerCreations, 1)
        XCTAssertEqual(fixture.timeout.waitCalls, 1)
        XCTAssertEqual(fixture.listener.cancelCalls, 0)

        server.stop()
        await fulfillment(of: [fixture.timeout.cancelled], timeout: 2)
        XCTAssertEqual(fixture.listener.cancelCalls, 1)
        server.stop()
        XCTAssertEqual(fixture.listener.cancelCalls, 1)
    }

    @MainActor func testCancellationWinsOverLateReadyAndReleasesResources() async throws {
        let fixture = FeedStartupFixture()
        let server = fixture.server()
        defer { server.stop() }
        let attempt = FeedStartAttempt(server)
        defer { attempt.task.cancel() }
        await fulfillment(of: [fixture.listener.started, fixture.timeout.started], timeout: 2)
        let deliver = try XCTUnwrap(fixture.listener.stateUpdateHandler)

        attempt.task.cancel()
        deliver(.ready)
        deliver(.failed(.posix(.EIO)))
        await fulfillment(of: [attempt.completed, fixture.timeout.cancelled], timeout: 2)

        guard case .failure(let error)? = attempt.result else {
            XCTFail("Cancelled startup must not return a feed URL")
            return
        }
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(fixture.listener.cancelCalls, 1)
        XCTAssertNil(fixture.listener.stateUpdateHandler)
        XCTAssertNil(fixture.listener.newConnectionHandler)
        server.stop()
        XCTAssertEqual(fixture.listener.cancelCalls, 1)
    }

    @MainActor func testCancellationBeforeStartupSkipsListenerAndTimeout() async {
        let fixture = FeedStartupFixture()
        let server = fixture.server()
        defer { server.stop() }
        let attempt = FeedStartAttempt(server)
        attempt.task.cancel()
        await fulfillment(of: [attempt.completed], timeout: 2)

        guard case .failure(let error)? = attempt.result else {
            XCTFail("Pre-cancelled startup must fail immediately")
            return
        }
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(fixture.listenerCreations, 0)
        XCTAssertEqual(fixture.timeout.waitCalls, 0)
    }

    @MainActor func testReadyKeepsListenerUntilStopped() async throws {
        let fixture = FeedStartupFixture()
        let server = fixture.server()
        defer { server.stop() }
        let attempt = FeedStartAttempt(server)
        defer { attempt.task.cancel() }
        await fulfillment(of: [fixture.listener.started, fixture.timeout.started], timeout: 2)
        try XCTUnwrap(fixture.listener.stateUpdateHandler)(.ready)
        await fulfillment(of: [attempt.completed], timeout: 2)

        let url = try XCTUnwrap(attempt.result).get()
        XCTAssertEqual(url.host, "127.0.0.1")
        XCTAssertEqual(url.port, Int(try XCTUnwrap(fixture.listener.port).rawValue))
        XCTAssertTrue(url.path.hasSuffix("/appcast.xml"))
        XCTAssertEqual(fixture.listener.cancelCalls, 0)
        server.stop()
        await fulfillment(of: [fixture.timeout.cancelled], timeout: 2)
        XCTAssertEqual(fixture.listener.cancelCalls, 1)
    }

    @MainActor func testListenerFailureAndTimeoutReleasePendingStartup() async throws {
        for fails in [true, false] {
            let fixture = FeedStartupFixture()
            let server = fixture.server()
            let attempt = FeedStartAttempt(server)
            defer { attempt.task.cancel(); server.stop() }
            await fulfillment(of: [fixture.listener.started, fixture.timeout.started], timeout: 2)
            if fails {
                try XCTUnwrap(fixture.listener.stateUpdateHandler)(.failed(.posix(.EIO)))
                await fulfillment(of: [fixture.timeout.cancelled], timeout: 2)
            } else {
                fixture.timeout.fire()
            }
            await fulfillment(of: [attempt.completed], timeout: 2)
            guard case .failure(let error)? = attempt.result else {
                XCTFail("An unsuccessful listener must finish startup with an error")
                return
            }
            XCTAssertFalse(error is CancellationError)
            XCTAssertEqual(fixture.listener.cancelCalls, 1)
            XCTAssertNil(fixture.listener.stateUpdateHandler)
        }
    }
}

@MainActor private final class FeedStartupFixture {
    let listener = ManualFeedListener()
    let timeout = ManualFeedTimeout()
    private(set) var listenerCreations = 0

    func server() -> UpdateFeedServer {
        UpdateFeedServer(xml: Data(), makeListener: { _ in
            self.listenerCreations += 1
            return self.listener
        }, waitForTimeout: {
            try await self.timeout.wait()
        })
    }
}

@MainActor private final class ManualFeedListener: UpdateFeedListener {
    let started = XCTestExpectation(description: "listener started")
    let port = NWEndpoint.Port(rawValue: 43111)
    var stateUpdateHandler: (@Sendable (NWListener.State) -> Void)?
    var newConnectionHandler: (@Sendable (NWConnection) -> Void)?
    private(set) var cancelCalls = 0

    func start(queue: DispatchQueue) { started.fulfill() }
    func cancel() { cancelCalls += 1 }
}

@MainActor private final class ManualFeedTimeout {
    let started = XCTestExpectation(description: "timeout registered")
    let cancelled = XCTestExpectation(description: "timeout cancelled")
    private var continuation: CheckedContinuation<Void, Error>?
    private(set) var waitCalls = 0

    func wait() async throws {
        waitCalls += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                started.fulfill()
            }
        } onCancel: {
            Task { @MainActor in
                self.finish(.failure(CancellationError()))
                self.cancelled.fulfill()
            }
        }
    }

    func fire() { finish(.success(())) }

    private func finish(_ result: Result<Void, Error>) {
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(with: result)
    }
}

@MainActor private final class FeedStartAttempt {
    let completed = XCTestExpectation(description: "startup resolved")
    private(set) var task: Task<Void, Never>!
    private(set) var result: Result<URL, Error>?

    init(_ server: UpdateFeedServer) {
        task = Task { @MainActor in
            do { result = .success(try await server.start()) }
            catch { result = .failure(error) }
            completed.fulfill()
        }
    }
}

@MainActor private final class ManualFeedConnection: UpdateFeedConnection {
    var chunk: (@MainActor (Data?, Bool) -> Void)?
    var sent: (@MainActor () -> Void)?
    var response: Data?
    private(set) var cancelCalls = 0

    func start(queue: DispatchQueue) {}
    func readChunk(_ completion: @escaping @MainActor (Data?, Bool) -> Void) { chunk = completion }
    func respond(_ bytes: Data, completion: @escaping @MainActor () -> Void) {
        response = bytes
        sent = completion
    }
    func cancel() { cancelCalls += 1 }
}
