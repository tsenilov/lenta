import Foundation

public struct GitHubRelease: Decodable, Sendable {
    public struct Asset: Decodable, Sendable {
        public let id: Int64
        public let name: String
        public let size: Int64
    }
    public let tag_name: String
    public let draft: Bool
    public let prerelease: Bool
    public let assets: [Asset]

    public func updateAssets() throws -> (version: String, feed: Asset, archive: Asset) {
        let version = tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name
        guard !draft, !prerelease, ReleaseVersion(version) != nil,
              assets.filter({ $0.name == "appcast.xml" }).count == 1,
              assets.filter({ $0.name == "Lenta-\(version)-macOS.zip" }).count == 1,
              let feed = assets.first(where: { $0.name == "appcast.xml" && $0.id > 0 && $0.size > 0 && $0.size < 1_000_000 }),
              let archive = assets.first(where: { $0.name == "Lenta-\(version)-macOS.zip" && $0.id > 0 && $0.size > 0 && $0.size < 1_000_000_000 }),
              feed.id != archive.id else {
            throw UpdateReleaseError.incomplete
        }
        return (version, feed, archive)
    }
}

public enum UpdateReleaseError: LocalizedError {
    case incomplete, unsafeAddress
    public var errorDescription: String? {
        switch self {
        case .incomplete: return L10n.tr("Релиз ещё не готов для обновления приложения. Попробуйте позднее.")
        case .unsafeAddress: return L10n.tr("Обновление отклонено: адрес не принадлежит релизам Lenta.")
        }
    }
}

public struct ReleaseVersion: Comparable, Equatable, Sendable {
    private let parts: [Int]
    public init?(_ string: String) {
        let values = string.split(separator: ".", omittingEmptySubsequences: false)
        guard values.count == 3 else { return nil }
        let parts = values.compactMap { value -> Int? in
            guard !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(value), number <= 99999, String(number) == String(value) else { return nil }
            return number
        }
        guard parts.count == 3 else { return nil }; self.parts = parts
    }
    public static func < (a: Self, b: Self) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

public enum LentaUpdateChannel {
    public static let repository = "tsenilov/lenta"
    private static let releases = "https://api.github.com/repos/\(repository)/releases"
    public static let latest = URL(string: "\(releases)/latest")!
    public static func assetURL(_ id: Int64) -> URL { URL(string: "\(releases)/assets/\(id)")! }
    public static func isAssetURL(_ url: URL) -> Bool {
        guard let id = Int64(url.lastPathComponent), id > 0 else { return false }
        return url.absoluteString == assetURL(id).absoluteString
    }
}
