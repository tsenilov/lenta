import Foundation

/// Older clients re-encode every rule on sync. Keep the extension in the existing
/// source field so they retain the exact value and match no real application.
public struct SmartConditions: Equatable, Codable, Sendable {
    public var sources: [String] = []
    public var excludedSources: [String] = []
    public var domains = ""
    public var excludedDomains = ""
    public var any = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case sources = "s", excludedSources = "x", domains = "d", excludedDomains = "e", any = "a"
    }

    private static let prefix = "\u{1F}lenta/1/"
    fileprivate init(source: String) {
        if source.hasPrefix(Self.prefix),
           let saved = try? JSONDecoder().decode(Self.self, from: Data(source.dropFirst(Self.prefix.count).utf8)) {
            self = saved
        } else if !source.isEmpty {
            sources = [source]
        }
    }

    fileprivate var encoded: String {
        if !any, domains.isEmpty, excludedDomains.isEmpty, excludedSources.isEmpty, sources.count <= 1 {
            return sources.first ?? ""
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Only strings, arrays and a boolean are encoded here.
        guard let data = try? encoder.encode(self) else { return String(repeating: " ", count: 513) }
        return Self.prefix + String(decoding: data, as: UTF8.self)
    }
}

public extension SmartCollection {
    var conditions: SmartConditions {
        get { SmartConditions(source: filter.source) }
        set { filter.source = newValue.encoded }
    }

    var smartFilter: SmartFilter { SmartFilter(filter) }
}

/// Compile lists once per search, outside the per-card loop. The text query
/// narrows the filtered results independently, including incremental OCR.
public struct SmartFilter: Equatable, Sendable {
    private let filter: ClipFilter
    private let conditions: SmartConditions
    private let domains: [String]
    private let exclusions: [String]
    public let valid: Bool
    public var usesDomains: Bool { !domains.isEmpty || !exclusions.isEmpty }
    public var period: TimeFilter { filter.period }
    public var active: Bool {
        filter.active || !conditions.sources.isEmpty || !conditions.excludedSources.isEmpty ||
            !domains.isEmpty || !exclusions.isEmpty
    }

    fileprivate init(_ original: ClipFilter) {
        var base = original
        base.source = ""
        filter = base
        let rules = SmartConditions(source: original.source)
        conditions = rules
        let include = Self.parse(rules.domains), exclude = Self.parse(rules.excludedDomains)
        domains = include ?? []
        exclusions = exclude ?? []
        valid = original.source.utf8.count <= 512 && include != nil && exclude != nil &&
            rules.sources.allSatisfy { !$0.isEmpty } && rules.excludedSources.allSatisfy { !$0.isEmpty } &&
            Set(rules.sources).isDisjoint(with: rules.excludedSources)
    }

    private static func parse(_ list: String) -> [String]? {
        var result: [String] = []
        for part in list.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            var name = String(part).lowercased()
            if name.hasSuffix(".") { name.removeLast() }
            guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }),
                  let host = URL(string: "https://" + name)?.host?.lowercased(), host.utf8.count <= 253,
                  host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                      (1...63).contains($0.utf8.count) && $0.first != "-" && $0.last != "-"
                  }) else { return nil }
            result.append(host)
        }
        return result
    }

    private static func host(_ content: ClipContent) -> String? {
        guard content.kind == .link || content.kind == .text else { return nil }
        func hostName(_ value: String) -> String? {
            guard value.utf8.count <= OperationCodec.maximumTextBytes else { return nil }
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  let url = URL(string: text), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", var host = url.host?.lowercased() else { return nil }
            if host.hasSuffix(".") { host.removeLast() }
            return host
        }
        // The separate URL is authoritative. A title can itself look like an unrelated link.
        if let data = content.representations["public.url"] {
            guard data.count <= OperationCodec.maximumTextBytes,
                  let url = String(data: data, encoding: .utf8) else { return nil }
            return hostName(url)
        }
        return hostName(content.text)
    }

    public func matches(_ clip: Clip, now: Date = Date()) -> Bool {
        guard valid, let content = clip.content?.value else { return false }
        let source = content.sourceBundleID ?? content.source
        guard !conditions.excludedSources.contains(source) else { return false }
        let sourceMatches = conditions.sources.contains(source)
        if !conditions.any && !conditions.sources.isEmpty && !sourceMatches { return false }
        // Reject expired cards before decoding an embedded URL. In "any"
        // mode a matching period can only bypass the host if nothing is denied.
        if !conditions.any && !filter.matches(clip, now: now) { return false }
        let periodMatches = conditions.any && filter.period != .all &&
            content.copiedAt >= now.addingTimeInterval(-Double(filter.period.rawValue) * 86400)
        if conditions.any && (sourceMatches || periodMatches) && exclusions.isEmpty { return true }
        let host = domains.isEmpty && exclusions.isEmpty ? nil : Self.host(content)
        if !exclusions.isEmpty && host == nil && content.representations["public.url"] != nil {
            return false
        }
        func matchesHost(_ domain: String) -> Bool {
            guard let host else { return false }
            return host == domain || host.hasSuffix("." + domain)
        }
        guard !exclusions.contains(where: matchesHost) else { return false }
        if !conditions.any {
            return domains.isEmpty || domains.contains(where: matchesHost)
        }
        if sourceMatches || periodMatches || domains.contains(where: matchesHost) { return true }
        if filter.type != .all {
            var typeOnly = filter
            typeOnly.period = .all
            return typeOnly.matches(clip, now: now)
        }
        return filter.period == .all && conditions.sources.isEmpty && domains.isEmpty
    }
}
