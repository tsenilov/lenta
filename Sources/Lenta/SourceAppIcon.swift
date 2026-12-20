import AppKit
import SwiftUI
import LentaCore

struct SourceAppIcon: View {
    let content: ClipContent?
    let fallback: String
    let tint: Color
    @MainActor private static let cache = SourceAppIconCache()

    static func resolveURL(
        source: String,
        bundleID: String?,
        lookupByBundleID: (String) -> URL?,
        lookupByName: (String) -> URL?
    ) -> URL? {
        if let bundleID { return lookupByBundleID(bundleID) }
        return lookupByName(source)
    }

    @MainActor private var icon: NSImage? {
        guard let content else { return nil }
        let key = content.sourceBundleID.map { "id:\($0)" } ?? "name:\(content.source)"
        return Self.cache.icon(for: key) {
            let url = Self.resolveURL(
                source: content.source,
                bundleID: content.sourceBundleID,
                lookupByBundleID: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
                lookupByName: { name in
                    NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name })?.bundleURL
                }
            )
            guard let url else { return nil }
            let original = NSWorkspace.shared.icon(forFile: url.path)
            let icon = NSImage(size: NSSize(width: 32, height: 32))
            icon.lockFocus()
            original.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
            icon.unlockFocus()
            return icon
        }
    }
    var body: some View {
        if let icon { Image(nsImage: icon).resizable().scaledToFit().frame(width: 16, height: 16).accessibilityHidden(true) }
        else { Image(systemName: fallback).foregroundStyle(tint).frame(width: 16, height: 16).accessibilityHidden(true) }
    }
}

@MainActor
final class SourceAppIconCache {
    private struct Miss {
        let failedAt: Date
        var lastUsed: UInt64
    }

    private static let missLimit = 256
    private static let missLifetime: TimeInterval = 60

    private let icons = NSCache<NSString, NSImage>()
    private var misses: [String: Miss] = [:]
    private var accessCount: UInt64 = 0

    init() {
        icons.countLimit = 256
        icons.totalCostLimit = 4 * 1024 * 1024
    }

    func icon(for key: String, now: () -> Date = Date.init, resolve: () -> NSImage?) -> NSImage? {
        if let icon = icons.object(forKey: key as NSString) { return icon }

        accessCount += 1
        if var miss = misses[key], now().timeIntervalSince(miss.failedAt) < Self.missLifetime {
            miss.lastUsed = accessCount
            misses[key] = miss
            return nil
        }

        if let icon = resolve() {
            misses.removeValue(forKey: key)
            icons.setObject(icon, forKey: key as NSString, cost: 32 * 32 * 4)
            return icon
        }

        if misses[key] == nil, misses.count >= Self.missLimit,
           let leastRecent = misses.min(by: { $0.value.lastUsed < $1.value.lastUsed }) {
            misses.removeValue(forKey: leastRecent.key)
        }
        misses[key] = Miss(failedAt: now(), lastUsed: accessCount)
        return nil
    }
}
