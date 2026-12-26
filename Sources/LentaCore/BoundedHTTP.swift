import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One pooled session per transport. Bounds actual received bytes (including
/// chunked bodies), rejects oversized advertised lengths and cancels promptly.
public final class BoundedHTTP: @unchecked Sendable {
    public static let shared = BoundedHTTP(configuration:.default)
    private let receiver = Receiver()
    private let session: URLSession
    public init(configuration: URLSessionConfiguration) {
        let configuration = configuration.copy() as! URLSessionConfiguration
        configuration.urlCache = nil; configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false; configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration:configuration,delegate:receiver,delegateQueue:nil)
    }
    deinit { session.invalidateAndCancel() }
    public func data(for request: URLRequest, maximumBytes: Int, sameOriginOnly: Bool = false, allowRedirects: Bool = true,
                     redirectHosts: Set<String>? = nil,
                     oversizedSuccessError: Error = HistoryError.oversizedRecord) async throws -> (Data,URLResponse) {
        guard maximumBytes >= 0 else { throw HistoryError.oversizedRecord }
        // This transport can carry OAuth forms and bearer credentials. Enforce
        // encryption on the initial hop as well as on every redirect, regardless
        // of whether the caller also requires one fixed origin.
        guard request.url?.scheme?.lowercased() == "https" else {
            throw URLError(.appTransportSecurityRequiresSecureConnection)
        }
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler(operation:{
            try Task.checkCancellation()
            let result: (Data, URLResponse) = try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with:request)
                receiver.install(task: task, maximum: maximumBytes, sameOriginOnly: sameOriginOnly, allowRedirects: allowRedirects, redirectHosts: redirectHosts,
                                 oversizedSuccessError: oversizedSuccessError, continuation: continuation)
                cancellation.install(task); task.resume()
            }
            // A custom protocol or a completion racing cancellation can still
            // deliver success. Never return those bytes to a cancelled caller.
            try Task.checkCancellation()
            return result
        },onCancel:{ cancellation.cancel() })
    }
    public static func redirected(_ request: URLRequest, from origin: URL?, sameOriginOnly: Bool = false,
                                  redirectHosts: Set<String>? = nil) throws -> URLRequest {
        if let redirectHosts {
            guard let url = request.url, let host = url.host?.lowercased(), redirectHosts.contains(host),
                  url.user == nil, url.password == nil, url.port == nil || url.port == 443,
                  url.fragment == nil else { throw URLError(.redirectToNonExistentLocation) }
        }
        guard request.url?.scheme?.lowercased() == "https" else { throw URLError(.appTransportSecurityRequiresSecureConnection) }
        var request = request
        if request.url?.host?.lowercased() != origin?.host?.lowercased() || (request.url?.port ?? 443) != (origin?.port ?? 443) {
            // A 307/308 can forward OAuth form fields or upload bytes in the
            // body. Removing Authorization alone does not protect those bytes.
            guard !sameOriginOnly, request.httpBody == nil, request.httpBodyStream == nil,
                  ["GET", "HEAD"].contains(request.httpMethod ?? "GET") else { throw URLError(.redirectToNonExistentLocation) }
            request.setValue(nil,forHTTPHeaderField:"Authorization")
            request.setValue(nil,forHTTPHeaderField:"Cookie")
        }
        return request
    }
    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionTask?
        private var cancelled = false
        func install(_ task: URLSessionTask) { lock.lock(); self.task = task; let stop = cancelled; lock.unlock(); if stop { task.cancel() } }
        func cancel() { lock.lock(); cancelled = true; let task = task; lock.unlock(); task?.cancel() }
    }
    private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private final class State {
            let maximum: Int
            let sameOriginOnly: Bool
            let allowRedirects: Bool
            let redirectHosts: Set<String>?
            let oversizedSuccessError: Error
            var sizeError: Error {
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    return HistoryError.oversizedRecord
                }
                return oversizedSuccessError
            }
            let continuation: CheckedContinuation<(Data,URLResponse),Error>
            var bytes = Data()
            var response: URLResponse?
            var failure: Error?
            var redirects = 0
            init(maximum: Int, sameOriginOnly: Bool, allowRedirects: Bool, redirectHosts: Set<String>?, oversizedSuccessError: Error,
                 continuation: CheckedContinuation<(Data,URLResponse),Error>) {
                self.maximum = maximum
                self.sameOriginOnly = sameOriginOnly
                self.allowRedirects = allowRedirects
                self.redirectHosts = redirectHosts
                self.oversizedSuccessError = oversizedSuccessError
                self.continuation = continuation
            }
        }
        private let lock = NSLock()
        private var states: [Int:State] = [:]
        func install(task: URLSessionTask, maximum: Int, sameOriginOnly: Bool, allowRedirects: Bool, redirectHosts: Set<String>?, oversizedSuccessError: Error,
                     continuation: CheckedContinuation<(Data,URLResponse),Error>) {
            lock.lock()
            defer { lock.unlock() }
            states[task.taskIdentifier] = State(maximum: maximum, sameOriginOnly: sameOriginOnly, allowRedirects: allowRedirects, redirectHosts: redirectHosts,
                                                oversizedSuccessError: oversizedSuccessError, continuation: continuation)
        }
        func urlSession(_ session:URLSession, dataTask:URLSessionDataTask, didReceive response:URLResponse, completionHandler:@escaping (URLSession.ResponseDisposition)->Void) {
            lock.lock()
            guard let state = states[dataTask.taskIdentifier] else { lock.unlock(); completionHandler(.cancel); return }
            state.response = response
            let tooLarge = response.expectedContentLength > Int64(state.maximum)
            if tooLarge { state.failure = state.sizeError }
            states[dataTask.taskIdentifier] = state; lock.unlock()
            completionHandler(tooLarge ? .cancel : .allow)
        }
        func urlSession(_ session:URLSession, dataTask:URLSessionDataTask, didReceive data:Data) {
            lock.lock()
            guard let state = states[dataTask.taskIdentifier] else { lock.unlock(); return }
            let tooLarge = data.count > state.maximum - state.bytes.count
            if tooLarge { state.failure = state.sizeError } else { state.bytes.append(data) }
            states[dataTask.taskIdentifier] = state; lock.unlock()
            if tooLarge { dataTask.cancel() }
        }
        func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse, newRequest request:URLRequest, completionHandler:@escaping (URLRequest?)->Void) {
            lock.lock()
            guard let state = states[task.taskIdentifier] else { lock.unlock(); completionHandler(nil); return }
            guard state.allowRedirects else { lock.unlock(); completionHandler(nil); return }
            state.redirects += 1
            let next: URLRequest?
            do { guard state.redirects <= 8 else { throw URLError(.httpTooManyRedirects) }; next = try BoundedHTTP.redirected(request,from:response.url,sameOriginOnly:state.sameOriginOnly,redirectHosts:state.redirectHosts) }
            catch { state.failure = error; next = nil }
            states[task.taskIdentifier] = state; lock.unlock(); completionHandler(next)
        }
        func urlSession(_ session:URLSession, dataTask:URLSessionDataTask, willCacheResponse proposedResponse:CachedURLResponse, completionHandler:@escaping (CachedURLResponse?)->Void) { completionHandler(nil) }
        func urlSession(_ session:URLSession, task:URLSessionTask, didCompleteWithError error:Error?) {
            lock.lock(); let state = states.removeValue(forKey:task.taskIdentifier); lock.unlock()
            guard let state else { return }
            if let failure = state.failure { state.continuation.resume(throwing:failure) }
            else if let error {
                // URLSession errors can include request URLs, credentials and
                // arbitrary descriptions or underlying errors in userInfo.
                // Keep the diagnostic code, never the original error payload.
                let failure = error as NSError
                if failure.domain == NSURLErrorDomain && failure.code == URLError.cancelled.rawValue {
                    state.continuation.resume(throwing:CancellationError())
                } else if let transport = error as? URLError {
                    state.continuation.resume(throwing:URLError(transport.code))
                } else {
                    let domain = failure.domain == NSURLErrorDomain ? NSURLErrorDomain : "Lenta.BoundedHTTP"
                    state.continuation.resume(throwing:NSError(domain:domain,code:failure.code,userInfo:nil))
                }
            } else if let response = state.response { state.continuation.resume(returning:(state.bytes,response)) }
            else { state.continuation.resume(throwing:URLError(.badServerResponse)) }
        }
    }
}
