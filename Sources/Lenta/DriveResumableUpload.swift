import Foundation
import LentaCore

/// Drive keeps the upload position. The URL and the ciphertext live only for this transfer.
/// https://developers.google.com/workspace/drive/api/guides/manage-uploads
@MainActor enum DriveResumableUpload {
    private static let chunkSize = 4 * 1024 * 1024
    private static let mime = "application/octet-stream"
    private struct Created: Decodable { let id: String }

    static func send(metadata: Data, bytes: Data,
                     exchange: (URLRequest) async throws -> (Data, HTTPURLResponse)) async throws {
        var start = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id")!)
        start.httpMethod = "POST"
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue(mime, forHTTPHeaderField: "X-Upload-Content-Type")
        start.setValue(String(bytes.count), forHTTPHeaderField: "X-Upload-Content-Length")
        start.httpBody = metadata
        for attempt in 0...1 {
            try Task.checkCancellation()
            let (_, response) = try await exchange(start)
            guard let url = sessionURL(response) else { throw URLError(.badServerResponse) }
            if try await transfer(bytes, to: url, exchange: exchange) { return }
            // Only a definitely incomplete, expired upload may start over.
            if attempt == 1 { throw GoogleDriveFailure(statusCode: 404, body: Data()) }
        }
    }

    static func sessionURL(_ response: HTTPURLResponse) -> URL? {
        guard response.statusCode == 200,
              let raw = response.value(forHTTPHeaderField: "Location"),
              let url = URL(string: raw), url.scheme == "https", url.host == "www.googleapis.com",
              url.port == nil || url.port == 443, url.user == nil, url.password == nil, url.fragment == nil,
              url.path == "/upload/drive/v3/files", url.query?.isEmpty == false else { return nil }
        return url
    }

    static func isIntermediate(_ request: URLRequest, _ response: HTTPURLResponse) -> Bool {
        if request.httpMethod == "POST" { return sessionURL(response) != nil }
        guard request.httpMethod == "PUT", response.statusCode == 308,
              response.value(forHTTPHeaderField: "Location") == nil,
              let next = try? acknowledged(response), let range = request.value(forHTTPHeaderField: "Content-Range"),
              range.hasPrefix("bytes ") else { return false }
        let parts = range.dropFirst(6).split(separator: "/")
        guard parts.count == 2, let total = Int(parts[1]), total > 0, next <= total else { return false }
        if parts[0] == "*" { return true }
        let sent = parts[0].split(separator: "-")
        guard sent.count == 2, let start = Int(sent[0]), let end = Int(sent[1]),
              start >= 0, end >= start, end < total else { return false }
        return (start...end + 1).contains(next)
    }

    private static func acknowledged(_ response: HTTPURLResponse) throws -> Int {
        guard let range = response.value(forHTTPHeaderField: "Range") else { return 0 }
        let prefix = "bytes=0-"
        guard range.hasPrefix(prefix), let last = Int(range.dropFirst(prefix.count)),
              last >= 0, last < Int.max, range == prefix + String(last) else {
            throw URLError(.badServerResponse)
        }
        return last + 1
    }

    private static func transfer(_ bytes: Data, to url: URL,
                                 exchange: (URLRequest) async throws -> (Data, HTTPURLResponse)) async throws -> Bool {
        let total = bytes.count
        var offset = 0, sent = 0, retries = 0
        var queryStatus = false
        // A server can consistently accept less than one requested chunk. Bound
        // repeated tiny acknowledgements per 256 KiB of progress, not per file.
        var checkpoint = 0, partials = 0
        while true {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            if queryStatus {
                request.setValue("0", forHTTPHeaderField: "Content-Length")
                request.setValue("bytes */\(total)", forHTTPHeaderField: "Content-Range")
            } else {
                sent = min(total, offset + chunkSize)
                let lower = bytes.startIndex + offset, upper = bytes.startIndex + sent
                request.httpBody = bytes.subdata(in: lower..<upper)
                request.setValue(mime, forHTTPHeaderField: "Content-Type")
                request.setValue(String(sent - offset), forHTTPHeaderField: "Content-Length")
                request.setValue("bytes \(offset)-\(sent - 1)/\(total)", forHTTPHeaderField: "Content-Range")
            }

            var retryAfter: String?
            do {
                let (data, response) = try await exchange(request)
                try Task.checkCancellation()
                switch response.statusCode {
                case 200, 201:
                    guard sent == total, let created = try? JSONDecoder().decode(Created.self, from: data),
                          !created.id.isEmpty else { throw URLError(.badServerResponse) }
                    return true
                case 308:
                    guard response.value(forHTTPHeaderField: "Location") == nil else { throw URLError(.badServerResponse) }
                    let next = try acknowledged(response)
                    guard (offset...sent).contains(next) else { throw URLError(.badServerResponse) }
                    if next > offset {
                        if next - checkpoint >= 256 * 1024 || next == total {
                            checkpoint = next
                            partials = 0
                        } else {
                            partials += 1
                            guard partials <= 8 else { throw URLError(.badServerResponse) }
                        }
                        retries = 0
                        offset = next
                        queryStatus = (next == total)
                        continue
                    }
                    // A successful status query is part of the preceding retry.
                    // Do not charge a second retry for the same lost chunk.
                    if queryStatus && offset < total {
                        queryStatus = false
                        continue
                    }
                    queryStatus = true
                case 404 where sent < total:
                    return false
                default:
                    let failure = GoogleDriveFailure(statusCode: response.statusCode, body: data)
                    guard failure.retryable, retries < 3 else { throw failure }
                    retryAfter = response.value(forHTTPHeaderField: "Retry-After")
                    queryStatus = true
                }
            } catch let error as URLError where [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(error.code) {
                guard retries < 3 else { throw URLError(error.code) }
                queryStatus = true
            }
            guard retries < 3 else { throw URLError(.badServerResponse) }
            let delay = GoogleDriveFailure.retryDelay(retryAfter: retryAfter, attempt: retries)
            retries += 1
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }
}
