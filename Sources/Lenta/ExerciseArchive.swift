import Foundation
import Sparkle

/// For the disposable signed fixture only. Sparkle 2.10.1 moves the archive
/// here before didDownloadUpdate and starts extraction as that callback returns.
/// URLSession can finish a transfer without a progress notification.
struct ExerciseArchive {
    let root: URL
    private let existing: Set<String>
    private let build: String
    let size: UInt64

    static func snapshot(for item: SUAppcastItem) -> Self? {
        let env = ProcessInfo.processInfo.environment
        guard let home = env["LENTA_QA_HOME"], !home.isEmpty,
              env["CFFIXED_USER_HOME"] == home,
              let app = Bundle.main.bundleIdentifier,
              let framework = Bundle(for: SPUUpdater.self).bundleIdentifier,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return nil }
        let root = caches.appending(path: app).appending(path: framework).appending(path: "PersistentDownloads")
        let base = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
        guard base != "/", root.resolvingSymlinksInPath().path.hasPrefix(base + "/") else { return nil }
        return try? Self(root: root, build: item.versionString, size: item.contentLength)
    }

    init?(root: URL, build: String, size: UInt64) throws {
        guard size > 0, !build.isEmpty, build.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        self.root = root
        self.build = build
        self.size = size
        do {
            existing = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        } catch CocoaError.fileReadNoSuchFile {
            existing = []
        }
    }

    func measuredBytes() throws -> UInt64? {
        let files = FileManager.default
        func children(_ directory: URL) throws -> [URL] {
            guard try files.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory
            else { return [] }
            return try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        }
        let fresh = try children(root).filter { !existing.contains($0.lastPathComponent) }
        guard fresh.count == 1 else { return nil }
        let folders = try children(fresh[0])
        guard folders.count == 1, folders[0].lastPathComponent == "Lenta " + build else { return nil }
        let archives = try children(folders[0])
        guard archives.count == 1 else { return nil }
        let attributes = try files.attributesOfItem(atPath: archives[0].path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let bytes = (attributes[.size] as? NSNumber)?.uint64Value, bytes == size else { return nil }
        return bytes
    }
}
