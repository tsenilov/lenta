import Foundation

public enum OAuthCallbackResult: Equatable, Sendable {
    case code(String), denied
}

public enum OAuthCallback {
    public static func pickedFileIDs(_ request: String, port: UInt16, expectedState: String) throws -> [String] {
        guard case .code = try parse(request, port: port, expectedState: expectedState),
              let target = request.components(separatedBy: "\r\n").first?.components(separatedBy: " ").dropFirst().first,
              let url = URLComponents(string: target) else { throw HistoryError.invalidOperation }
        let fields = (url.queryItems ?? []).filter { $0.name == "picked_file_ids" }
        guard fields.count == 1, let value = fields[0].value else { throw HistoryError.invalidOperation }
        let ids = value.components(separatedBy: ",")
        guard ids.count == 1, ids.allSatisfy({ !$0.isEmpty && $0.count <= 256 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }) else { throw HistoryError.invalidOperation }
        return ids
    }
    // Pure parser, shared by the native listener and tests. No browser, network,
    // tokens, clipboard, or macOS dependencies.
    public static func parse(_ request: String, port: UInt16, expectedState: String) throws -> OAuthCallbackResult {
        let lines = request.components(separatedBy: "\r\n")
        let first = lines.first?.components(separatedBy: " ") ?? []
        guard request.utf8.count <= 16384, first.count == 3, first[0] == "GET",
              ["HTTP/1.1", "HTTP/1.0"].contains(first[2]), first[1].hasPrefix("/"),
              let url = URLComponents(string: first[1]), url.scheme == nil, url.host == nil,
              url.path == "/callback", url.fragment == nil else { throw HistoryError.invalidOperation }
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        guard hosts.count == 1,
              hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == "127.0.0.1:\(port)" else {
            throw HistoryError.invalidOperation
        }
        let query = url.queryItems ?? []
        let states = query.filter { $0.name == "state" }
        guard !expectedState.isEmpty, states.count == 1, states[0].value == expectedState else {
            throw HistoryError.invalidOperation
        }
        let codes = query.filter { $0.name == "code" }, errors = query.filter { $0.name == "error" }
        if codes.isEmpty, errors.count == 1, errors[0].value != nil { return .denied }
        guard errors.isEmpty, codes.count == 1, let code = codes[0].value, !code.isEmpty else {
            throw HistoryError.invalidOperation
        }
        return .code(code)
    }
}
